import Foundation
import Testing
@testable import Avela

/// Answers like Claude Code does, one line of JSON at a time.
private final class FakeClaude: Wire, @unchecked Sendable {
    var answers: [String], sent: [JSON] = [], closed = false, error = false, interrupts = false
    var rejected = false
    var reset: Double?
    private var line: (@Sendable (Data) -> Void)?
    init(_ answers: [String]) { self.answers = answers }
    func open(line: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws { self.line = line }
    func send(_ message: JSON) {
        sent.append(message)
        if message["type"] as? String == "control_request" {
            guard interrupts else { return }
            for event in [
                ["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "Left over"]]],
                ["type": "control_response"], ["type": "result", "subtype": "error_during_execution", "is_error": true],
            ] as [JSON] { line?(try! JSONSerialization.data(withJSONObject: event)) }
            return
        }
        guard !answers.isEmpty else { return }
        let text = answers.removeFirst()
        if rejected {
            var info: JSON = ["status": "rejected"]
            info["resetsAt"] = reset
            let event: JSON = ["type": "rate_limit_event", "rate_limit_info": info]
            line?(try! JSONSerialization.data(withJSONObject: event))
        }
        for event in [
            ["type": "stream_event", "event": ["type": "message_start"]],
            ["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]]],
            ["type": "result", "subtype": "success", "is_error": error, "result": text],
        ] as [JSON] { line?(try! JSONSerialization.data(withJSONObject: event)) }
    }
    func close() { closed = true }
    func parts(_ i: Int) -> [JSON] { (sent[i]["message"] as? JSON)?["content"] as? [JSON] ?? [] }
}
@MainActor
struct ClaudeCodeTests {
    private func shot(_ byte: UInt8) -> Shot { Shot(jpeg: Data([byte]), area: .zero, display: 0, look: 0) }
    private final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

    @Test func switchingClaudeAccounts() throws {
        func read(_ json: String) throws -> ClaudeCode.Account {
            try JSONDecoder().decode(ClaudeCode.Account.self, from: Data(json.utf8))
        }
        let first = try read(#"{"loggedIn":true,"authMethod":"claude.ai","email":"a@example.org"}"#)
        let other = try read(#"{"loggedIn":true,"authMethod":"claude.ai","email":"b@example.org"}"#)
        let offline = try read(#"{"loggedIn":false}"#)
        let api = try read(#"{"loggedIn":true,"authMethod":"api_key"}"#)
        #expect(first.active && other.changed(from: first))
        #expect(!first.changed(from: first) && !offline.changed(from: first))
        #expect(!api.active && first.changed(from: offline))
    }

    @Test func usageLimitUsesTheBackupUntilDisabled() async throws {
        let primary = FakeClaude(["You've hit your limit · resets later"])
        primary.error = true
        let second = FakeClaude(["Done", "Again"])
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in primary })
        mind.makeBackup = { ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in second }) }
        mind.fallbackEnabled = true
        let act: Thinker.Act = { _ in ("", nil) }
        #expect(try await mind.ask("One", shot: shot(1), act: act, said: { _ in }) == "Done")
        #expect(try await mind.ask("Two", shot: nil, act: act, said: { _ in }) == "Again")
        #expect(primary.sent.count == 1 && second.sent.count == 2)
        #expect(second.parts(0).first?["type"] as? String == "image")
        mind.fallbackEnabled = false
        #expect(second.closed)
        primary.answers = ["usage limit"]
        await #expect(throws: ClaudeCode.usageLimit) { try await mind.ask("Three", shot: nil, act: act, said: { _ in }) }
        #expect(ClaudeCode.trouble("context limit") != ClaudeCode.usageLimit)
        #expect(ClaudeCode.trouble("not logged in") != ClaudeCode.usageLimit)
    }

    @Test(arguments: [3600, 14400])
    func retryDeadlineSurvivesRestart(seconds: Int) async throws {
        let name = UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        store.set(true, forKey: "claudeToChatGPT")
        let start = Date(timeIntervalSince1970: 1800000000)
        let first = FakeClaude(["Usage limit"])
        first.error = true
        first.rejected = true
        if seconds != 3600 { first.reset = start.timeIntervalSince1970 + Double(seconds) }
        let plan = FakeClaude(["Backup", "Still backup"])
        let primary = FakeClaude(["Back"])
        func client(_ wire: FakeClaude, _ elapsed: Int) -> ClaudeCode {
            let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in wire })
            mind.now = { start.addingTimeInterval(Double(elapsed)) }
            mind.restoreFallback(from: store)
            mind.makeBackup = { ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in plan }) }
            return mind
        }
        let act: Thinker.Act = { _ in ("", nil) }
        let initial = client(first, 0)
        #expect(try await initial.ask("One", shot: nil, act: act, said: { _ in }) == "Backup")
        initial.close()
        let next = client(primary, seconds - 1)
        #expect(try await next.ask("Two", shot: nil, act: act, said: { _ in }) == "Still backup")
        #expect(primary.sent.isEmpty)
        next.now = { start.addingTimeInterval(Double(seconds)) }
        #expect(try await next.ask("Three", shot: nil, act: act, said: { _ in }) == "Back")
        next.close()
    }

    @Test func fallbackUsesItsOwnModel() async throws {
        let name = UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        store.set(true, forKey: "claudeToChatGPT")
        store.set("backup-model", forKey: ClaudeCode.fallbackModelKey)
        let primary = FakeClaude(["Usage limit"])
        primary.error = true
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in primary })
        let plan = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in FakeClaude(["OK"]) })
        mind.makeBackup = { plan }
        mind.restoreFallback(from: store)
        let original = mind.model
        _ = try await mind.ask("Test", shot: nil, act: { _ in ("", nil) }, said: { _ in })
        #expect(plan.model == "backup-model" && mind.model == original)
        mind.close()
    }

    @Test func structuredRejectionWithoutLimitText() async throws {
        let wire = FakeClaude(["Request failed"])
        wire.error = true
        wire.rejected = true
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in wire })
        await #expect(throws: ClaudeCode.usageLimit) {
            try await mind.ask("One", shot: nil, act: { _ in ("", nil) }, said: { _ in })
        }
    }

    @Test func noReplayAfterAnAction() async throws {
        let wire = FakeClaude([#"{"steps":[{"action":"press","text":"esc"}]}"#, "Usage limit"])
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in wire })
        mind.fallbackEnabled = true
        mind.makeBackup = { Issue.record("Replayed an action"); return mind }
        await #expect(throws: Trouble.self) {
            try await mind.ask("Close", shot: nil, act: { _ in wire.error = true; return ("Done", nil) }, said: { _ in })
        }
        #expect(wire.sent.count == 2)
    }

    @Test func itActsThenAnswers() async throws {
        let fake = FakeClaude(["```json\n{\"steps\":[{\"action\":\"press\",\"text\":\"esc\"}]}\n```", "All set", "-"])
        let mind = ClaudeCode(instructions: "", tool: Steps.schema, model: nil, wire: { _, _ in fake })
        let steps = Box<[Step]>([]), said = Box<[String]>([])
        let act: Thinker.Act = { steps.value += try Steps.parse($0); return ("Pressed.", Shot(jpeg: Data([2]), area: .zero, display: 0, look: 0)) }
        #expect(try await mind.ask("/close it", shot: shot(1), act: act, said: { said.value.append($0) }) == "All set")
        #expect(steps.value.map(\.text) == ["esc"] && Set(said.value) == ["All set"])
        #expect(fake.parts(0).map { $0["type"] as? String } == ["image", "text"] && fake.parts(1).first?["type"] as? String == "image")
        // A hyphen stands for an empty message.
        #expect(try await mind.ask("Thanks", shot: nil, act: act, said: { _ in }) == "" && !fake.closed)
    }
    @Test func aStoppedOneStartsAnew() async throws {
        let wires = Box<[FakeClaude]>([])
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in
            let fake = FakeClaude(wires.value.isEmpty ? [] : ["Hi"])
            wires.value.append(fake)
            return fake
        })
        let task = Task { try await mind.ask("One", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        while wires.value.first?.sent.isEmpty ?? true { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await mind.ask("Two", shot: nil, act: { _ in ("", nil) }, said: { _ in }) == "Hi")
        #expect(wires.value.count == 2 && wires.value[0].closed)
        #expect((wires.value[1].parts(0).last?["text"] as? String)?.contains("“One”") == true)
    }
    /// What the real one does with an interrupt: the rest of the old answer, then a result that is an error.
    @Test func cuttingOffKeepsTheConversation() async throws {
        let count = Box(0), fake = FakeClaude([])
        fake.interrupts = true
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in count.value += 1; return fake })
        let task = Task { try await mind.ask("One", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        while fake.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        fake.answers = ["Two it is"]
        let said = Box<[String]>([])
        task.cancel()
        // At once, before the first one has noticed.
        #expect(try await mind.ask("Two", shot: nil, act: { _ in ("", nil) }, said: { said.value.append($0) }) == "Two it is")
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(count.value == 1 && !fake.closed && fake.sent.count == 3 && !said.value.contains("Left over"))
    }
    @Test func onceClosedItStaysClosed() async throws {
        let count = Box(0)
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil, wire: { _, _ in count.value += 1; return FakeClaude([]) })
        let task = Task { try await mind.ask("One", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        while count.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        mind.close()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(count.value == 1)
        // The window can close before the check has begun.
        let check = Task { try await ClaudeCode.isSignedIn() }
        check.cancel()
        _ = try? await check.value
    }
    @Test func aRequestTakesNoneOfItsTools() {
        let list = ClaudeCode.arguments("m", "i")
        func after(_ name: String) -> String? { list.firstIndex(of: name).map { list[$0 + 1] } }
        #expect(after("--tools") == "" && after("--setting-sources") == "" && list.contains("--strict-mcp-config") && list.contains("--disable-slash-commands"))
        #expect(CodexProcess.environment().keys.allSatisfy { !$0.hasPrefix("CLAUDE") && !$0.hasPrefix("ANTHROPIC_") })
    }
    /// The real program, as long as nobody is signed in to it.
    @Test(.enabled(if: ClaudeCode.find() != nil))
    func theRealOneSaysWhenNobodyIsSignedIn() async throws {
        guard try await !ClaudeCode.isSignedIn() else { return }
        let mind = ClaudeCode(instructions: "", tool: [:], model: nil)
        defer { mind.close() }
        await #expect(throws: Trouble("Claude Code isn’t signed in. Open Avela’s settings to see how.")) { try await mind.ask("Hi", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
    }
}
