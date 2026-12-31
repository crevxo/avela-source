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
        (["page down"], "pagedown"),
        (["page up"], "pageup"),
        (["minimize", "minimize this", "minimize the window", "minimize this window"], "cmd+m"),
        (["hide this", "hide this app", "hide the app"], "cmd+h"),
        (["full screen", "go full screen", "exit full screen", "leave full screen"], "ctrl+cmd+f"),
        (["escape"], "esc"),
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
    private static let again: Set<String> = ["again", "do it again", "do that again", "once more", "one more time", "one more"]
    private static let more: Set<String> = ["more", "a little more", "a bit more", "little more", "keep going", "further", "a little further", "a bit further"]
    private static let back: Set<String> = ["too far", "back a bit", "back a little", "a little less", "not that far", "go back a bit"]
    private static let clicks: [String: Step.Action] = [
        "click": .click, "click here": .click, "click this": .click, "double click": .doubleClick,
        "double click here": .doubleClick, "double click this": .doubleClick, "right click": .rightClick, "right click here": .rightClick, "right click this": .rightClick,
    ]
    private static let places: [(Windows.Place, Set<String>)] = [
        (.left, ["left half", "left side", "snap left", "split left", "move left half", "put this on the left", "put it on the left", "move this to the left", "move it to the left", "window left", "on the left"]),
        (.right, ["right half", "right side", "snap right", "split right", "move right half", "put this on the right", "put it on the right", "move this to the right", "move it to the right", "window right", "on the right"]),
        (.top, ["top half", "snap top", "put this on top half", "upper half"]),
        (.bottom, ["bottom half", "snap bottom", "lower half"]),
        (.full, ["maximize", "maximize this", "maximize the window", "maximize this window", "fill the screen", "make it full size", "make this full size"]),
        (.middle, ["center this", "center it", "center the window", "center this window"]),
        (.split, ["split", "split screen", "split the screen", "split these", "split them", "split left and right", "split left to right", "side by side", "put them side by side", "put these side by side", "tile these", "tile them"]),
        (.next, ["other screen", "other display", "other monitor", "next screen", "next display", "move this to the other screen", "move it to the other screen", "move this to the other display",
                 "move it to the other display", "move this to the other monitor", "move it to the other monitor", "put this on the other screen", "put it on the other screen",
                 "move this window to the other screen", "move the window to the other screen", "send this to the other screen", "send it to the other screen"]),
        (.back, ["put it back", "put them back", "put the window back", "put the windows back", "unsplit"]),
    ]
    /// Words that tell what to write, instead of being it.
    private static let asks: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "their", "our", "this", "that", "it", "something", "anything", "what", "whatever", "in", "into", "to",
        "for", "about", "saying", "and", "then", "out", "up", "reply", "message", "email", "answer", "text", "name", "address", "password", "code",
        // How, where or how much.
        "faster", "slower", "quicker", "quickly", "slowly", "again", "twice", "times", "more", "less", "everything", "all", "here", "there", "these", "those",
        "them", "below", "above", "under", "over", "after", "before", "at", "on", "with", "without", "from", "by", "like", "line", "bold", "caps", "uppercase", "lowercase",
    ]
    /// “Type hello”: just those words, the way they were said. Anything that could
    /// be a job, such as “type a reply to Sam”, is one for the AI.
    private static func literal(_ request: String) -> String? {
        let parts = request.split(whereSeparator: \.isWhitespace)
        guard (2...4).contains(parts.count), parts[0].lowercased() == "type" else { return nil }
        var words = parts.dropFirst().map(String.init)
        if words.count > 1, Session.bare(words.last ?? "") == "please" { words.removeLast() }
        guard words.allSatisfy({ !asks.contains(Session.bare($0)) }) else { return nil }
        // Speech puts a period after everything.
        var text = words.joined(separator: " ")
        while let last = text.last, ".!?,".contains(last) { text.removeLast() }
        return text.isEmpty ? nil : text
    }
    /// “Press command shift T”, “hit enter”.
    private static func shortcut(_ words: String) -> String? {
        guard let start = ["press ", "hit ", "push "].first(where: words.hasPrefix) else { return nil }
        let names = ["command": "cmd", "control": "ctrl", "option": "alt", "shift": "shift", "cmd": "cmd", "ctrl": "ctrl", "alt": "alt"]
        var parts = words.dropFirst(start.count).split { $0 == " " || $0 == "+" }.map(String.init).filter { $0 != "and" }
        if parts.last == "key" { parts.removeLast() }
        if parts.first == "the" { parts.removeFirst() }
        let held = parts.prefix { names[$0] != nil }.compactMap { names[$0] }
        // “Page down” is one key.
        let key = parts.dropFirst(held.count).joined()
        guard !key.isEmpty else { return nil }
        return try? Steps.shortcut((held + [key]).joined(separator: "+"))
    }

    /// `last` is what ran just before without the AI. “Again” means that.
    static func step(_ request: String, after last: Step? = nil) -> Step? {
        var words = Session.bare(request)
        if words.contains("screenshot") || words.contains("part of the screen") { return Screenshot.command(request) }
        for extra in ["please ", "can you ", "could you ", "okay ", "ok "] where words.hasPrefix(extra) {
            words = String(words.dropFirst(extra.count))
        }
        if words.hasSuffix(" please") { words = String(words.dropLast(7)) }
        if let dy = scrolls[words] {
            var step = Step(action: .scroll)
            step.dy = dy
            return step
        }
        if let last {
            if again.contains(words) { return last }
            // More and less only mean something for how far.
            if last.action == .scroll, let dy = last.dy, dy != 0 {
                var step = last
                step.dy = (dy > 0 ? 1 : -1) * 260
                if more.contains(words) { return step }
                step.dy = -(step.dy ?? 0)
                if back.contains(words) { return step }
            }
        }
        if let action = clicks[words] { return Step(action: action) }
        if let place = places.first(where: { $0.1.contains(words) })?.0 {
            var step = Step(action: .window)
            step.text = place.rawValue
            return step
        }
        if let text = literal(request) {
            var step = Step(action: .type)
            step.text = text
            return step
        }
        if let key = keys.first(where: { $0.0.contains(words) })?.1 ?? shortcut(words) {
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
