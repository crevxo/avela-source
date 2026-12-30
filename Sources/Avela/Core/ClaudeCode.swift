import Foundation

/// Claude Code as the AI. It runs as it is, with the person's own sign-in, and with
/// none of its tools, so that only Avela acts.
@MainActor
final class ClaudeCode: Thinker {
    let models: [(id: String, name: String)] = [
        ("claude-sonnet-5-6", "Sonnet 5.6"), ("claude-haiku-5-5", "Haiku 5.5"), ("claude-opus-5-6", "Opus 5.6"),
    ]
    var model: String? { didSet { if model != oldValue { hangUp() } } }
    var fast = false
    var fallbackEnabled = false {
        didSet { if !fallbackEnabled { resetFallback() } }
    }
    var makeBackup: () -> any Thinker = { Session.thinker(.chatGPT) }
    private var backup: (any Thinker)?
    var now: () -> Date = { Date() }
    private var retryAt: Date?
    private var reportedReset: Date?
    private var defaults: UserDefaults?
    static let fallbackModelKey = "claudeFallbackChatGPTModel"
    private var backupChoice: String?
    private static let retryKey = "claudeFallbackRetryAt"
    /// Tells the person that ChatGPT answers now. Once each time.
    static var switched: () -> Void = {}
    private var told = false
    /// ChatGPT answers until then.
    static var backupUntil: Date? {
        guard let end = UserDefaults.standard.object(forKey: retryKey) as? Date, end > .now else { return nil }
        return end
    }
    /// The one that is in use, which has to let go of an old account.
    private static weak var inUse: ClaudeCode?

    func restoreFallback(from store: UserDefaults) {
        defaults = store
        Self.inUse = self
        fallbackEnabled = store.bool(forKey: "claudeToChatGPT")
        if fallbackEnabled { retryAt = store.object(forKey: Self.retryKey) as? Date }
    }
    private func resetFallback() {
        backup?.close()
        backup = nil
        retryAt = nil
        told = false
        defaults?.removeObject(forKey: Self.retryKey)
    }
    @MainActor private final class Attempt {
        var acted = false
        func mark() { acted = true }
    }
    nonisolated static let usageLimit = Trouble("You’ve reached your Claude usage limit. Try again later.")
    /// The person decides whether it may begin before they have finished.
    var charges: Bool { !Self.startsEarly }
    static var startsEarly: Bool {
        get { UserDefaults.standard.object(forKey: "startsEarly") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "startsEarly") }
    }

    private let instructions: String
    private let makeWire: (_ model: String, _ instructions: String) throws -> Wire
    private var wire: Wire?
    private var closed = false
    private var life = 0, asked = 0, pictures = 0
    private var last: (asked: String, answered: String)?
    /// The answer that is being waited for. Only one at a time.
    private var waiting: CheckedContinuation<String, Error>?
    /// Counts requests and messages, so that an old one can't touch a newer one.
    private var request = 0, message = 0
    /// An answer was cut off, and the end of it hasn't come yet.
    private var ending = false
    private var limitRejected = false
    /// The one before was cut off, which the next one should know.
    private var cut = false
    private var said: (String) -> Void = { _ in }
    private var part = "", heard = ContinuousClock.now
    private static let patience = Duration.seconds(90)

    init(instructions: String, tool: JSON, model: String?, wire: ((String, String) throws -> Wire)? = nil) {
        let schema = (try? JSONSerialization.data(withJSONObject: tool, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        self.instructions = instructions + """


            There is no function to call here. To act, answer with one JSON object and nothing around it, such as \
            {"steps":[{"action":"press","text":"cmd+t"}]}. It is carried out, and you get the result with a new picture. \
            It has to fit this schema:
            \(schema)

            Every other answer is the end, and is shown to the person as it is. For an empty message, answer with only a hyphen.
            """
        let known = models.map(\.id)
        self.model = model.flatMap { known.contains($0) ? $0 : nil } ?? Maker.claudeCode.recommended
        makeWire = wire ?? { model, instructions in
            guard let program = Self.find() else { throw Trouble("Claude Code isn’t on this Mac. Install it, then try again.") }
            return CodexProcess(program: program, arguments: Self.arguments(model, instructions))
        }
    }

    // MARK: The program

    nonisolated static func arguments(_ model: String, _ instructions: String) -> [String] {
        [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
            "--model", model, "--effort", "low", "--system-prompt", instructions,
            // No tools, servers, skills or settings of the person's own.
            "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--disable-slash-commands", "--no-chrome",
            "--permission-prompts", "none", "--no-session-persistence",
        ]
    }
    /// On its own, or the one that comes with the Claude app.
    nonisolated static func find(home: String = NSHomeDirectory()) -> String? {
        let files = FileManager.default
        if let own = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].map({ $0 + "/claude" }).first(where: files.isExecutableFile(atPath:)) { return own }
        let folder = home + "/Library/Application Support/Claude/claude-code"
        let versions = (try? files.contentsOfDirectory(atPath: folder))?.sorted { $0.compare($1, options: .numeric) == .orderedDescending } ?? []
        for version in versions {
            for build in (try? files.contentsOfDirectory(atPath: folder + "/" + version)) ?? [] {
                let program = "\(folder)/\(version)/\(build)/claude.app/Contents/MacOS/claude"
                if files.isExecutableFile(atPath: program) { return program }
            }
        }
        return nil
    }
    /// Runs one of its commands and gives what it prints.
    nonisolated static func run(_ arguments: [String], requireSuccess: Bool = false) async throws -> String {
        guard let program = find() else { throw Trouble("Claude Code isn’t on this Mac. Install it, then try again.") }
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.environment = CodexProcess.environment()
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        (process.standardOutput, process.standardError, process.standardInput) = (output, FileHandle.nullDevice, FileHandle.nullDevice)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            if Task.isCancelled { process.terminate() }
            let data = await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
            try Task.checkCancellation()
            if requireSuccess {
                await Task.detached { process.waitUntilExit() }.value
                try Task.checkCancellation()
                guard process.terminationStatus == 0 else { throw Trouble("Claude sign-in didn’t finish. Try again or use the Terminal command.") }
            }
            return String(decoding: data, as: UTF8.self)
        } onCancel: { if process.isRunning { process.terminate() } }
    }
    struct Account: Decodable, Equatable {
        let loggedIn: Bool
        let email: String?
        let orgId: String?
        let authMethod: String?
        var active: Bool { loggedIn && (authMethod == nil || authMethod == "claude.ai") }
        func changed(from old: Account) -> Bool {
            active && (!old.active || email?.lowercased() != old.email?.lowercased() || orgId != old.orgId)
        }
    }
    nonisolated static func account() async throws -> Account {
        let answer = try await run(["auth", "status"])
        guard let account = try? JSONDecoder().decode(Account.self, from: Data(answer.utf8)) else {
            throw Trouble("Couldn’t read the Claude Code account. Try again.")
        }
        return account
    }
    nonisolated static func isSignedIn() async throws -> Bool {
        try await account().active
    }
    nonisolated static func signIn() async throws -> Account {
        _ = try await run(["auth", "login", "--claudeai"], requireSuccess: true)
        return try await account()
    }
    /// The program keeps the account it was started with, so it has to start again.
    static func accountChanged() {
        UserDefaults.standard.removeObject(forKey: retryKey)
        guard let inUse, !inUse.closed else { return }
        inUse.resetFallback()
        inUse.last = nil
        inUse.hangUp()
    }
    /// What the person types in Terminal. The sign-in is between them and Anthropic.
    nonisolated static var signInCommand: String {
        guard let program = find() else { return "claude auth login" }
        return program.hasSuffix("/bin/claude") ? "claude auth login" : "\"\(program)\" auth login"
    }

    // MARK: Asking

    /// Starts it ahead of time, because that takes most of a second.
    func warm() async throws { try start() }
    private func start() throws {
        if wire != nil { return }
        if closed { throw CancellationError() }
        let wire = try makeWire(model ?? Maker.claudeCode.recommended ?? "", instructions)
        life += 1
        let mine = life
        try wire.open(line: { [weak self] data in
            let box = Unchecked((try? JSONSerialization.jsonObject(with: data)) as? JSON)
            Task { @MainActor in if let self, self.life == mine, let event = box.value { self.receive(event) } }
        }, ended: { [weak self] in
            Task { @MainActor in if let self, self.life == mine { self.hangUp() } }
        })
        self.wire = wire
        (asked, pictures, ending, cut) = (0, 0, false, false)
    }
    /// Ends the answer that is being written. It stays open and remembers the rest.
    private func cutOff() {
        guard let old = waiting else { return }
        (waiting, ending) = (nil, true)
        wire?.send(["type": "control_request", "request_id": "cut-\(message)", "request": ["subtype": "interrupt"]])
        old.resume(throwing: CancellationError())
    }
    /// The end of that takes a hundredth of a second. One that never comes means it hangs.
    private func ended() async throws {
        let began = ContinuousClock.now, mine = life
        while ending, life == mine {
            if began.duration(to: .now) > .seconds(1) { return hangUp(CancellationError()) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    /// The next request begins with a new one.
    private func hangUp(_ error: Error = Trouble("Claude Code stopped. Try again.")) {
        life += 1
        wire?.close()
        wire = nil
        let old = waiting
        waiting = nil
        old?.resume(throwing: error)
    }
    func close() {
        // Keep the deadline across restarts and provider changes.
        backup?.close()
        backup = nil
        (last, closed) = (nil, true)
        hangUp(CancellationError())
    }

    func ask(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if let retryAt, retryAt <= now() { resetFallback() }
        if !fallbackEnabled || retryAt == nil {
            let attempt = Attempt()
            do {
                return try await askClaude(text, shot: shot, act: { args in
                    await MainActor.run { attempt.mark() }
                    return try await act(args)
                }, said: said)
            } catch let issue as Trouble where issue == Self.usageLimit && fallbackEnabled {
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                // A later Claude turn must not resume the request ChatGPT handled.
                last = nil
                let current = now()
                retryAt = reportedReset.flatMap { $0 > current ? $0 : nil } ?? current.addingTimeInterval(3600)
                defaults?.set(retryAt, forKey: Self.retryKey)
                // Never replay a request after it has already touched the desktop.
                if attempt.acted {
                    throw Trouble("Claude hit its limit after starting. Ask ChatGPT to continue from here.")
                }
            }
        }
        let choice = defaults?.string(forKey: Self.fallbackModelKey) ?? ""
        if let previous = backup, backupChoice != choice {
            previous.close()
            backup = nil
        }
        let plan = backup ?? makeBackup()
        if backup == nil {
            plan.model = choice.isEmpty ? Maker.chatGPT.savedModel : choice
            backupChoice = choice
            backup = plan
        }
        plan.fast = fast
        if !told {
            told = true
            Self.switched()
        }
        return try await plan.ask(text, shot: shot, act: act, said: said)
    }

    private func askClaude(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
        cutOff()
        request += 1
        let me = request
        try await ended()
        if asked >= Mind.maxTurns || pictures >= Keyed.maxPictures { hangUp() }
        try start()
        self.said = said
        let words = text, mine = life
        var text = text
        if cut { text = "(The person cut off what came before this, so it may not be done.)\n\n" + text }
        cut = false
        if asked == 0, !text.contains(Recent.heading), let last { text = "Before this, the person asked: “\(last.asked)”. Your last words were: “\(last.answered)”.\n\nNow they ask: \(text)" }
        var picture = shot, seen = shot?.jpeg, mistakes = 0
        asked += 1
        do {
            while true {
                let answer = try await say(text, picture)
                guard let steps = Self.steps(in: answer) else {
                    let reply = Self.isNothing(answer) ? "" : answer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !reply.isEmpty { said(reply) }
                    last = (words, reply)
                    return reply
                }
                picture = nil
                do {
                    let (note, shot) = try await act(steps)
                    mistakes = 0
                    text = note.isEmpty ? "Done." : note
                    if let shot, shot.retry == .none, shot.jpeg == seen { text += "\nThe screen is exactly the same as in the last picture." } else if let shot { (picture, seen) = (shot, shot.jpeg) }
                } catch let checkpoint as Checkpoint { throw checkpoint } catch is CancellationError { throw CancellationError() } catch {
                    mistakes += 1
                    if mistakes > Mind.maxCorrections { throw error }
                    text = error.localizedDescription
                }
                try Task.checkCancellation()
            }
        } catch {
            guard me == request else { throw error }
            last = error is Checkpoint ? nil : (words, "(stopped)")
            if error is CancellationError { cut = true } else if life == mine { hangUp(CancellationError()) }
            throw error
        }
    }
    private func say(_ text: String, _ shot: Shot?) async throws -> String {
        try Task.checkCancellation()
        guard let wire else { throw Trouble("Claude Code stopped. Try again.") }
        limitRejected = false
        reportedReset = nil
        var parts: [JSON] = []
        if let shot {
            pictures += 1
            parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpeg.base64EncodedString()] as JSON])
        }
        parts.append(["type": "text", "text": text])
        (part, heard) = ("", .now)
        message += 1
        let mine = message
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                waiting = next
                wire.send(["type": "user", "message": ["role": "user", "content": parts] as JSON])
                Task { [weak self] in
                    while let self, self.message == mine, self.waiting != nil {
                        if self.heard.duration(to: .now) > Self.patience { return self.hangUp(Trouble("Claude is taking too long to answer. Try again.")) }
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in if self.message == mine { self.cutOff() } }
        }
    }

    // MARK: Hearing back

    private func receive(_ event: JSON) {
        heard = .now
        if ending {
            // What is left of the one that was cut off.
            if event["type"] as? String == "result" { ending = false }
            return
        }
        switch event["type"] as? String {
        case "rate_limit_event":
            guard let info = event["rate_limit_info"] as? JSON else { break }
            limitRejected = info["status"] as? String == "rejected"
            if limitRejected, let timestamp = info["resetsAt"] as? Double ?? info["resets_at"] as? Double {
                reportedReset = Date(timeIntervalSince1970: timestamp > 1e12 ? timestamp / 1000 : timestamp)
            }
        case "stream_event":
            let inner = event["event"] as? JSON
            if inner?["type"] as? String == "message_start" { part = "" }
            guard waiting != nil, let delta = inner?["delta"] as? JSON, delta["type"] as? String == "text_delta", let piece = delta["text"] as? String else { return }
            part += piece
            // Steps aren't words for the person.
            let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, !clean.contains("{"), !clean.hasPrefix("`"), !Self.isNothing(clean) { said(clean) }
        case "result":
            guard let next = waiting else { return }
            waiting = nil
            let text = event["result"] as? String ?? ""
            if event["is_error"] as? Bool == true || event["subtype"] as? String != "success" { next.resume(throwing: limitRejected ? Self.usageLimit : Self.trouble(text)) } else { next.resume(returning: text) }
        default: break
        }
    }
    nonisolated static func isNothing(_ text: String) -> Bool { ["", "-", "–", "—"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    /// The steps in an answer, also when there are words or a code fence around them.
    nonisolated static func steps(in text: String) -> String? {
        guard let from = text.firstIndex(of: "{"), let to = text.lastIndex(of: "}"), from < to else { return nil }
        let inside = String(text[from...to])
        // Broken JSON goes on as well, so that it's told what is wrong with it.
        return inside.contains("\"steps\"") ? inside : nil
    }
    nonisolated static func trouble(_ text: String) -> Trouble {
        let low = text.lowercased()
        if low.contains("/login") || low.contains("logged in") || low.contains("authenticat") || low.contains("oauth") { return Trouble("Claude Code isn’t signed in. Open Avela’s settings to see how.") }
        if low.contains("context limit") || low.contains("context window") || low.contains("too long") { return Trouble(Mind.Words.long) }
        if ["usage limit", "rate limit", "rate_limit", "claude limit", "hit your limit", "hit your claude", "plan limit", "quota exceeded", "session limit", "weekly limit", "out of extra usage"].contains(where: low.contains) { return usageLimit }
        if low.contains("credit") { return Trouble("Claude is out of credits.") }
        return Trouble("Claude couldn’t answer. Try again.")
    }
}
