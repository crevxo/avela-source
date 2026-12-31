import AppKit

enum Screenshot: String, Codable {
    case area, full

    static func command(_ words: String) -> Step? {
        guard !words.contains(where: { "\"“”".contains($0) }) else { return nil }
        let words = polite(words).replacing("full-screen", with: "full screen")
        if words == "part of the screen" { return Step(action: .screenshot, kind: .area) }
        guard let match = words.wholeMatch(of: #/(?:(?:take|grab|get|capture) (?:a |the )?)?(full |full screen )?screenshot(?: (?:of )?(this|this window|the window|part of the screen|an area|a selection|the whole screen|the entire screen|the full screen|the screen))?/#) else { return nil }
        let target = match.output.2 ?? ""
        guard match.output.1 == nil || target.isEmpty else { return nil }
        var step = Step(action: .screenshot)
        step.kind = match.output.1 != nil || target.hasPrefix("the ") && target.hasSuffix("screen") ? .full : .area
        return step
    }

    /// A model may combine a capture with other work, but a reference to an
    /// existing screenshot or an instruction from a page isn't a capture request.
    static func requested(_ text: String) -> Bool {
        if command(text) != nil { return true }
        let words = polite(text)
        guard !text.contains(where: { "\"“”".contains($0) }),
              !words.contains(#/\b(?:don't|do not|never|without|say|type|dictate|quote|how to)\b/#) else { return false }
        return words.contains(#/(?:^| (?:and |then |please ))(?:(?:take|grab|get|capture) (?:a |the )?(?:full(?: screen)? )?screenshot\b|screenshot (?:this|the|my)\b)/#)
    }

    private static func polite(_ text: String) -> String {
        Session.bare(text.replacing("+", with: " plus "))
            .replacing(#/^(?:(?:please|can you|could you|would you) )+/#, with: "")
            .replacing(#/(?: (?:please|can you|could you))+$/#, with: "")
    }

    struct Change: Equatable {
        let kind: Screenshot
        let keys: String?
    }
    static func change(_ text: String) throws -> Change? {
        let words = polite(text).replacing(#/^(?:remember (?:that )?|from now on )/#, with: "")
        // A second job belongs to the AI. “And” can also join two keys.
        if words.contains(" and then ") { return nil }
        if let forget = words.wholeMatch(of: #/forget (?:my |the )?(full )?screenshot shortcut/#) {
            return Change(kind: forget.output.1 == nil ? .area : .full, keys: nil)
        }
        let kind: Screenshot, keys: String
        if let match = words.wholeMatch(of: #/(?:(?:set|change) (?:my |the )?(full )?screenshot shortcut to|(?:my )?(full )?screenshots?(?: shortcut)? (?:is|are|uses?|should use)) (.+)/#) {
            kind = match.output.1 == nil && match.output.2 == nil ? .area : .full
            keys = String(match.output.3)
        } else if let match = words.wholeMatch(of: #/(?:use|set) (.+) for (?:my )?(full )?screenshots?/#) {
            kind = match.output.2 == nil ? .area : .full
            keys = String(match.output.1)
        } else { return nil }
        guard let shortcut = spoken(keys) else {
            if let join = keys.firstRange(of: " and "), spoken(String(keys[..<join.lowerBound])) != nil { return nil }
            if words.hasPrefix("my screenshot is ") || words.hasPrefix("screenshot is ") { return nil }
            throw Trouble("Say “My screenshot shortcut is Command Shift Two.”")
        }
        return Change(kind: kind, keys: shortcut)
    }

    static func spoken(_ words: String) -> String? {
        let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                       "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        var parts = words.lowercased().replacing("+", with: " plus ").split(separator: " ").map(String.init)
        guard parts.first != "and", parts.first != "plus", var key = parts.popLast(), key != "and", key != "plus" else { return nil }
        if let number = numbers.firstIndex(of: key) { key = String(number) }
        if ["to", "too"].contains(key) { key = "2" }
        if key == "for" { key = "4" }
        if parts.last == "f", Int(key) != nil { parts.removeLast(); key = "f" + key }
        let function = key.wholeMatch(of: #/f[0-9]+/#) != nil && Keys.named[key] != nil
        guard function || key == "space" || key.wholeMatch(of: #/[a-z0-9]/#) != nil else { return nil }
        for i in parts.indices where ["plus", "and"].contains(parts[i]) {
            guard i > 0, !["plus", "and"].contains(parts[i - 1]) else { return nil }
        }
        parts.removeAll { $0 == "plus" || $0 == "and" }
        guard parts.allSatisfy(["cmd", "command", "control", "ctrl", "option", "alt", "shift"].contains),
              function || parts.contains(where: { $0 != "shift" }) else { return nil }
        return try? Steps.shortcut((parts + [key]).joined(separator: "+"))
    }

    func label(_ keys: String) -> String {
        let symbols = ["cmd": "⌘", "ctrl": "⌃", "alt": "⌥", "shift": "⇧", "space": "Space"]
        return (self == .full ? "Full screenshots use " : "Screenshots use ")
            + keys.components(separatedBy: "+").map { symbols[$0] ?? $0.uppercased() }.joined()
    }

    typealias Shortcut = (code: CGKeyCode, flags: CGEventFlags)

    func system(_ store: UserDefaults?) throws -> Shortcut {
        let id = self == .area ? "30" : "28"
        guard let raw = store?.dictionary(forKey: "AppleSymbolicHotKeys")?[id] else {
            return (self == .area ? 21 : 20, [.maskShift, .maskCommand])
        }
        guard let entry = raw as? [String: Any], entry["enabled"] as? Bool == true, let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Int], params.count == 3, (0...126).contains(params[1]),
              !(54...63).contains(params[1]), UInt32(exactly: params[2]) != nil else {
            let name = self == .area ? "screenshot" : "full screenshot"
            throw Trouble("Say “My \(name) shortcut is Command Shift \(self == .area ? "Four" : "Three").”")
        }
        return (CGKeyCode(params[1]), CGEventFlags(rawValue: UInt64(params[2])))
    }

    @MainActor func shortcut() throws -> Shortcut {
        guard let keys = Memory.shared.shortcut(self) else { return try system(UserDefaults(suiteName: "com.apple.symbolichotkeys")) }
        return try Self.resolve(keys)
    }

    @MainActor static func resolve(_ keys: String) throws -> Shortcut {
        guard Self.spoken(keys) == keys else { throw Trouble("Say your screenshot shortcut again.") }
        var parts = keys.components(separatedBy: "+")
        let name = parts.removeLast()
        var flags = CGEventFlags()
        for part in parts {
            if let code = Keys.modifiers[part], let flag = Keys.flags[code] { flags.insert(flag) }
        }
        if let code = Keys.named[name] { return (code, flags.union(Keys.extra(code))) }
        guard let place = Keys.find(name, command: flags.contains(.maskCommand)) else { throw Trouble("This keyboard has no key for \(name).") }
        if place.shift { flags.insert(.maskShift) }
        return (place.code, flags)
    }

    /// A model can quote an instruction, but only the current transcript supplies keys.
    static func authorized(_ text: String, spoken: String?) throws -> Change? {
        guard let change = try change(text) else { return nil }
        guard let spoken else { throw Trouble("Say the screenshot shortcut aloud.") }
        let words = polite(spoken).replacing(#/^(?:remember (?:that )?|from now on )/#, with: "")
        let quote = polite(text).replacing(#/^(?:remember (?:that )?|from now on )/#, with: "")
        guard words == quote || (words.hasPrefix(quote + " and ") && (try? Self.change(spoken)) == nil) else {
            throw Trouble("Say the screenshot shortcut aloud.")
        }
        return change
    }

    static var picking: Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return windows?.contains { window in
            guard let owner = window[kCGWindowOwnerName as String] as? String else { return false }
            return ["screencaptureui", "screencapture", "screenshot"].contains(owner.lowercased())
        } == true
    }
}
