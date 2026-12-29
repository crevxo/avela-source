import Foundation
import Testing
@testable import Avela

/// Stands in for OpenAI's side of the line.
private final class FakeLine: LiveLine, @unchecked Sendable {
    var sent: [JSON] = []
    var closed = false
    var request: URLRequest?
    private var heard: (@Sendable (Result<Data, Error>) -> Void)?
    func open(_ request: URLRequest, heard: @escaping @Sendable (Result<Data, Error>) -> Void) {
        self.request = request
        self.heard = heard
    }
    func send(_ message: String) { sent.append(try! JSONSerialization.jsonObject(with: Data(message.utf8)) as! JSON) }
    func close() { closed = true }
    func say(_ event: JSON) { heard?(.success(try! JSONSerialization.data(withJSONObject: event))) }
    func fail(_ error: Error) { heard?(.failure(error)) }
    var kinds: [String] { sent.compactMap { $0["type"] as? String } }
    /// The number of the last request, which the answer has to carry.
    var run: String {
        let last = sent.last { $0["type"] as? String == "response.create" }
        return ((last?["response"] as? JSON)?["metadata"] as? JSON)?["run"] as? String ?? ""
    }
    func created(_ id: String) { say(["type": "response.created", "response": ["id": id, "metadata": ["run": run]] as JSON]) }
    func done(_ id: String, _ output: [JSON] = [], usage: JSON = [:]) {
        say(["type": "response.done", "response": ["id": id, "status": "completed", "metadata": ["run": run], "output": output, "usage": usage] as JSON])
    }
}

@MainActor @Suite(.serialized) struct LiveTests {
    private let line = FakeLine()
    private func make(key: String? = "sk-test") -> Live {
        Live(instructions: "Be Avela.", tool: Steps.schema, key: { key }, line: { [line] in line })
    }
    private func shot(_ byte: UInt8) -> Shot { Shot(jpeg: Data([byte]), area: .zero, display: 0, look: Int(byte)) }
    private func until(_ what: () -> Bool) async {
        for _ in 0..<300 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(what())
    }
    private func ready() async {
        line.say(["type": "session.updated"])
        await until { line.kinds.contains("response.create") }
    }

    @Test func saysNothingWithoutAKey() async {
        let live = make(key: nil)
        await #expect(throws: Trouble.self) {
            try await live.ask("Hi", spoken: false, more: "", shot: nil, act: { _ in ("", nil) }, said: { _ in })
        }
        #expect(line.request == nil)
    }
    @Test func soundFromBeforeTheLineComesFirstAndOnce() async throws {
        let live = make()
        live.hear(Data(repeating: 1, count: 100_000))
        try live.wake()
        live.hear(Data([2, 2]))
        let task = Task { try await live.ask("Open Notes", spoken: true, more: "", shot: shot(1), act: { _ in ("", nil) }, said: { _ in }) }
        try? await Task.sleep(for: .milliseconds(20))
        // Only the settings go out before the other side is ready.
        #expect(line.kinds == ["session.update"])
        await ready()
        #expect(line.kinds == ["session.update", "input_audio_buffer.append", "input_audio_buffer.commit", "conversation.item.create", "response.create"])
        // A second and a half from before, and what came since.
        #expect(Data(base64Encoded: line.sent[1]["audio"] as! String)?.count == 72_002)
        #expect(line.request?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        line.created("r1")
        line.say(["type": "response.output_text.delta", "response_id": "r1", "delta": "Done"])
        line.done("r1")
        #expect(try await task.value == "Done")
    }
    @Test func aLineThatGoesDeadIsNoticedAtAnyPoint() async {
        let live = make()
        live.patience = .milliseconds(200)
        let task = Task { try await live.ask("Click it", spoken: false, more: "", shot: nil, act: { _ in
            // A step may take longer than that.
            try? await Task.sleep(for: .milliseconds(500))
            return ("Done", nil)
        }, said: { _ in }) }
        await until { line.kinds.contains("session.update") }
        await ready()
        line.created("r1")
        line.done("r1", [["type": "function_call", "call_id": "c1", "arguments": "{}"]])
        await until { line.kinds.filter { $0 == "response.create" }.count == 2 }
        await #expect(throws: Trouble.self) { try await task.value }
        #expect(line.closed)
    }
    @Test func theLimitHoldsInTheMiddleOfATask() async {
        let live = make()
        var money = 0.001, steps = 0
        live.spent = { money -= $0 }
        live.mayGoOn = { money > 0 }
        let task = Task { try await live.ask("Click it", spoken: false, more: "", shot: nil, act: { _ in steps += 1; return ("", nil) }, said: { _ in }) }
        await until { line.kinds.contains("session.update") }
        await ready()
        line.created("r1")
        line.done("r1", [["type": "function_call", "call_id": "c1", "arguments": "{}"]], usage: ["output_tokens": 1000])
        await #expect(throws: Live.OverLimit.self) { try await task.value }
        await #expect(throws: Live.OverLimit.self) { try await live.ask("More", spoken: false, more: "", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        #expect(steps == 0)
    }
    @Test func aStepIsDoneAndTheNewPictureGoesBack() async throws {
        let live = make()
        let task = Task { try await live.ask("Click it", spoken: false, more: "", shot: shot(1), act: { arguments in
            #expect(arguments as? String == "{\"steps\":[]}")
            return ("Clicked", Shot(jpeg: Data([9]), area: .zero, display: 0, look: 9))
        }, said: { _ in }) }
        await until { line.kinds.contains("session.update") }
        await ready()
        line.created("r1")
        line.done("r1", [["type": "function_call", "call_id": "c1", "name": "desktop", "arguments": "{\"steps\":[]}"]])
        await until { line.kinds.filter { $0 == "response.create" }.count == 2 }
        let result = line.sent.compactMap { $0["item"] as? JSON }.first { $0["type"] as? String == "function_call_output" }
        #expect(result?["output"] as? String == "Clicked" && result?["call_id"] as? String == "c1")
        line.created("r2")
        line.done("r2")
        #expect(try await task.value == "")
    }
    @Test func theNextClauseStopsTheAnswerToTheFirst() async throws {
        let live = make()
        let first = Task { try await live.ask("Open Gmail", spoken: false, more: "", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        await until { line.kinds.contains("session.update") }
        await ready()
        line.created("r1")
        try? await Task.sleep(for: .milliseconds(20))
        let second = Task { try await live.ask("and write to Andrew", spoken: false, more: "", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(line.kinds.contains("response.cancel"))
        await until { line.kinds.filter { $0 == "response.create" }.count == 2 }
        // The old answer still arrives, and must not count for the new request.
        line.say(["type": "response.output_text.delta", "response_id": "r1", "delta": "Old"])
        line.created("r2")
        line.say(["type": "response.output_text.delta", "response_id": "r2", "delta": "New"])
        line.done("r2")
        #expect(try await second.value == "New")
    }
    @Test func aRefusedKeyIsExplained() async {
        let live = make()
        let task = Task { try await live.ask("Hi", spoken: false, more: "", shot: nil, act: { _ in ("", nil) }, said: { _ in }) }
        await until { line.request != nil }
        line.fail(Live.refusal(401))
        await #expect(throws: Live.refusal(401)) { try await task.value }
        #expect(line.closed)
    }
    @Test func onlyTheLastTwoPicturesStay() async throws {
        let live = make()
        for i in 1...4 {
            let task = Task { try await live.ask("Go", spoken: false, more: "", shot: shot(UInt8(i)), act: { _ in ("", nil) }, said: { _ in }) }
            if i == 1 { await until { line.kinds.contains("session.update") }; line.say(["type": "session.updated"]) }
            await until { line.kinds.filter { $0 == "response.create" }.count == i }
            line.created("r\(i)")
            line.done("r\(i)")
            _ = try await task.value
        }
        #expect(line.kinds.filter { $0 == "conversation.item.delete" }.count == 2)
    }
    @Test func moneyIsCountedFromWhatOpenAIReports() {
        let usage: JSON = [
            "input_token_details": [
                "text_tokens": 1_000_000, "audio_tokens": 100_000, "image_tokens": 0,
                "cached_tokens_details": ["text_tokens": 500_000, "audio_tokens": 0],
            ] as JSON,
            "output_tokens": 10_000,
        ]
        // 0.5 x 4 + 0.5 x 0.40 + 0.1 x 32 + 0.01 x 24
        #expect(abs(Live.cost(usage, .full) - 5.64) < 0.0001)
        #expect(Live.cost([:], .full) == 0)
    }
}
