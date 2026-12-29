import Foundation
import XCTest

@testable import Avela

/// A server in memory. It answers the handshake, and tests say the rest.
@MainActor
private final class FakeServer: Wire {
    private var line: (@Sendable (Data) -> Void)?
    private var ended: (@Sendable () -> Void)?
    private(set) var sent: [JSON] = []
    private(set) var closed = false
    var account: JSON = ["type": "chatgpt"]
    var refuse: [String: JSON] = [:]
    var ignoresInterrupt = false
    var models: [JSON] = [
        FakeServer.model("gpt-6.3-astra", standard: true),
        FakeServer.model("gpt-6.1-terra", tiers: ["priority"]),
        FakeServer.model("words-only", inputs: ["text"]),
    ]
    private(set) var threads = 0, turns = 0

    static func model(_ id: String, standard: Bool = false, inputs: [String] = ["text", "image"],
        tiers: [String] = []) -> JSON
    {
        ["model": id, "displayName": id.uppercased(), "hidden": false, "isDefault": standard,
         "inputModalities": inputs, "serviceTiers": tiers.map { ["id": $0, "name": $0] }]
    }

    nonisolated func open(
        line: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void
    ) throws {
        MainActor.assumeIsolated { (self.line, self.ended) = (line, ended) }
    }
    nonisolated func close() { MainActor.assumeIsolated { closed = true } }
    nonisolated func send(_ message: JSON) {
        // Through text and back, as on the real line.
        let data = try! JSONSerialization.data(withJSONObject: message)
        let copy = Unchecked(try! JSONSerialization.jsonObject(with: data) as! JSON)
        MainActor.assumeIsolated { take(copy.value) }
    }

    func say(_ message: JSON) { line?(try! JSONSerialization.data(withJSONObject: message)) }
    func die() { ended?() }

    private func take(_ message: JSON) {
        sent.append(message)
        guard let method = message["method"] as? String, let id = message["id"] else { return }
        if let error = refuse[method] { return say(["id": id, "error": error]) }
        var result: JSON = [:]
        switch method {
        case "account/read": result = ["account": account]
        case "model/list": result = ["data": models]
        case "config/read": result = ["config": ["mcp_servers": ["mine": ["command": "x"]]]]
        case "thread/start":
            threads += 1
            result = ["thread": ["id": "thread\(threads)"]]
        case "turn/start":
            turns += 1
            result = ["turn": ["id": "turn\(turns)"]]
        case "turn/interrupt":
            say(["id": id, "result": JSON()])
            if !ignoresInterrupt { finish((message["params"] as! JSON)["turnId"] as? String, "interrupted") }
            return
        default: break
        }
        say(["id": id, "result": result])
    }

    var thread: String { "thread\(threads)" }
    var turn: String { "turn\(turns)" }
    func delta(_ text: String, item: String = "m1") {
        say(["method": "item/agentMessage/delta",
             "params": ["threadId": thread, "turnId": turn, "itemId": item, "delta": text]])
    }
    func call(_ id: Int, _ arguments: JSON = ["steps": [Any]()], tool: String = "desktop") {
        say(["id": id, "method": "item/tool/call",
             "params": ["threadId": thread, "turnId": turn, "callId": "c\(id)", "tool": tool, "arguments": arguments]])
    }
    func finish(_ id: String? = nil, _ status: String = "completed", error: JSON? = nil) {
        var body: JSON = ["id": id ?? turn, "status": status]
        body["error"] = error
        say(["method": "turn/completed", "params": ["threadId": thread, "turn": body]])
    }

    func requests(_ method: String) -> [JSON] {
        sent.filter { $0["method"] as? String == method }.map { $0["params"] as! JSON }
    }
    /// What the tool call with this id got back.
    func answer(_ id: Int) -> (success: Bool, items: [JSON])? {
        let result = sent.first { $0["id"] as? Int == id && $0["method"] == nil }?["result"] as? JSON
        return result.map { ($0["success"] as! Bool, $0["contentItems"] as! [JSON]) }
    }
}

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
final class MindTests: XCTestCase {
    private var servers: [FakeServer] = []
    private var server: FakeServer { servers.last ?? FakeServer() }
    private var prepare: (FakeServer) -> Void = { _ in }
    private lazy var mind = Mind(
        instructions: "Be brief.", tool: ["type": "object", "properties": JSON()],
        wire: { [unowned self] in
            MainActor.assumeIsolated {
                let server = FakeServer()
                self.prepare(server)
                self.servers.append(server)
                return server
            }
        })
    private let nothing: Mind.Act = { _ in ("Did it", nil) }

    private func until(_ what: String, _ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what, line: line)
    }
    private func ask(_ text: String, shot: Shot? = nil, act: Mind.Act? = nil,
        said: @escaping @Sendable (String) -> Void = { _ in }) -> Task<String, Error>
    {
        let act = act ?? nothing
        return Task { try await mind.ask(text, shot: shot, act: act, said: said) }
    }
    private func words(_ task: Task<String, Error>, line: UInt = #line) async -> String? {
        do {
            _ = try await task.value
            XCTFail("Expected trouble", line: line)
            return nil
        } catch { return (error as? Trouble)?.words ?? String(describing: type(of: error)) }
    }
    private func shot(_ look: Int) -> Shot {
        Shot(jpeg: Data([1, 2, 3]), area: .zero, display: 0, look: look)
    }

    func testFallbackPickerDoesNotStartAThread() async throws {
        let options = try await mind.listModels()
        XCTAssertEqual(options.map(\.id), ["gpt-6.3-astra", "gpt-6.1-terra"])
        XCTAssertTrue(server.requests("thread/start").isEmpty)
        XCTAssertTrue(server.requests("turn/start").isEmpty)
    }

    func testHandshake() async throws {
        try await mind.warm()
        // The three in the middle are asked at the same time, in any order.
        let methods = server.sent.compactMap { $0["method"] as? String }
        XCTAssertEqual(Array(methods.prefix(2)), ["initialize", "initialized"])
        XCTAssertEqual(Set(methods.dropFirst(2).prefix(3)), ["account/read", "model/list", "config/read"])
        XCTAssertEqual(Array(methods.dropFirst(5)), ["thread/start"])
        XCTAssertEqual(mind.models.map(\.id), ["gpt-6.3-astra", "gpt-6.1-terra"])
        XCTAssertEqual(mind.model, "gpt-6.1-terra")
        let thread = server.requests("thread/start")[0]
        XCTAssertEqual(thread["ephemeral"] as? Bool, true)
        XCTAssertEqual(thread["sandbox"] as? String, "read-only")
        XCTAssertEqual(thread["isolatedDynamicTools"] as? Bool, true)
        let own = (thread["config"] as? JSON)?["mcp_servers"] as? [String: [String: Bool]]
        XCTAssertEqual(own, ["mine": ["enabled": false]])
        XCTAssertEqual((thread["dynamicTools"] as? [JSON])?.map { $0["name"] as? String }, ["desktop"])
        try await mind.warm()
        XCTAssertEqual(server.threads, 1)
    }

    func testDefaultModelWithoutTerra() async throws {
        prepare = { $0.models = [FakeServer.model("a"), FakeServer.model("b", standard: true)] }
        try await mind.warm()
        XCTAssertEqual(mind.model, "b")
    }

    func testAnswersOtherRequestsWithAnError() async throws {
        try await mind.warm()
        server.say(["id": 77, "method": "item/commandExecution/requestApproval", "params": JSON()])
        await until("refused") { self.server.sent.contains { $0["id"] as? Int == 77 && $0["error"] != nil } }
    }

    func testStreamsAReply() async throws {
        let said = Box<[String]>([])
        let task = ask("Hi", said: { said.value.append($0) })
        await until("turn") { self.server.turns == 1 }
        server.delta("Hel")
        server.delta("lo")
        server.finish()
        let reply = try await task.value
        XCTAssertEqual(reply, "Hello")
        XCTAssertEqual(said.value, ["Hel", "Hello"])
        let turn = server.requests("turn/start")[0]
        XCTAssertEqual(turn["effort"] as? String, "low")
        XCTAssertEqual(turn["serviceTierForTurn"] as? String, "default")
    }

    func testFastUsesTheTierOfTheModel() async throws {
        mind.fast = true
        let task = ask("Hi")
        await until("turn") { self.server.turns == 1 }
        XCTAssertEqual(server.requests("turn/start")[0]["serviceTierForTurn"] as? String, "priority")
        server.finish()
        _ = try await task.value
    }

    func testToolRoundTrip() async throws {
        let got = Box<JSON>([:]), pictures = Box([Data([1, 2, 3]), Data([9])])
        let task = ask("Open it", shot: shot(1), act: { arguments in
            got.value = arguments as! JSON
            return ("Clicked", Shot(jpeg: pictures.value.removeFirst(), area: .zero, display: 0, look: 1))
        })
        await until("turn") { self.server.turns == 1 }
        let input = server.requests("turn/start")[0]["input"] as! [JSON]
        XCTAssertEqual(input.map { $0["type"] as? String }, ["image", "text"])
        server.call(100, ["steps": [["action": "click"]]])
        await until("first answer") { self.server.answer(100) != nil }
        XCTAssertEqual((got.value["steps"] as? [JSON])?.count, 1)
        XCTAssertEqual(server.answer(100)?.success, true)
        // The very same picture isn't sent again. The next one differs in a detail
        // too small for its look to change, and still goes out.
        XCTAssertEqual(server.answer(100)?.items.count, 1)
        server.call(101)
        await until("second answer") { self.server.answer(101) != nil }
        XCTAssertEqual(server.answer(101)?.items.last?["imageUrl"] as? String, "data:image/jpeg;base64,CQ==")
        server.delta("Done")
        server.finish()
        let reply = try await task.value
        XCTAssertEqual(reply, "Done")
    }

    func testCorrectsItselfTwiceThenGivesUp() async throws {
        let task = ask("Click", act: { _ in throw Trouble("Say where.") })
        await until("turn") { self.server.turns == 1 }
        for id in 100...102 {
            server.call(id)
            await until("answer") { self.server.answer(id) != nil }
            XCTAssertEqual(server.answer(id)?.success, false)
        }
        XCTAssertEqual(server.answer(100)?.items.first?["text"] as? String, "Say where.")
        let trouble = await words(task)
        XCTAssertEqual(trouble, "Say where.")
        XCTAssertEqual(server.requests("turn/interrupt").count, 1)
    }

    func testSuccessForgivesEarlierMistakes() async throws {
        let count = Box(0)
        let task = ask("Click", act: { _ in
            count.value += 1
            if count.value != 3 { throw Trouble("Say where.") }
            return ("Clicked", nil)
        })
        await until("turn") { self.server.turns == 1 }
        for id in 100...104 {
            server.call(id)
            await until("answer") { self.server.answer(id) != nil }
        }
        server.delta("Done")
        server.finish()
        let reply = try await task.value
        XCTAssertEqual(reply, "Done")
    }

    func testCancelAnswersThePendingCall() async throws {
        let started = Box(false)
        let task = ask("Wait", act: { _ in
            started.value = true
            try await Task.sleep(for: .seconds(60))
            return ("", nil)
        })
        await until("turn") { self.server.turns == 1 }
        server.call(100)
        await until("acting") { started.value }
        task.cancel()
        let trouble = await words(task)
        XCTAssertEqual(trouble, "CancellationError")
        XCTAssertEqual(server.answer(100)?.success, false)
        XCTAssertEqual(server.requests("turn/interrupt").count, 1)
        // The thread is still good.
        let next = ask("Again")
        await until("next turn") { self.server.turns == 2 }
        server.finish()
        _ = try await next.value
        XCTAssertEqual(server.threads, 1)
    }

    func testANewRequestInterruptsTheOldOne() async throws {
        let old = ask("Old")
        await until("turn") { self.server.turns == 1 }
        let new = ask("New")
        let trouble = await words(old)
        XCTAssertEqual(trouble, "CancellationError")
        await until("new turn") { self.server.turns == 2 }
        // A call that the old turn still sends must not run.
        server.say(["id": 200, "method": "item/tool/call",
                    "params": ["threadId": "thread1", "turnId": "turn1", "tool": "desktop", "arguments": JSON()]])
        await until("refused") { self.server.answer(200) != nil }
        XCTAssertEqual(server.answer(200)?.success, false)
        server.delta("Yes")
        server.finish()
        let reply = try await new.value
        XCTAssertEqual(reply, "Yes")
        XCTAssertEqual(server.threads, 1)
    }

    func testATurnThatWillNotEndIsLeftBehind() async throws {
        prepare = { $0.ignoresInterrupt = true }
        let old = ask("Old")
        await until("turn") { self.server.turns == 1 }
        let new = ask("New")
        _ = await words(old)
        for _ in 0..<100 where server.turns < 2 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(server.threads, 2)
        server.finish()
        _ = try await new.value
    }

    func testRestartsOnceWhenTheServerDies() async throws {
        let task = ask("Hi")
        await until("turn") { self.server.turns == 1 }
        servers[0].die()
        await until("new server") { self.servers.count == 2 && self.server.turns == 1 }
        servers[1].die()
        let trouble = await words(task)
        XCTAssertEqual(trouble, Mind.Words.stopped)
    }

    func testNeverRepeatsActionsAfterADeath() async throws {
        let task = ask("Send it")
        await until("turn") { self.server.turns == 1 }
        server.call(100)
        await until("answer") { self.server.answer(100) != nil }
        server.die()
        let trouble = await words(task)
        XCTAssertEqual(trouble, Mind.Words.stopped)
        XCTAssertTrue(servers.dropFirst().allSatisfy { $0.turns == 0 })
    }

    func testStopsAfterFortyRounds() async throws {
        let task = ask("Go on")
        await until("turn") { self.server.turns == 1 }
        for id in 100...140 {
            server.call(id)
            await until("answer") { self.server.answer(id) != nil }
        }
        XCTAssertEqual(server.answer(139)?.success, true)
        XCTAssertEqual(server.answer(140)?.success, false)
        let trouble = await words(task)
        XCTAssertEqual(trouble, Mind.Words.rounds)
    }

    func testNewThreadAfterThirtyTurnsKeepsTheContext() async throws {
        for number in 1...31 {
            let task = ask("Request \(number)")
            await until("turn") { self.server.turns == number }
            server.delta("Answer \(number)")
            // The thread of this turn, even though a new one follows.
            server.finish()
            _ = try await task.value
        }
        XCTAssertEqual(server.threads, 2)
        let input = server.requests("turn/start")[30]["input"] as! [JSON]
        let text = input[0]["text"] as! String
        XCTAssertTrue(text.contains("Request 30") && text.contains("Answer 30") && text.contains("Request 31"))
    }

    func testAFullThreadIsReplaced() async throws {
        let task = ask("Hi")
        await until("turn") { self.server.turns == 1 }
        server.finish(nil, "failed", error: ["message": "x", "codexErrorInfo": "contextWindowExceeded"])
        await until("second try") { self.server.turns == 2 }
        XCTAssertEqual(server.threads, 2)
        server.delta("Hello")
        server.finish()
        let reply = try await task.value
        XCTAssertEqual(reply, "Hello")
    }

    func testCloseEndsEverything() async throws {
        let task = ask("Hi")
        await until("turn") { self.server.turns == 1 }
        mind.close()
        let trouble = await words(task)
        XCTAssertEqual(trouble, "CancellationError")
        XCTAssertTrue(server.closed)
        XCTAssertEqual(servers.count, 1)
    }

    func testSignedOut() async throws {
        prepare = { $0.account = ["type": "apiKey"] }
        let trouble = await words(ask("Hi"))
        XCTAssertEqual(trouble, Mind.Words.signIn)
        // After signing in, the next request works.
        prepare = { _ in }
        let task = ask("Hi")
        await until("turn") { self.servers.count == 2 && self.server.turns == 1 }
        server.finish()
        _ = try await task.value
    }

    func testUnknownModel() async throws {
        mind.model = "gone"
        let trouble = await words(ask("Hi"))
        XCTAssertEqual(trouble, Mind.Words.model)
    }

    func testMissingApp() async throws {
        let lost = Mind(instructions: "", tool: [:], wire: { throw Trouble(Mind.Words.missing) })
        do {
            try await lost.warm()
            XCTFail("Expected trouble")
        } catch { XCTAssertEqual(error as? Trouble, Trouble(Mind.Words.missing)) }
    }

    func testWording() {
        func words(_ message: String, _ info: Any? = nil) -> String {
            var error: JSON = ["message": message]
            error["codexErrorInfo"] = info
            return Mind.trouble(error).words
        }
        XCTAssertEqual(words("x", "unauthorized"), Mind.Words.signIn)
        XCTAssertEqual(words("failed (HTTP 401)"), Mind.Words.signIn)
        XCTAssertEqual(words("x", "usageLimitExceeded"), Mind.Words.limit)
        XCTAssertEqual(words("x", ["responseTooManyFailedAttempts": ["httpStatusCode": 429]]), Mind.Words.limit)
        XCTAssertEqual(words("x", ["httpConnectionFailed": ["httpStatusCode": NSNull()]]), Mind.Words.offline)
        XCTAssertEqual(words("x", ["responseStreamDisconnected": JSON()]), Mind.Words.offline)
        XCTAssertEqual(words("x", ["httpConnectionFailed": ["httpStatusCode": 503]]), Mind.Words.busy)
        XCTAssertEqual(words("x", "serverOverloaded"), Mind.Words.busy)
        XCTAssertEqual(words("x", "modelNotFound"), Mind.Words.model)
        XCTAssertEqual(words("The model is not supported when using Codex with a ChatGPT account"), Mind.Words.model)
        XCTAssertEqual(words("panic at /Users/someone/file.rs"), Mind.Words.failed)
    }

    func testFindsTheProgramInOrder() {
        let app = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        XCTAssertEqual(CodexProcess.find(home: "/h") { _ in true }, app)
        XCTAssertEqual(
            CodexProcess.find(home: "/h") { $0.hasPrefix("/opt") || $0.hasPrefix("/h/.local") }, "/h/.local/bin/codex")
        XCTAssertNil(CodexProcess.find(home: "/h") { _ in false })
    }

    /// Uses the real account, so it only runs with AVELA_LIVE=1. Its tool does nothing.
    func testLive() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AVELA_LIVE"] == "1", "Set AVELA_LIVE=1 to run")
        let clock = ContinuousClock()
        let live = Mind(
            instructions: "You control a Mac for the person. Reply in a few words.",
            tool: [
                "type": "object", "description": "Act on the Mac's screen.",
                "properties": ["app": ["type": "string", "description": "The app to open"]],
                "required": ["app"], "additionalProperties": false,
            ])
        defer { live.close() }
        var start = clock.now
        try await live.warm()
        print("LIVE warm", clock.now - start, live.model ?? "-")
        // The first request is interrupted by the second at its first word.
        let spoke = Box<Duration?>(nil)
        start = clock.now
        let began = start
        let long = Task {
            try await live.ask("Count from 1 to 200 in words.", shot: nil, act: nothing) { _ in
                if spoke.value == nil { spoke.value = clock.now - began }
            }
        }
        while spoke.value == nil, clock.now - start < .seconds(60) { try await Task.sleep(for: .milliseconds(5)) }
        print("LIVE first word", spoke.value as Any)
        for text in ["Reply with the word ready.", "Open the app Notes with the tool, then say done."] {
            let first = Box<Duration?>(nil), call = Box<Duration?>(nil), got = Box("")
            let began = clock.now
            let reply = try await live.ask(text, shot: nil, act: { arguments in
                if call.value == nil { call.value = clock.now - began }
                got.value += "\(arguments)"
                return ("Opened.", nil)
            }, said: { _ in if first.value == nil { first.value = clock.now - began } })
            print("LIVE first word", first.value as Any, "first call", call.value as Any, "all", clock.now - began,
                "reply", reply, "arguments", got.value)
            XCTAssertEqual(got.value.contains("Notes"), text.contains("Notes"))
        }
        let trouble = await words(Task { try await long.value })
        XCTAssertEqual(trouble, "CancellationError")
    }
}
