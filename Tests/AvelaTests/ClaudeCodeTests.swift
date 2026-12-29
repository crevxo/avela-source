import Foundation
import Testing
@testable import Avela

/// Answers like Claude Code does, one line of JSON at a time.
private final class FakeClaude: Wire, @unchecked Sendable {
    var answers: [String], sent: [JSON] = [], closed = false, error = false, interrupts = false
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
