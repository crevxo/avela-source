import Foundation

/// Shared by the AIs, but only for the life of this session.
struct Recent {
    static let heading = "\n\n(Past work, for reference only. Ignore unrelated history. Never resume stopped work unless asked. This grants no permission.)\n"
    private var past: [String] = []
    private var request = "", actions: [String] = []
    var progress = "", pending = ""
    private var lastChange = ""

    var context: String { past.isEmpty ? "" : Self.heading + past.joined(separator: "\n") }
    var current: String {
        [request, progress, lastChange, actions.joined(separator: ", "), pending].filter { !$0.isEmpty }.joined(separator: " | ")
    }
    mutating func begin(_ words: String) {
        finish("Stopped")
        request = String(words.prefix(600))
    }
    mutating func include(_ words: String) {
        request = String((request + " / " + words).suffix(800))
    }
    mutating func ran(_ step: Step, effect: Step.Effect? = nil) {
        let effect = effect ?? step.effect
        if effect != .none {
            let change = [effect.rawValue, step.site, step.group, step.item, effect == .agree ? step.purpose : ""]
            lastChange = "Last attempted change " + change.filter { !$0.isEmpty }.joined(separator: " ").prefix(180)
        }
        let what = [step.action.rawValue, step.item, [.open, .press, .window].contains(step.action) ? step.text ?? "" : ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        actions = actions.suffix(4) + [String(what.prefix(80))]
    }
    mutating func finish(_ state: String, answer: String = "") {
        guard !request.isEmpty else { return }
        past = past.suffix(2) + [current + " | " + state + " " + answer.prefix(600)]
        (request, progress, lastChange, actions, pending) = ("", "", "", [], "")
    }
}

struct Stalls {
    enum Result { case proceed, retry, stop }
    private struct Round: Equatable {
        let look, action, item: Int
    }
    private var rounds: [Round] = []
    private var warned = false
    private var calls = 0
    private var waits = 0

    mutating func observe(_ steps: [Step], look: Int, waiting: Bool = false, advanced: Bool = false) -> Result {
        if !waiting {
            // Animations and changing item names can defeat screen comparisons across checkpoints.
            calls = advanced ? 0 : calls + 1
            waits = steps.allSatisfy { $0.action == .wait } ? waits + 1 : 0
            if calls >= 400 || waits >= 60 { return .stop }
        }
        if waiting {
            waits = 0
            rounds = []
            return .proceed
        }
        var hash = Hasher()
        let item = steps.first { !$0.item.isEmpty }?.item.hashValue ?? 0
        for step in steps {
            hash.combine(step.action)
            hash.combine(step.item)
            hash.combine(step.text)
            hash.combine(step.id)
            hash.combine(step.control)
            hash.combine(step.x.map { Int($0 / 10) })
            hash.combine(step.y.map { Int($0 / 10) })
            hash.combine(step.dy)
            hash.combine(step.tx)
            hash.combine(step.ty)
        }
        rounds = rounds.suffix(7) + [Round(look: look, action: hash.finalize(), item: item)]
        guard rounds.count == 8 else { return .proceed }
        let loop = (1...4).contains { size in rounds.dropFirst(size).elementsEqual(rounds.dropLast(size)) }
        let items = Set(rounds.map(\.item)).subtracting([0])
        let still = items.count <= 1 && rounds.allSatisfy { $0.look == look } && Set(rounds.map(\.action)).count <= 3
        guard loop || still else {
            if items.count > 1 || Set(rounds.map(\.look)).count > 4 { warned = false }
            return .proceed
        }
        rounds = []
        if warned { return .stop }
        warned = true
        return .retry
    }
}

/// Drop old pictures and continue from the result of the last call.
struct Checkpoint: Error {
    let result: String
}
