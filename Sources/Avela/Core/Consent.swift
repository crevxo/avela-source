import Foundation

/// Whether the person has already said yes to a step. The AI quotes the words, and here
/// they are looked up in what the person really said. So nothing on a page can say yes
/// for them, and when in doubt they are asked.
enum Consent {
    /// Said about sending something, in the way one asks for it.
    private static let sends: Set<String> = [
        "send", "text", "email", "message", "reply", "respond", "answer", "post", "share", "tell", "forward", "invite", "dm", "tweet", "publish", "let", "ask",
        "manda", "envía", "envia", "responde", "contesta", "dile", "publica", "comparte", "reenvía", "reenvia",
    ]
    private static let moves: Set<String> = ["move", "rename", "replace", "put", "drag", "sort", "organize", "mueve", "renombra", "pon"]
    /// These are also names for a thing: “read the email from Sam” asks for nothing to be sent.
    private static let things: Set<String> = ["text", "email", "message", "reply", "answer", "post", "share", "invite", "tweet", "dm"]
    private static let before: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "their", "our", "this", "that", "last", "latest", "first", "next", "new", "newest", "old", "any", "every", "each", "all", "no", "from", "of", "in", "open", "read", "find", "show", "check", "write", "draft", "one",
    ]
    private static let after: Set<String> = ["from", "of", "about", "in", "that", "and", "says", "thread", "app", "is", "was"]
    /// Here the message itself begins: “text Mom that I’ll be home later”.
    private static let talks: Set<String> = ["text", "email", "message", "tell", "dm", "reply", "respond", "answer", "ask", "let", "dile", "responde", "contesta"]
    private static let opens: Set<String> = ["that", "saying", "say", "i", "i'm", "im", "i'll", "i've", "i'd", "we", "we're", "we'll", "it's", "to", "how", "what", "when", "where", "whether", "asking", "know", "see", "que"]

    /// The sending itself is off, or not yet. That counts wherever it is said.
    private static let stops = #/\b(?:draft|should i|schedule|let me (?:see|check|read|look|review)|show me (?:first|before)|ask me|hold on|but (?:only|wait|first|not|hold)|(?:don't|dont|do not|not|never|without|before|no)\s+(?:\w+\s+){0,2}(?:send|sending|text|texting|email|emailing|post|posting|reply|replying|share|sharing|submit|submitting)|borrador|sin enviar|no (?:lo |la )?(?:mandes|envíes|envies))\b/#
    /// These say when or whether, but only outside of the message.
    private static let doubts = #/\b(?:if|unless|maybe|later|tomorrow|tonight|until|once|after|when|si|mañana|cuando)\b/#
    /// Too much hangs on these, so they always take the key.
    private static let weighty = #/\b(?:submit|submits|application|apply|enroll|register|sign|resign|transfer|contract|wire)\b/#

    static func isWeighty(_ target: String) -> Bool { target.lowercased().firstMatch(of: weighty) != nil }

    static func covers(_ quote: String?, said: [String], effect: Step.Effect, target: String) -> Bool {
        guard let quote, effect == .send || effect == .move else { return false }
        let words = Session.bare(quote).split(separator: " ").map(String.init), verbs = effect == .send ? sends : moves, lines = said.map { Session.bare($0) }
        guard words.count > 1, !isWeighty(target) else { return false }
        return lines.indices.contains { n in
            let line = lines[n], all = line.split(separator: " ").map(String.init)
            guard all.count >= words.count, line.firstMatch(of: stops) == nil, line.firstMatch(of: weighty) == nil,
                  // What was said after that can take it back.
                  !lines[(n + 1)...].contains(where: { $0.firstMatch(of: stops) != nil || $0.firstMatch(of: doubts) != nil }) else { return false }
            return (0...(all.count - words.count)).contains { start in
                Array(all[start..<(start + words.count)]) == words && (start..<(start + words.count)).contains { asks(all, $0, verbs) }
            }
        }
    }
    /// Whether the word there asks for it to be done, to somebody else, and now.
    private static func asks(_ all: [String], _ i: Int, _ verbs: Set<String>) -> Bool {
        let verb = all[i], left = i > 0 ? all[i - 1] : "", right = i + 1 < all.count ? all[i + 1] : ""
        guard verbs.contains(verb), !right.isEmpty, !["me", "us"].contains(right) else { return false }
        if things.contains(verb), before.contains(left) || left.hasSuffix("'s") || after.contains(right) { return false }
        if verb == "let", !all[i...].contains("know") { return false }
        // “Ask Sam if he is free”: there the message begins with it.
        let body = talks.contains(verb) ? all.indices.dropFirst(i + 2).first { opens.contains(all[$0]) || verb == "ask" && all[$0] == "if" } : nil
        return all[..<(body ?? all.count)].joined(separator: " ").firstMatch(of: doubts) == nil
    }
}
