import Foundation

/// Whether the person has already said yes to a step. The AI quotes the words, and here
/// they are looked up in what the person really said. So nothing on a page can say yes
/// for them, and when in doubt they are asked.
enum Consent {
    /// Said about sending something, in the way one asks for it.
    private static let sends: Set<String> = [
        "send", "text", "email", "message", "reply", "respond", "answer", "post", "share", "tell", "forward", "invite", "dm", "tweet", "publish", "let", "write", "ask",
        "manda", "envía", "envia", "responde", "contesta", "dile", "publica", "comparte", "reenvía", "reenvia",
    ]
    private static let moves: Set<String> = ["move", "rename", "replace", "put", "drag", "sort", "organize", "mueve", "renombra", "pon"]
    /// These are also names for a thing: “read the email from Sam” asks for nothing to be sent.
    private static let things: Set<String> = ["text", "email", "message", "reply", "answer", "post", "share", "invite", "tweet", "dm"]
    private static let before: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "their", "our", "this", "that", "last", "latest", "first", "next", "new", "newest", "old", "any", "every", "each", "all", "no", "from", "of", "in", "open", "read", "find", "show", "check", "write", "draft", "one",
    ]
    private static let after: Set<String> = ["from", "of", "about", "in", "that", "and", "says", "thread", "app", "is", "was"]
    /// Alone these only start a sentence: “let Mom know”, but not “let me see”.
    private static let needsKnow: Set<String> = ["let", "ask", "tell", "write"]
    /// It could be meant for later, or for not at all.
    private static let doubts = #/\b(?:draft|if|unless|should i|maybe|later|tomorrow|tonight|until|schedule|let me (?:see|check|read|look|review)|show me (?:first|before)|ask me|(?:don't|dont|do not|not|never|without|before|no)\s+(?:\w+\s+){0,2}(?:send|sending|text|texting|email|emailing|post|posting|reply|replying|share|sharing|submit|submitting)|borrador|sin enviar|no (?:lo |la )?(?:mandes|envíes|envies))\b/#
    /// Too much hangs on these, so they always take the key.
    private static let weighty = #/\b(?:submit|submits|application|apply|enroll|register|sign|resign|transfer|contract|wire)\b/#

    static func covers(_ quote: String?, said: [String], effect: Step.Effect, target: String) -> Bool {
        guard let quote, effect == .send || effect == .move else { return false }
        let words = Session.bare(quote).split(separator: " ").map(String.init), verbs = effect == .send ? sends : moves
        guard words.count > 1, target.lowercased().firstMatch(of: weighty) == nil else { return false }
        return said.contains { line in
            let line = Session.bare(line), all = line.split(separator: " ").map(String.init)
            guard all.count >= words.count, line.firstMatch(of: doubts) == nil, line.firstMatch(of: weighty) == nil else { return false }
            return (0...(all.count - words.count)).contains { start in
                guard Array(all[start..<(start + words.count)]) == words else { return false }
                // The first word of the quote that asks for it.
                guard let i = (start..<(start + words.count)).first(where: { verbs.contains(all[$0]) }) else { return false }
                let verb = all[i], left = i > 0 ? all[i - 1] : "", right = i + 1 < all.count ? all[i + 1] : ""
                if right.isEmpty { return false }
                if things.contains(verb), before.contains(left) || left.hasSuffix("'s") || after.contains(right) { return false }
                if needsKnow.contains(verb) { return right != "me" && (verb == "tell" || verb == "ask" || verb == "let" && all[i...].contains("know") || verb == "write" && right == "to" && all[i...].contains("send")) }
                return true
            }
        }
    }
}
