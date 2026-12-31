import Foundation

/// Lives only for the current task and anything already waiting behind it.
struct AfterTask {
    private(set) var requested = false
    private var cancelled = false

    mutating func request() { requested = true; cancelled = false }
    mutating func stay() { requested = false; cancelled = true }

    mutating func modelRequest() { if !cancelled { requested = true } }

    mutating func work(_ steps: [Step], authorized: Bool = true) -> [Step] {
        if authorized, steps.contains(where: Steps.turnsOff) { modelRequest() }
        return steps.filter { !Steps.turnsOff($0) }
    }

    enum Outcome: Equatable { case stay, wait, failed, stop }
    mutating func finish(_ reply: String, acted: Bool, failed: Bool, pending: Bool, queued: Bool) -> Outcome {
        guard requested else {
            if !pending && !queued { cancelled = false }
            return .stay
        }
        let reply = Session.plain(reply)
        let words = Session.bare(reply)
        if !failed, pending || reply.hasSuffix("?") { return .wait }
        if failed || words.contains(#/\b(?:failed|didn't go through|did not (?:finish|complete|work)|not (?:sent|saved|submitted|completed|yet)|still need(?:s)? (?:you|to|approval)|waiting for (?:you|approval|sign-in)|(?:please |you need to )?(?:sign in to continue|press tab to)|please sign in|couldn't|could not|can't|cannot|unable to|didn't work|not done|stuck|wasn't able|wasn't completed|didn't finish|not finished|didn't complete|not able to|unsuccessful)\b/#) {
            self = AfterTask()
            return .failed
        }
        if queued { return .wait }
        self = AfterTask()
        return Session.isOver(reply, acted: acted) ? .stop : .failed
    }

    static func stayOn(_ words: String) -> Bool {
        Session.bare(words).wholeMatch(of: #/(?:(?:never mind|nevermind|actually|please) )?(?:stay on|keep listening|(?:don't|dont|do not) (?:turn|shut|switch) (?:yourself |avela )?off)(?: please)?/#) != nil
    }

    /// Keep the original spelling and punctuation in the part sent to the AI.
    /// An empty request means “after this” said while work is underway.
    static func split(_ words: String) -> String? {
        guard !words.contains(where: { "\"“”".contains($0) }) else { return nil }
        let link = #/(?i)(?:^|[ ,]+)(?:(?:and +)?then[, ]+|(?:and +)?(?:when you(?:['’]re| are|re) done|after (?:that|this)|once you(?:['’]re| are|re) done)[, ]+|and +)/#
        for match in words.matches(of: link) {
            let rest = String(words[match.range.upperBound...])
            if ["off", "quit", "bye", "goodbye", "that's all", "that is all", "you're done"].contains(Session.bare(rest)) { continue }
            if Session.isOff(rest, fallback: true) || later(rest) {
                let job = String(words[..<match.range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let prefix = Session.bare(job)
                if prefix.contains(#/\b(?:type|say|write down|dictate|saying|called|named|quote|translate|remind me|search for|look up|how to|don't|do not|never)\b/#)
                    || prefix.hasSuffix(" on") && Session.bare(rest) == "turn off"
                    || prefix.hasPrefix("write ") && !prefix.contains(" a ") && !prefix.contains(" an ") && !Session.bare(rest).contains("yourself") { return nil }
                return job
            }
        }
        if later(words) { return "" }
        return nil
    }

    private static func later(_ words: String) -> Bool {
        let words = Session.bare(words)
        guard let suffix = words.firstMatch(of: #/ (?:after that|after this|when you(?:'re| are|re) done)(?: please)?$/#) else { return false }
        return Session.isOff(String(words[..<suffix.range.lowerBound]))
    }
}
