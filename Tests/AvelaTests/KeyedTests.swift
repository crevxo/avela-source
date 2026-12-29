import CoreGraphics
import Foundation
import Testing
@testable import Avela

/// Stands in for the other AIs and remembers what it was sent.
private final class FakeWeb: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)], seen: [(path: String, headers: [String: String], body: JSON)] = []
    init(_ answers: [(Int, String)]) { self.answers = answers }
    var requests: [(path: String, headers: [String: String], body: JSON)] { lock.withLock { seen } }
    var send: Keyed.Send { { request in
        try self.lock.withLock {
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } ?? [:]
            self.seen.append((request.url!.path(), request.allHTTPHeaderFields ?? [:], body))
            guard !self.answers.isEmpty else { throw URLError(.cannotConnectToHost) }
            let (status, text) = self.answers.removeFirst()
            return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    } }
}
@MainActor
struct KeyedTests {
    private static let claudeModels = #"{"data":[{"id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","capabilities":{"effort":{"supported":true},"image_input":{"supported":true}}},{"id":"claude-sonnet-5-6","display_name":"Claude Sonnet 5.6","capabilities":{"effort":{"supported":true}}},{"id":"claude-old","display_name":"Old","capabilities":{"image_input":{"supported":false}}}]}"#
    private static let otherModels = #"{"data":[{"id":"models/gemini-9","created":5},{"id":"models/gemini-8","created":4},{"id":"models/gemini-embedding-1"},{"id":"gpt-9-instruct"},{"id":"models/gemini-9-flash-image"}]}"#
    private func shot(_ byte: UInt8) -> Shot { Shot(jpeg: Data([byte]), area: .zero, display: 0, look: 0) }
    private func thinker(_ maker: Maker, _ web: FakeWeb, key: String? = "secret", address: String? = nil) -> Keyed {
        let mind = Keyed(maker, instructions: "rules", tool: Steps.schema, address: address, key: { key }, send: web.send)
        mind.model = nil
        return mind
    }

    @Test func claudeActsAndAnswers() async throws {
        let thought = #"{"type":"thinking","thinking":"","signature":"abc"}"#
        let web = FakeWeb([
            (200, Self.claudeModels),
            (200, #"{"stop_reason":"tool_use","content":[\#(thought),{"type":"tool_use","id":"t1","name":"desktop","input":{"steps":[{"action":"press","text":"esc"}]}}]}"#),
            (200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"All set"}]}"#),
        ])
        let mind = thinker(.claude, web)
        let steps = Box<[Step]>([]), said = Box<[String]>([])
        let reply = try await mind.ask("Close it", shot: shot(1), act: { arguments in
            steps.value = try Steps.parse(arguments)
            return ("Pressed.", Shot(jpeg: Data([2]), area: .zero, display: 0, look: 0))
        }, said: { said.value.append($0) })
        #expect(reply == "All set" && said.value == ["All set"] && steps.value.map(\.text) == ["esc"])
        #expect(mind.models.map(\.id) == ["claude-haiku-5-5", "claude-sonnet-5-6"] && mind.model == "claude-sonnet-5-6")

        let sent = web.requests
        #expect(sent.map(\.path) == ["/v1/models", "/v1/messages", "/v1/messages"])
        #expect(sent[1].headers["x-api-key"] == "secret" && sent[1].headers["Authorization"] == nil && sent[1].headers["anthropic-version"] == "2026-10-21")
        #expect((sent[1].body["output_config"] as? JSON)?["effort"] as? String == "low")
        let talk = try #require(sent[2].body["messages"] as? [JSON])
        #expect(talk.count == 3)
        // What it thought goes back as it came, and the picture is part of the result.
        #expect(((talk[1]["content"] as? [JSON])?.first)?["signature"] as? String == "abc")
        let result = try #require((talk[2]["content"] as? [JSON])?.first), parts = try #require(result["content"] as? [JSON])
        #expect(result["tool_use_id"] as? String == "t1" && parts.map { $0["type"] as? String } == ["text", "image"])
    }
    @Test func theOthersActAndAnswerAndTheTalkGoesOn() async throws {
        func say(_ text: String) -> String { #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"\#(text)"}}]}"# }
        let web = FakeWeb([
            (200, Self.otherModels),
            (200, #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":"I will wait","tool_calls":[{"id":"c1","type":"function","extra_content":{"google":{"thought_signature":"sig"}},"function":{"name":"desktop","arguments":"{\"steps\":[{\"action\":\"wait\"}]}"}},{"id":"c2","type":"function","function":{"name":"desktop","arguments":"{}"}}]}}]}"#),
            (200, say("First")), (200, say("Second")),
        ])
        let mind = thinker(.gemini, web), runs = Box(0)
        let act: Thinker.Act = { _ in runs.value += 1; return ("", Shot(jpeg: Data([1]), area: .zero, display: 0, look: 0)) }
        #expect(try await mind.ask("One", shot: shot(1), act: act, said: { _ in }) == "First")
        #expect(try await mind.ask("Two", shot: nil, act: act, said: { _ in }) == "Second")
        // Only the first call of the two ran.
        #expect(runs.value == 1 && mind.models.map(\.id) == ["gemini-9", "gemini-8"])
        let sent = web.requests
        #expect(sent[1].path == "/v1beta/openai/chat/completions" && sent[1].headers["Authorization"] == "Bearer secret")
        let talk = try #require(sent[2].body["messages"] as? [JSON])
        #expect(talk.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "tool"])
        let call = try #require((talk[2]["tool_calls"] as? [JSON])?.first)
        #expect(((call["extra_content"] as? JSON)?["google"] as? JSON)?["thought_signature"] as? String == "sig")
        // The same picture isn't sent, and paid for, again.
        #expect((talk[3]["content"] as? String)?.contains("exactly the same") == true)
        #expect((sent[3].body["messages"] as? [JSON])?.count == 7)
    }
    @Test func aStoppedRequestLeavesNoOpenCallBehind() async throws {
        let web = FakeWeb([
            (200, Self.claudeModels),
            (200, #"{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t1","name":"desktop","input":{}}]}"#),
            (200, #"{"stop_reason":"end_turn","content":[]}"#),
        ])
        let mind = thinker(.claude, web)
        await #expect(throws: CancellationError.self) { try await mind.ask("One", shot: nil, act: { _ in throw CancellationError() }, said: { _ in }) }
        #expect(try await mind.ask("Two", shot: nil, act: { _ in ("", nil) }, said: { _ in }) == "")
        let talk = try #require(web.requests[2].body["messages"] as? [JSON])
        let text = try #require((talk.first?["content"] as? [JSON])?.first?["text"] as? String)
        #expect(talk.count == 1 && text.contains("“One”") && text.hasSuffix("Two"))
    }
    @Test func itSaysWhatIsWrong() async throws {
        func words(_ status: Int, _ body: String, _ maker: Maker = .claude) async -> String {
            do { try await thinker(maker, FakeWeb([(status, body), (status, body)])).warm(); return "" } catch { return error.localizedDescription }
        }
        #expect(await words(401, "{}").contains("didn’t accept your key"))
        #expect(await words(400, #"{"error":{"message":"Your credit balance is too low"}}"#).contains("no credit left"))
        #expect(await words(429, "{}").contains("too many requests"))
        #expect(await words(529, "{}").contains("having trouble"))
        #expect(await words(200, #"{"data":[]}"#).contains("no model that can see"))
        let none = thinker(.claude, FakeWeb([]), key: nil)
        await #expect(throws: Trouble("Add your Claude API key in Avela’s settings.")) { try await none.warm() }
        await #expect(throws: (any Error).self) { try await thinker(.local, FakeWeb([])).warm() }
    }
    @Test func onlyWhatItSaysLastIsTheAnswer() async throws {
        let web = FakeWeb([
            (200, Self.claudeModels),
            (200, #"{"stop_reason":"tool_use","content":[{"type":"text","text":"I will open it"},{"type":"tool_use","id":"t1","name":"desktop","input":{}}]}"#),
            (200, #"{"stop_reason":"end_turn","content":[]}"#),
        ])
        let said = Box<[String]>([])
        #expect(try await thinker(.claude, web).ask("Open it", shot: nil, act: { _ in ("", nil) }, said: { said.value.append($0) }) == "" && said.value.isEmpty)
    }
    @Test func modelsThatSeeAreListedWhateverTheyAreCalled() {
        let list: [JSON] = [["id": "qwen3-vl-8b-instruct"], ["id": "gpt-3.5-turbo-instruct"], ["id": "gpt-9"]]
        #expect(Maker.local.usable(list).count == 3 && Maker.openAI.usable(list).map(\.id) == ["gpt-9"])
    }
    @Test func theChosenOneIsNeverSwappedForAnother() {
        #expect(Session.thinker(.chatGPT) is Mind && Session.thinker(.claudeCode) is ClaudeCode)
        for maker in Maker.allCases where maker != .chatGPT && maker != .claudeCode { #expect((Session.thinker(maker) as? Keyed)?.maker == maker) }
    }
    @Test func aBusyServerIsAskedOnceMore() async throws {
        let web = FakeWeb([(529, "{}"), (200, Self.claudeModels)])
        try await thinker(.claude, web).warm()
        #expect(web.requests.count == 2)
    }
    @Test func keysOnlyTravelEncrypted() {
        #expect(Maker.url("https://a.b/v1/")?.absoluteString == "https://a.b/v1" && Maker.url("http://localhost:1234/v1") != nil && Maker.url("http://studio.local:1234/v1") != nil)
        #expect(Maker.url("http://a.b/v1") == nil && Maker.url("ftp://a.b") == nil && Maker.url("") == nil && Maker.url("https://me:pw@a.b") == nil && Maker.url("http://localhost.evil.com/v1") == nil)
    }
}
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
