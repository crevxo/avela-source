import Observation
import SwiftUI

/// What the app is doing, as the bar shows it.
@MainActor @Observable
final class Agent {
    init() {}
    /// A copy that stays as it is while the other goes on.
    init(like other: Agent) {
        (phase, title, signingIn, question) = (other.phase, other.title, other.signingIn, other.question)
        draft = other.draft
    }
    enum Phase { case idle, connecting, listening, thinking, acting, paused }

    var phase = Phase.idle
    /// The request, or what the AI calls it: “Closing unrelated tabs”.
    var title = ""
    /// What has been heard so far.
    var heard = ""
    var draft = ""
    var signingIn = false
    var waiting = false
    /// Something only the person can decide, before it happens.
    struct Question: Identifiable {
        let id = UUID()
        /// “Tab to send”
        let words: String
        /// Keep page labels out of voice approval matching.
        var scope = ""
        let keyOnly: Bool
        let answer: (Bool) -> Void
    }
    var question: Question?
    /// Kept out of observation. It changes many times a second.
    @ObservationIgnored var level = 0.0
    @ObservationIgnored var pillHeight: CGFloat = 25

    @ObservationIgnored var submit: (String) -> Void = { _ in }
    @ObservationIgnored var listen: () -> Void = {}
    @ObservationIgnored var stop: () -> Void = {}
    /// A click on the drop.
    @ObservationIgnored var tap: () -> Void = {}
    /// The X on the bar: back into the Dock.
    @ObservationIgnored var close: () -> Void = {}
    /// What a right click on it offers.
    @ObservationIgnored var menu: () -> NSMenu? = { nil }
    var tapLabel: String {
        switch phase {
        case .thinking, .acting: "Interrupt and talk"
        case .paused: "Waiting for you"
        default: "Stop listening"
        }
    }

    var working: Bool { phase != .idle }
    var label: String {
        if waiting { return "Waiting for you" }
        return switch phase {
        case .idle: ""
        case .connecting: "Connecting…"
        case .listening: "Listening"
        case .paused: question != nil ? "Waiting for you" : signingIn ? "Your turn to sign in" : "Paused"
        case .thinking, .acting: !aside.isEmpty ? aside : title.isEmpty ? "Working" : title
        }
    }
    /// What it makes of something that was just said, for a moment instead of the title.
    private(set) var aside = ""
    @ObservationIgnored private var asides = 0
    func mention(_ text: String, next: Bool = false) {
        asides += 1
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " "), whole = line.prefix(1).uppercased() + line.dropFirst() + (next && !line.lowercased().hasSuffix(" next") ? " next" : "")
        guard !line.isEmpty, whole.count <= Self.longest, !Self.isMessage(line) else { return aside = "" }
        aside = whole
        let mine = asides
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            if mine == asides { aside = "" }
        }
    }
    /// The pill holds a few words, not a sentence. A long request says “Working”
    /// until the AI has a short name for it.
    static let longest = 34
    /// Something said to the person belongs in the box below, not in the pill.
    nonisolated static func isMessage(_ line: String) -> Bool {
        let first = line.lowercased().replacing("’", with: "'").prefix { !$0.isWhitespace }
        return ["i", "i'm", "i'll", "i've", "i'd", "you", "your", "you're", "it", "it's", "there", "there's", "sorry", "sure", "done", "okay", "ok", "yes", "no"].contains(String(first))
            || line.hasSuffix("?") || line.hasSuffix(".") || line.hasSuffix("!")
    }
    func name(_ text: String) {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let first = line.first else { return }
        guard line.count <= Self.longest, !Self.isMessage(line) else { return title = "" }
        title = first.uppercased() + line.dropFirst()
    }
}
