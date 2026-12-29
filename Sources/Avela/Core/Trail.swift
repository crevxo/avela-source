import Foundation

/// What Avela did in the last few requests, so that “undo that” can take back that and
/// nothing the person did. It is only kept while Avela runs.
struct Trail {
    struct Done { let step: Step, app: String, target: String }
    struct Request {
        let id: Int
        var done: [Done] = []
        /// The drawings as they were before it, once it has changed one.
        var cards: [String: Drawing]?
        /// The same for the memory.
        var facts: [Memory.Fact]?
        var at = Date.now
    }
    private(set) var requests: [Request] = []
    private static let most = 6, steps = 40

    private mutating func change(_ id: Int, _ work: (inout Request) -> Void) {
        if requests.last?.id != id { requests = requests.suffix(Self.most - 1) + [Request(id: id)] }
        work(&requests[requests.count - 1])
        requests[requests.count - 1].at = .now
    }
    mutating func add(_ step: Step, in app: String, on target: String, for id: Int) {
        change(id) { $0.done = $0.done.suffix(Self.steps - 1) + [Done(step: step, app: app, target: target)] }
    }
    mutating func draws(over cards: [String: Drawing], for id: Int) { change(id) { if $0.cards == nil { $0.cards = cards } } }
    mutating func remembers(over facts: [Memory.Fact], for id: Int) { change(id) { if $0.facts == nil { $0.facts = facts } } }
    mutating func forget() { requests = [] }
    /// The last one, as long as “that” can still mean it. Saying it again goes further back.
    mutating func take(_ now: Date = .now) -> Request? {
        guard let last = requests.popLast(), now.timeIntervalSince(last.at) < 300 else { requests = []; return nil }
        return last
    }

    nonisolated static func wanted(_ words: String) -> Bool {
        var said = Session.bare(words)
        for extra in ["no ", "wait ", "avela ", "please ", "can you ", "oh ", "actually "] where said.hasPrefix(extra) { said = String(said.dropFirst(extra.count)) }
        if said.hasSuffix(" please") { said = String(said.dropLast(7)) }
        return ["undo that", "undo it", "undo this", "undo what you did", "undo what you just did", "undo all that", "undo all of that", "undo everything you did", "take that back", "take it back", "revert that"].contains(said)
    }
    /// One step the other way, where that is certain. Everything else is for the AI.
    static func back(_ done: [Done], windowMoved: Bool) -> Step? {
        guard let first = done.first else { return nil }
        if done.allSatisfy({ $0.step.action == .scroll && $0.app == first.app }) {
            var step = first.step
            step.dy = max(-3000, min(3000, -done.reduce(0) { $0 + ($1.step.dy ?? 0) }))
            return step
        }
        if done.count == 1, first.step.action == .window, first.step.text != Windows.Place.back.rawValue, windowMoved {
            var step = Step(action: .window)
            step.text = Windows.Place.back.rawValue
            return step
        }
        return nil
    }
    static func ask(_ done: [Done]) -> String {
        """


        (They want back how it was before your last task. This is what you did, oldest first:
        \(done.map { "- " + line($0) }.joined(separator: "\n"))
        Take back only that, newest first, in the way that app does it, such as cmd+z, closing the tab you opened or clicking again. \
        Look after every step and stop as soon as it is as before. Leave alone what they did themselves, and never undo further than your own steps. \
        If something can't be taken back, such as a message that was sent, say so in one line. Not said by the user)
        """
    }
    static func line(_ done: Done) -> String {
        let step = done.step, place = done.app.isEmpty ? "" : " in \(done.app)", target = done.target.isEmpty ? "something" : "“\(done.target.prefix(60))”"
        func short(_ text: String?) -> String {
            let line = (text ?? "").split(whereSeparator: \.isNewline).joined(separator: " / ")
            return "“\(line.prefix(80))\(line.count > 80 ? "…" : "")”"
        }
        let what = switch step.action {
        case .open: "opened \(short(step.text))"
        case .click: "clicked \(target)\(place)"
        case .doubleClick: "double-clicked \(target)\(place)"
        case .rightClick: "right-clicked \(target)\(place)"
        case .drag: "dragged something\(place)"
        case .scroll: "scrolled \(abs(step.dy ?? 0)) points \((step.dy ?? 0) < 0 ? "up" : "down")\(place)"
        case .press: "pressed \(step.text ?? "")\(place)"
        case .type: "typed \(short(step.text))\(place)"
        case .window: "moved the window\(place): \(step.text ?? "")"
        case .openChat: "opened a chat in the Claude app"
        default: step.action.rawValue
        }
        return what + (step.effect == .none ? "" : " (\(step.effect.rawValue))")
    }
}
