import Foundation

/// Only the person's request or an answer to Avela can grant permission.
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

extension Consent {
    /// The setting is the intended result, even on the way there.
    struct Job: Hashable {
        let effect: Step.Effect
        let app, site, group, purpose, audience: String
        let count: Int

        init?(_ step: Step, effect: Step.Effect, app: String, host: String? = nil) {
            guard (1...50).contains(step.count), step.effect == effect, !app.isEmpty, !step.group.isEmpty, !step.item.isEmpty,
                  !step.site.isEmpty, !step.purpose.isEmpty, [.agree, .send, .delete, .move, .run].contains(effect) else { return nil }
            if let host, host != step.site.lowercased() { return nil }
            guard [step.group, step.item, step.site, step.purpose, step.audience].allSatisfy({ value in
                value == value.trimmingCharacters(in: .whitespacesAndNewlines)
                    && !value.unicodeScalars.contains { $0.properties.isBidiControl || CharacterSet.newlines.contains($0) }
            }) else { return nil }
            let sharing = effect == .agree && Self.roles.contains(step.purpose.lowercased())
            if sharing == step.audience.isEmpty { return nil }
            if effect == .delete && step.purpose != "delete" { return nil }
            if step.action == .type {
                guard [.send, .run].contains(effect), let text = step.text,
                      text == step.purpose || text == step.purpose + "\n",
                      !step.purpose.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
            }
            self.effect = effect
            self.app = app
            site = step.site.lowercased()
            group = step.group
            purpose = sharing ? step.purpose.lowercased() : step.purpose
            audience = step.audience.lowercased() == "anyone with the link" ? "anyone with the link" : step.audience
            count = step.count
        }

        private static let roles = ["viewer", "commenter", "editor"]
        var access: Bool { effect == .agree && Self.roles.contains(purpose) }

        private var verb: String { purpose == "commenter" ? "comment on" : purpose == "editor" ? "edit" : "view" }

        var question: String {
            let what = count > 1 && collection && number == nil ? "\(group) (\(count))" : group
            if access {
                return "Let \(audience) \(verb) \(what)?"
            }
            switch effect {
            case .send: return "Send “\(purpose)” to \(what)?"
            case .delete: return "Delete \(what)?"
            case .move: return "Move \(what) to \(purpose)?"
            case .run: return "Run \(purpose) in \(what)?"
            default: return "Allow \(purpose) for \(what)?"
            }
        }

        private var names: [String] {
            group.replacing(" and ", with: ",").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        private var collection: Bool {
            group.lowercased().wholeMatch(of: #/(?:(?:these|those|the|all|selected|both) )?(?:[0-9]+ |two |three |four |five |six |seven |eight |nine |ten )?(?:google )?(?:docs|documents|files|messages|links|entries|photos|folders|emails|items|tabs)/#) != nil
        }
        private var number: Int? {
            let numbers = ["both": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
            return group.lowercased().split(separator: " ").compactMap { Int($0) ?? numbers[String($0)] }.first
        }
        func includes(_ item: String) -> Bool {
            guard !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if collection, let number, number != count { return false }
            if !collection && Set(names.map { $0.lowercased() }).count != count { return false }
            if count > 1 && item == group { return false }
            if effect == .send {
                return names.contains(item) && names.count == count && !["it", "this", "that", "them", "everyone"].contains(item.lowercased())
            }
            if count == 1 { return group == item && names.count == 1 }
            return collection || (names.count == count && names.contains(item))
        }

        /// Screen labels can veto an approval, never supply one.
        func fits(_ target: String, item: String) -> Bool {
            let label = target.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let detected = Hands.effect(named: label)
            if detected != .none && detected != effect { return false }
            if Consent.isWeighty(label) { return false }
            if effect == .delete {
                if label.firstMatch(of: #/\b(?:all|everything|empty|permanently)\b/#) != nil { return false }
                return ["delete", "remove", "erase", "move to trash", "move to bin"].contains {
                    label == $0 || label == $0 + " " + item.lowercased()
                }
            }
            if effect == .send {
                return ["send", "send message", "send email", "send to " + item.lowercased()].contains(label)
            }
            guard effect == .agree else { return true }
            if access, label.firstMatch(of: #/\b(?:owner|manage|install|authorize|agree|everyone|publish)\b/#) != nil { return false }
            if label.contains("anyone") || label.contains("public") {
                guard access, audience == "anyone with the link", !label.contains("public") else { return false }
            }
            if access && purpose != "editor", label.firstMatch(of: #/\b(?:edit|write|modify)\b/#) != nil { return false }
            if access && purpose == "viewer", label.contains("comment") { return false }
            if let role = Self.roles.lastIndex(where: label.contains) {
                guard access, let approved = Self.roles.firstIndex(of: purpose) else { return false }
                return role <= approved
            }
            return !access || !label.hasPrefix("allow")
        }

        /// Nobody says it the same way twice. Who, the role, the kind of thing and how many have to be right.
        private func plainly(_ request: String) -> Bool {
            guard audience == "anyone with the link", collection || count == 1, group.lowercased().contains("doc"),
                  request.firstMatch(of: #/\b(?:anyone|anybody|everyone) (?:with|w|w/|who has|that has|having) ?(?:the |a )?link\b/#) != nil,
                  request.firstMatch(of: #/\b(?:docs?|documents?)\b/#) != nil,
                  request.firstMatch(of: #/^(?:give|let|make|set|share|allow|change|turn|add)\b/#) != nil else { return false }
            let comments = request.firstMatch(of: #/\bcomment(?:er|or|ers|ors|ing)?\b/#) != nil
            let edits = request.firstMatch(of: #/\bedit(?:or|er|ors|ers|ing)?\b/#) != nil
            let views = request.firstMatch(of: #/\b(?:view(?:er|ers|ing)?|read)\b/#) != nil
            guard (comments, edits, views) == (purpose == "commenter", purpose == "editor", purpose == "viewer") else { return false }
            let numbers = request.matches(of: #/\b[0-9]+\b/#).compactMap { Int($0.output) }
            if numbers.isEmpty { return count == 1 && request.firstMatch(of: #/\b(?:docs|documents|all|every|each|other|others|same|rest)\b/#) == nil }
            return numbers == [count] || (numbers == [count - 1] && request.contains("other"))
        }

        func requested(_ words: String) -> Bool {
            let line = words.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacing(#/(?i)^(?:please |can you |could you )/#, with: "")
            let lower = line.lowercased().replacing("’", with: "'"), what = group.lowercased().replacing("’", with: "'")
            guard !lower.contains(where: \.isNewline), lower.firstMatch(of: stops) == nil,
                  lower.firstMatch(of: #/\b(?:except|excluding|but|not|never|only|don't|dont|instead|without|unless|if)\b/#) == nil else { return false }
            if effect == .send {
                guard lower.firstMatch(of: doubts) == nil, Consent.covers(line, said: [line], effect: .send, target: "") else { return false }
                return ["text", "email", "message", "tell", "send"].contains { verb in
                    [" that ", " saying ", ": "].contains { gap in
                        line == "\(verb) \(group)\(gap)\(purpose)" || line == "\(verb.capitalized) \(group)\(gap)\(purpose)"
                    }
                }
            }
            let request = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".?!"))
            guard request.firstMatch(of: doubts) == nil else { return false }
            if collection, number != count { return false }
            if effect == .delete, number == nil,
               what.firstMatch(of: #/\b(?:all|everything|them|those|these|every)\b/#) != nil { return false }
            switch effect {
            case .delete: return purpose == "delete" && ["delete \(what)", "remove \(what)"].contains(request)
            case .move: return request == "move \(what) to \(purpose.lowercased())"
            case .agree where access && !audience.isEmpty:
                let who = audience.lowercased()
                if plainly(request) { return true }
                let commands = ["give \(who) \(purpose) access on", "give \(who) \(purpose) access to",
                                "give \(purpose) access to \(who) on", "make \(who) a \(purpose) on", "let \(who) \(verb)"]
                if commands.contains(where: { request == $0 + " " + what }) { return true }
                // One doc and the same change on the rest.
                guard count > 1, collection, what.hasSuffix("docs") else { return false }
                let rest = request.replacing(", and ", with: " and ").replacing("for about ", with: "for ")
                return commands.contains { command in
                    ["this doc", "this google doc", "a google doc"].contains { first in
                        return rest == "\(command) \(first) and do the same for \(count - 1) other docs"
                    }
                }
            case .run: return false
            default: return false
            }
        }
    }

    struct Approvals {
        private var grants: [Job: [String: String]] = [:]
        private var completed: [Job: Set<String>] = [:]
        private var confirmed: Set<Job> = []
        private var request = ""
        private(set) var declined = false
        var used: Int { grants.values.reduce(0) { $0 + $1.count } }
        var unfinished: Bool { grants.contains { $0.value.count < $0.key.count } }

        static func continues(_ words: String) -> Bool {
            ["keep going", "continue", "go on", "do the rest", "now the other ones", "finish the rest"].contains(Session.bare(words))
        }
        mutating func begin(_ words: String) {
            if Self.continues(words) {
                request = ""
                return
            }
            self = Approvals()
            request = words
        }
        mutating func refuse() {
            self = Approvals()
            declined = true
        }
        func confirmedByPerson(_ job: Job) -> Bool { confirmed.contains(job) }
        func available(_ job: Job, item: String, document: String?) -> Bool {
            guard job.includes(item) else { return false }
            let items = grants[job] ?? [:]
            if let old = items[item] {
                return job.access && old == (document ?? "") && completed[job]?.contains(item) != true
            }
            if items.keys.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) { return false }
            if job.access, let document, items.values.contains(document) { return false }
            return items.count < job.count && (grants.count < 50 || grants[job] != nil)
        }
        mutating func allow(_ job: Job, item: String, target: String, document: String? = nil, yes: Bool = false) -> Bool {
            guard !declined, available(job, item: item, document: document), job.fits(target, item: item),
                  yes || grants[job] != nil || (grants.isEmpty && job.requested(request)) else { return false }
            if yes { confirmed.insert(job) }
            grants[job, default: [:]][item] = document ?? ""
            if job.access && ["done", "save", "save changes"].contains(target.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) {
                completed[job, default: []].insert(item)
            }
            return true
        }
    }
}
