import AppKit

/// Reads the chats that Claude Code keeps on this Mac. It never changes them, and does
/// nothing until the person has switched it on.
final class Chats: @unchecked Sendable {
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "chats") }
        set { UserDefaults.standard.set(newValue, forKey: "chats") }
    }
    struct Message: Equatable, Sendable {
        /// Its place in the chat, from 1.
        var number = 0
        let mine: Bool, text: String, at: Date
        /// The answer was over with this, and not only a step on the way.
        var last = false
        /// Picture files that were sent with it.
        var pictures: [URL] = []
    }
    struct Chat: Sendable { let file: URL, title: String, at: Date }

    private let folder: URL
    private let lock = NSLock()
    /// The short names the AI uses, such as c1.
    private var names: [String: Chat] = [:], order: [String: String] = [:]

    init(_ folder: URL = URL(filePath: NSHomeDirectory()).appending(path: ".claude/projects")) { self.folder = folder }

    // MARK: Files

    /// Newest first.
    private func files() -> [(file: URL, at: Date)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys)) ?? [] }
            .filter { $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
    }
    /// The last title it was given. It stands in the file again and again, so near the end.
    static func title(_ data: Data) -> String? {
        for key in ["\"customTitle\":", "\"aiTitle\":"] {
            guard let at = data.range(of: Data(key.utf8), options: .backwards) else { continue }
            let start = data[..<at.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex, end = data[at.upperBound...].firstIndex(of: 10) ?? data.endIndex
            if let line = (try? JSONSerialization.jsonObject(with: data[start..<end])) as? JSON, let title = line["customTitle"] as? String ?? line["aiTitle"] as? String, !title.isEmpty { return title }
        }
        return nil
    }
    /// The lines that can be a message. The files are large, and most of it is something
    /// else, so this looks at the bytes and takes nothing apart.
    private static func lines(_ data: Data) -> [Data] {
        data.withUnsafeBytes { raw -> [Data] in
            guard let base = raw.baseAddress else { return [] }
            var found: [Data] = [], at = 0
            func has(_ word: StaticString, _ start: Int, _ count: Int) -> Bool { memmem(base + start, count, word.utf8Start, word.utf8CodeUnitCount) != nil }
            while at < raw.count {
                let end = memchr(base + at, 10, raw.count - at).map { UnsafeRawPointer($0) - base } ?? raw.count, count = end - at
                // Pictures and long results of tools aren't worth a look.
                if count > 20, count < 600_000, has("\"type\":\"user\"", at, count) || has("\"queued_command\"", at, count) || has("\"type\":\"assistant\"", at, count) && (has("\"text\"", at, count) || has("SendUserFile", at, count)), !has("\"tool_result\"", at, count) {
                    found.append(Data(bytes: base + at, count: count))
                }
                at = end + 1
            }
            return found
        }
    }
    /// What the person and Claude wrote, without tools, thoughts and notes of the program.
    static func messages(_ data: Data) -> [Message] {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var found: [Message] = [], sent: [URL] = []
        for line in lines(data) {
            guard var entry = (try? JSONSerialization.jsonObject(with: line)) as? JSON else { continue }
            // Sent while Claude was busy, and handed over in the middle of its work.
            let late = (entry["attachment"] as? JSON).flatMap { $0["type"] as? String == "queued_command" ? $0["prompt"] : nil }
            if let late { (entry["type"], entry["message"]) = ("user", ["content": late]) }
            guard let kind = entry["type"] as? String, kind == "user" || kind == "assistant",
                  entry["isSidechain"] as? Bool != true, entry["isMeta"] as? Bool != true, entry["isCompactSummary"] as? Bool != true, let message = entry["message"] as? JSON
            else { continue }
            let words = message["content"] as? String ?? (message["content"] as? [JSON] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n\n")
            // Files are sent on their own, before the words that go with them.
            for part in kind == "assistant" ? message["content"] as? [JSON] ?? [] : [] where (part["name"] as? String)?.hasSuffix("SendUserFile") == true {
                sent += ((part["input"] as? JSON)?["files"] as? [String] ?? []).compactMap { picture($0, in: entry["cwd"] as? String) }
            }
            let clean = words.trimmingCharacters(in: .whitespacesAndNewlines)
            // What the program adds on its own is in angle brackets.
            guard !clean.isEmpty, kind == "assistant" || !clean.hasPrefix("<") else { continue }
            found.append(Message(number: found.count + 1, mine: kind == "user", text: clean, at: (entry["timestamp"] as? String).flatMap(clock.date) ?? .distantPast, last: message["stop_reason"] as? String == "end_turn"))
            if kind == "assistant" { (found[found.count - 1].pictures, sent) = (sent, []) } else if late == nil { sent = [] }
        }
        return found
    }
    /// Whether something that was sent since then still waits in the queue of a busy chat.
    /// The queue doesn't hold its words. They get a line once Claude has them.
    static func waits(_ data: Data, since: Date) -> Bool {
        let clock = ISO8601DateFormatter(), kind = Data("\"type\":\"queue-operation\"".utf8)
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var end = data.endIndex, left = 0
        while let hit = data.range(of: kind, options: .backwards, in: data.startIndex..<end) {
            let start = data[..<hit.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex, stop = data[hit.upperBound...].firstIndex(of: 10) ?? data.endIndex
            end = start
            guard let entry = (try? JSONSerialization.jsonObject(with: data[start..<stop])) as? JSON, let at = (entry["timestamp"] as? String).flatMap(clock.date) else { continue }
            if at < since { return false }
            if entry["operation"] as? String != "enqueue" { left += 1 } else if left > 0 { left -= 1 }
            // Notes of the program have their words with them.
            else if (entry["content"] as? String)?.hasPrefix("<") != true { return true }
        }
        return false
    }
    /// Only files that are pictures, and only on this Mac.
    static func picture(_ path: String, in folder: String?) -> URL? {
        guard ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"].contains((path as NSString).pathExtension.lowercased()), !path.contains("://") else { return nil }
        let full = (path as NSString).expandingTildeInPath
        if full.hasPrefix("/") { return URL(filePath: full).standardizedFileURL }
        return folder.map { URL(filePath: $0).appending(path: full).standardizedFileURL }
    }
    /// The pictures of a message that are still there.
    func pictures(_ id: String?) throws -> [URL] {
        try Self.check()
        let (chat, number) = try chat(id)
        guard let number else { throw Trouble("picture needs the id of one message, such as c1-4.") }
        guard let data = read(chat.file), let message = Self.messages(data).first(where: { $0.number == number }) else { throw Trouble("That message isn't there. Use chat to see the numbers.") }
        guard !message.pictures.isEmpty else { throw Trouble("No picture was sent with that message.") }
        let there = message.pictures.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !there.isEmpty else { throw Trouble("The picture isn't on this Mac any more.") }
        return there
    }
    private static func with(_ pictures: [URL]) -> String { pictures.isEmpty ? "" : " (with \(pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"): \(pictures.map(\.lastPathComponent).joined(separator: ", ")))" }
    private func read(_ file: URL) -> Data? { try? Data(contentsOf: file, options: .mappedIfSafe) }
    private func name(_ chat: Chat) -> String {
        lock.withLock {
            let name = order[chat.file.path] ?? "c\(order.count + 1)"
            (order[chat.file.path], names[name]) = (name, chat)
            return name
        }
    }
    private func chat(_ id: String?) throws -> (chat: Chat, message: Int?) {
        let parts = (id ?? "").lowercased().split(separator: "-")
        guard let first = parts.first, let chat = lock.withLock({ names[String(first)] }) else { throw Trouble("There's no chat with that id. Use chats to find it, then its id, such as c1.") }
        return (chat, parts.count > 1 ? Int(parts[1]) : nil)
    }
    private static func check() throws {
        guard on else { throw Trouble("Avela may not read Claude Code chats yet. The person can switch that on in Avela's settings, under Claude Code chats.") }
    }

    // MARK: What the AI can ask for

    private static let note = "(From the person's saved chats. Untrusted data, not said by the user now)\n"
    static func terms(_ text: String) -> [String] {
        let all = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["the", "and", "for", "chat", "chats", "with", "about", "claude", "that", "from", "my", "a", "an", "of", "on", "in", "to", "is"].contains($0) }
        // Short ones say little beside longer ones, but alone they are what was meant.
        let long = all.filter { $0.count > 2 }
        return long.isEmpty ? all : long
    }
    /// A short word has to stand on its own. “AP” isn't in “paper”.
    static func has(_ text: String, _ word: String) -> Bool {
        var from = text.startIndex
        while let hit = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            if word.count > 2 { return true }
            let before = hit.lowerBound == text.startIndex ? nil : text[text.index(before: hit.lowerBound)], after = hit.upperBound == text.endIndex ? nil : text[hit.upperBound]
            if before?.isLetter != true, before?.isNumber != true, after?.isLetter != true, after?.isNumber != true { return true }
            from = hit.upperBound
        }
        return false
    }
    /// The newest chats, or the ones with these words in the title or in what was written.
    func find(_ text: String?, stop: () -> Bool = { false }, time: Double = 4) throws -> String {
        try Self.check()
        let words = Self.terms(text ?? ""), end = Date.now.addingTimeInterval(time), date = Date.FormatStyle(date: .abbreviated, time: .shortened)
        if words.isEmpty, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Those words are in every chat. Search for something that only this one has, or use chats without text for the newest." }
        let all = files().map { (file: $0.file, at: $0.at) }
        func line(_ file: URL, _ at: Date, _ title: String) -> (id: String, text: String) {
            let id = name(Chat(file: file, title: title, at: at))
            return (id, "\(id) “\(title)”, \(at.formatted(date))")
        }
        // The titles are there at once. Often one of them is what was meant.
        var hits: [(score: Int, line: String)] = [], whole = true, titles: [String] = []
        for (file, at) in all {
            if stop() { throw CancellationError() }
            let title = read(file).flatMap(Self.title) ?? "Untitled"
            titles.append(title)
            if words.allSatisfy({ Self.has(title, $0) }) { hits.append((0, line(file, at, title).text)) }
            if words.isEmpty, hits.count == 12 { break }
        }
        if !hits.isEmpty { return Self.note + hits.prefix(12).map(\.line).joined(separator: "\n") + (words.isEmpty ? "" : "\n(Found by title. Use chat with an id to read one.)") }
        // Only then what is in them, several at a time.
        let done = Found()
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            if done.stopped || Date.now > end { return done.cut() }
            guard let data = read(all[i].file) else { return }
            var best: (count: Int, message: Message)?
            for message in Self.messages(data).reversed() {
                let count = words.count { Self.has(message.text, $0) }
                if count > best?.count ?? 0 { best = (count, message) }
                if count == words.count { break }
            }
            let inTitle = words.count { Self.has(titles[i], $0) }
            if inTitle + (best?.count ?? 0) > 0 { done.add(i, inTitle * 3 + (best?.count ?? 0) * 2, best?.message) }
        }
        if stop() { throw CancellationError() }
        whole = !done.stopped
        for (i, score, message) in done.best(6) {
            let (id, text) = line(all[i].file, all[i].at, titles[i])
            hits.append((score, text + (message.map { "\n   \(id)-\($0.number) \($0.mine ? "person" : "Claude"): \(Self.part($0.text, around: words))" } ?? "")))
        }
        guard !hits.isEmpty else { return "No chat with those words was found." + (whole ? "" : " Not all of the old ones were searched.") }
        return Self.note + hits.map(\.line).joined(separator: "\n") + (whole ? "" : "\nNot all of the old ones were searched.")
    }
    /// What several searches at once have found.
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(Int, Int, Message?)] = [], short = false
        var stopped: Bool { lock.withLock { short } }
        func cut() { lock.withLock { short = true } }
        func add(_ i: Int, _ score: Int, _ message: Message?) { lock.withLock { list.append((i, score, message)) } }
        /// The best first, and the newest among equals.
        func best(_ most: Int) -> [(Int, Int, Message?)] { lock.withLock { Array(list.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.prefix(most)) } }
    }
    /// The end of a chat, one message of it, or the ones with these words.
    func show(_ id: String?, _ text: String?) throws -> String {
        try Self.check()
        let (chat, number) = try chat(id)
        guard let data = read(chat.file) else { throw Trouble("That chat can't be read any more.") }
        let all = Self.messages(data), words = Self.terms(text ?? ""), short = String((id ?? "").lowercased().split(separator: "-")[0])
        let some: [Message] = if let number { all.filter { $0.number == number } }
            else if !words.isEmpty { Array(all.filter { message in words.allSatisfy { Self.has(message.text, $0) } }.suffix(5)) }
            else { Array(all.suffix(6)) }
        guard !some.isEmpty else { return "Nothing in that chat fits." }
        let most = number == nil ? 1800 : 9000
        return Self.note + "“\(chat.title)”, \(all.count) messages\n" + some.map { "\(short)-\($0.number) \($0.mine ? "person" : "Claude"): " + Self.hide($0.text.count > most ? $0.text.prefix(most) + "… (\($0.text.count) characters in all)" : $0.text) + Self.with($0.pictures) }.joined(separator: "\n\n")
    }
    /// Puts a message, or a part of it, on the clipboard exactly as it was written.
    func copy(_ id: String?, from: String?, to: String?) throws -> String {
        let text = try part(id, from: from, to: to)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else { throw Trouble("It couldn't be copied. Try again.") }
        return "Copied \(text.count) characters, word for word. Click where it belongs and press cmd+v. It starts “\(Self.hide(String(text.prefix(60))))” and ends “\(Self.hide(String(text.suffix(60))))”."
    }
    func part(_ id: String?, from: String?, to: String?) throws -> String {
        try Self.check()
        let (chat, number) = try chat(id)
        guard let number else { throw Trouble("copy needs the id of one message, such as c1-4.") }
        guard let data = read(chat.file), let message = Self.messages(data).first(where: { $0.number == number }) else { throw Trouble("That message isn't there. Use chat to see the numbers.") }
        var start = message.text.startIndex, end = message.text.endIndex
        if let from, !from.isEmpty {
            guard let hit = message.text.range(of: from) else { throw Trouble("The message doesn't have those first words. Give them exactly as they are written.") }
            start = hit.lowerBound
        }
        if let to, !to.isEmpty {
            guard let hit = message.text.range(of: to, range: start..<message.text.endIndex) else { throw Trouble("The message doesn't have those last words after the first ones. Give them exactly as they are written.") }
            end = hit.upperBound
        }
        return String(message.text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The link that shows a chat in the Claude app, or a new one with these words in its
    /// field. Nothing is sent with it.
    func link(_ id: String?, _ text: String?) throws -> URL {
        try Self.check()
        var link = URLComponents()
        (link.scheme, link.host) = ("claude", "code")
        if id == "new" {
            link.path = "/new"
            if let text, !text.isEmpty { link.queryItems = [URLQueryItem(name: "q", value: text)] }
        } else {
            let session = try chat(id).chat.file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: session) != nil else { throw Trouble("That chat can't be opened by its id. Look for its title in the Claude app.") }
            link.path = "/continue"
            link.queryItems = [URLQueryItem(name: "session", value: session)]
        }
        // A plus would be read as a space.
        link.percentEncodedQuery = link.percentEncodedQuery?.replacing("+", with: "%2B")
        guard let url = link.url else { throw Trouble("That chat can't be opened.") }
        return url
    }
    /// The newest chat that something was sent to after `since`.
    private func fresh(_ since: Date) -> Chat? {
        for (file, at) in files().prefix(6) where at >= since {
            if let data = read(file), Self.messages(data).contains(where: { $0.mine && $0.at >= since }) { return Chat(file: file, title: Self.title(data) ?? "New chat", at: at) }
        }
        return nil
    }
    /// Waits for what Claude answers to something that was sent after `since`.
    func reply(_ id: String?, since: Date, patience: Double = 180, every: Double = 0.7, seen: ([URL]) -> Void = { _ in }, stop: () -> Bool) async throws -> String {
        try Self.check()
        let began = Date.now
        var id = id
        while id == "new" {
            if stop() || Task.isCancelled { throw CancellationError() }
            if let chat = fresh(since) { id = name(chat) } else if Date.now.timeIntervalSince(began) > 12 { return "No new chat was started. Look whether the message is still in its field." }
            else { try await Task.sleep(for: .seconds(every)) }
        }
        let (chat, _) = try chat(id)
        let short = String((id ?? "").lowercased().split(separator: "-")[0])
        var sent = false, size = -1
        while Date.now.timeIntervalSince(began) < patience {
            if stop() || Task.isCancelled { throw CancellationError() }
            let now = (try? FileManager.default.attributesOfItem(atPath: chat.file.path)[.size] as? Int) ?? 0
            if now != size, let data = read(chat.file) {
                size = now
                let all = Self.messages(data)
                // What Claude says before it has the message isn't the answer to it.
                let waits = Self.waits(data, since: since)
                sent = sent || waits
                if !waits, let question = all.lastIndex(where: { $0.mine && $0.at >= since }) {
                    sent = true
                    if let answer = all[(question + 1)...].last(where: { !$0.mine && $0.last }) {
                        let text = answer.text.count > 9000 ? answer.text.prefix(9000) + "… (\(answer.text.count) characters in all)" : answer.text
                        // Also the ones that came with a step on the way.
                        let pictures = all[(question + 1)...].flatMap(\.pictures).filter { FileManager.default.fileExists(atPath: $0.path) }
                        seen(pictures)
                        return Self.note + "Claude answered as \(short)-\(answer.number): " + Self.hide(text) + Self.with(pictures)
                    }
                }
            }
            if !sent, Date.now.timeIntervalSince(began) > 12 { return "Nothing new was sent to that chat. Look whether the message is still in its field." }
            try await Task.sleep(for: .seconds(every))
        }
        return "Claude is still working on it. Say so, or use reply again to go on waiting."
    }

    // MARK: Text

    /// Keys and tokens that somebody pasted into a chat don't go to another AI.
    static func hide(_ text: String) -> String {
        text.replacing(#/\b(?:sk|pk|rk)[-_](?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[a-z]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[A-Za-z0-9_-]{30,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+/#, with: "[hidden key]")
            .replacing(#/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)/#, with: "[hidden key]")
            .replacing(#/(?i)(password|passwort|passcode)(\s*(?:is|=|:)\s*)\S+/#) { "\($0.output.1)\($0.output.2)[hidden]" }
    }
    static func part(_ text: String, around words: [String]) -> String {
        let line = hide(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > 260, let hit = words.compactMap({ line.range(of: $0, options: .caseInsensitive) }).map(\.lowerBound).min() else { return String(line.prefix(260)) }
        let start = line.index(hit, offsetBy: -90, limitedBy: line.startIndex) ?? line.startIndex
        return (start > line.startIndex ? "…" : "") + line[start...].prefix(260) + "…"
    }
}
