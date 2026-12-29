import Foundation

/// Requests that need no AI. They run the moment they are heard.
enum Quick {
    private static let keys: [(Set<String>, String)] = [
        (["new tab", "open a new tab", "open new tab"], "cmd+t"),
        (["close tab", "close this tab", "close the tab"], "cmd+w"),
        (["reopen tab", "reopen the tab", "reopen closed tab"], "shift+cmd+t"),
        (["next tab"], "ctrl+tab"),
        (["previous tab", "last tab"], "ctrl+shift+tab"),
        (["new window", "open a new window"], "cmd+n"),
        (["go back", "back"], "cmd+["),
        (["go forward", "forward"], "cmd+]"),
        (["refresh", "reload", "refresh the page", "reload the page"], "cmd+r"),
        (["zoom in"], "cmd+="),
        (["zoom out"], "cmd+-"),
        (["undo", "undo that"], "cmd+z"),
        (["redo", "redo that"], "shift+cmd+z"),
        (["copy", "copy that"], "cmd+c"),
        (["paste", "paste that", "paste it"], "cmd+v"),
        (["select all", "select everything"], "cmd+a"),
        (["save", "save it", "save this"], "cmd+s"),
        (["scroll to the top", "scroll to top", "go to the top"], "cmd+up"),
        (["scroll to the bottom", "scroll to bottom", "go to the bottom"], "cmd+down"),
    ]
    private static let scrolls: [String: Int] = [
        "scroll down": 520, "scroll up": -520, "scroll": 520,
        "scroll down more": 800, "scroll up more": -800, "keep scrolling": 520,
        "scroll down a bit": 220, "scroll up a bit": -220, "scroll down a little": 220, "scroll up a little": -220,
        "scroll down a lot": 1600, "scroll up a lot": -1600,
    ]

    /// Moves said one after the other: “left, down, left, up”. Nil if there is
    /// anything else in it.
    static func moves(_ request: String) -> [Step]? {
        let words = Session.bare(request).split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty, words.allSatisfy(["left", "right", "up", "down"].contains) else { return nil }
        return words.map {
            var step = Step(action: .press)
            step.text = $0
            return step
        }
    }
    static func step(_ request: String) -> Step? {
        var words = Session.bare(request)
        for extra in ["please ", "can you ", "could you ", "okay ", "ok "] where words.hasPrefix(extra) {
            words = String(words.dropFirst(extra.count))
        }
        if words.hasSuffix(" please") { words = String(words.dropLast(7)) }
        if let dy = scrolls[words] {
            var step = Step(action: .scroll)
            step.dy = dy
            return step
        }
        if let key = keys.first(where: { $0.0.contains(words) })?.1 {
            var step = Step(action: .press)
            step.text = key
            return step
        }
        // “Open Notes”, but not “open the email from Sam”.
        if let name = words.wholeMatch(of: #/(?:open|launch)(?: up)? ([a-z0-9 ]{2,24})/#)?.output.1 {
            let parts = name.split(separator: " ")
            // “Open Avela” may go on with “settings”.
            guard parts.count <= 3, !parts[0].hasPrefix("avela"), !["the", "my", "a", "an", "this", "that", "it"].contains(String(parts[0])) else { return nil }
            var step = Step(action: .open)
            step.text = String(name)
            return step
        }
        return nil
    }
}
