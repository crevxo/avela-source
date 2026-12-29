import Foundation
import Testing
@testable import Avela

@MainActor struct MemoryTests {
    @Test func itKeepsWhatItWasToldAndNoSecrets() throws {
        let name = "avela-test-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let memory = Memory(store)
        #expect(memory.ledger.isEmpty)
        let sam = try memory.add("Sam means  Sam Ortiz"), safari = try memory.add("Use Safari")
        #expect(try memory.add("sam means Sam Ortiz") == sam && memory.facts.count == 2)
        #expect(throws: (any Error).self) { try memory.add("My password is hunter22") }
        #expect(throws: (any Error).self) { try memory.add(String(repeating: "a", count: 201)) }
        #expect(memory.ledger.contains("m1: Sam means Sam Ortiz"))
        memory.remove(sam.id)
        // The next one doesn't get an id that is still in the conversation for another.
        #expect(Memory(store).facts == [safari])
        #expect(try memory.add("Third").id == 3)
        for i in 0..<38 { _ = try memory.add("Fact \(i)") }
        #expect(throws: (any Error).self) { try memory.add("One too many") }
        #expect(Memory.wanted("What do you remember?") && !Memory.wanted("remember the milk"))
    }
    private func step(_ action: Step.Action, _ text: String? = nil, dy: Int? = nil) -> Step {
        var step = Step(action: action)
        (step.text, step.dy) = (text, dy)
        return step
    }
    @Test func undoTakesTheLastRequestOnly() {
        var trail = Trail()
        trail.add(step(.type, "old"), in: "Notes", on: "", for: 1)
        trail.add(step(.press, "cmd+t"), in: "Safari", on: "", for: 2)
        trail.add(step(.type, "cats\nand dogs"), in: "Safari", on: "", for: 2)
        #expect(trail.take()?.done.map(Trail.line) == ["pressed cmd+t in Safari", "typed “cats / and dogs” in Safari"])
        #expect(trail.take()?.done.count == 1 && trail.take() == nil)
        trail.add(step(.type, "late"), in: "Notes", on: "", for: 3)
        #expect(trail.take(.now.addingTimeInterval(400)) == nil)
    }
    @Test func onlyWhatIsCertainGoesBackWithoutTheAI() {
        func done(_ step: Step, _ app: String = "Safari") -> Trail.Done { .init(step: step, app: app, target: "") }
        #expect(Trail.back([done(step(.scroll, dy: 500)), done(step(.scroll, dy: 300))], windowMoved: false)?.dy == -800)
        #expect(Trail.back([done(step(.window, "left"))], windowMoved: true)?.text == "back" && Trail.back([done(step(.window, "left"))], windowMoved: false) == nil)
        #expect(Trail.back([done(step(.type, "a"))], windowMoved: true) == nil && Trail.back([], windowMoved: true) == nil)
        for yes in ["Undo that.", "no undo that", "Take that back"] { #expect(Trail.wanted(yes), "\(yes)") }
        for no in ["undo", "undo the last sentence", "take back the car"] { #expect(!Trail.wanted(no), "\(no)") }
    }
}
