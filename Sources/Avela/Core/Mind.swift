import AppKit
import Foundation

typealias JSON = [String: Any]

// MARK: - The line to the server

/// Carries JSON lines to and from `codex app-server`. Tests put a fake here.
protocol Wire: AnyObject {
    /// `line` and `ended` may be called on any thread, but always in order.
    func open(line: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws
    func send(_ message: JSON)
    func close()
}

/// The app-server that comes with ChatGPT, as a child process.
final class CodexProcess: Wire, @unchecked Sendable {
    private let program: String
    private let arguments: [String]
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let writing = DispatchQueue(label: "hover.mind.write")
    private var rest = Data()

    /// The person's own tools would act without Avela's checks, so the AI gets
    /// the desktop tool and nothing else. Codex ignores a name it doesn't know.
    static let settings = [
        #"model_provider="openai""#,
        #"web_search="disabled""#,
        "features.shell_tool=false",
        "features.apps=false",
        "features.plugins=false",
        "features.hooks=false",
        "features.multi_agent=false",
        "features.goals=false",
        "features.memories=false",
        "features.view_image=false",
        "features.image_generation=false",
        "features.sleep_tool=false",
        "skills.include_instructions=false",
        "include_permissions_instructions=false",
        "tools.experimental_request_user_input.enabled=false",
        "notify=[]",
    ]

    static func find(
        home: String = NSHomeDirectory(),
        exists: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        let apps = ["/Applications", home + "/Applications"].flatMap { folder in
            ["ChatGPT.app", "Codex.app"].flatMap { app in
                ["codex-cli/bin/codex", "codex"].map { "\(folder)/\(app)/Contents/Resources/\($0)" }
            }
        }
        let tools = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].map { $0 + "/codex" }
        return (apps + tools).first(where: exists)
    }

    init() throws {
        guard let program = Self.find() else { throw Trouble(Mind.Words.missing) }
        self.program = program
        arguments = ["app-server", "--stdio"] + Self.settings.flatMap { ["-c", $0] }
    }
    init(program: String, arguments: [String]) { (self.program, self.arguments) = (program, arguments) }

    func open(line: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws {
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = Self.environment()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Without this, writing to a server that died would end Avela too.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                ended()
            } else {
                self?.split(data).forEach(line)
            }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw Trouble(Mind.Words.broken)
        }
    }

    static func environment() -> [String: String] {
        // A key in the environment would be used, and billed, instead of the plan.
        var environment = ProcessInfo.processInfo.environment
        for name in environment.keys where name.uppercased().hasSuffix("_API_KEY") || name == "OPENAI_BASE_URL" || name.hasPrefix("ANTHROPIC_") || name.hasPrefix("CLAUDE") {
            environment[name] = nil
        }
        // The app starts with a short PATH, and npm's launcher needs to find node.
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        return environment
    }

    /// Only the reading handler calls this, one piece at a time.
    private func split(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: 10) {
            lines.append(rest + data[start..<end])
            rest = Data()
            start = end + 1
        }
        rest.append(data[start...])
        return lines
    }

    func send(_ message: JSON) {
        let box = Unchecked(message)
        // Pictures are large, so they are encoded and written off the main thread.
        writing.async { [input] in
            guard var data = try? JSONSerialization.data(withJSONObject: box.value) else { return }
            data.append(10)
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    func close() {
        if process.isRunning { process.terminate() }
    }
}

/// Moves a value that nobody else keeps between threads.
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The server went away.
private struct Gone: Error {}

/// What the server said about a request that failed.
struct Refusal: Error {
    let error: JSON
}

/// Matches answers to requests and passes on everything else in order.
@MainActor
private final class Link {
    private let wire: Wire
    private var last = 0
    private var waiting: [Int: (Result<JSON, Error>) -> Void] = [:]
    private var lines: AsyncStream<Unchecked<JSON>>.Continuation?
    private(set) var alive = false
    var event: (JSON) -> Void = { _ in }
    var ended: () -> Void = {}

    init(_ wire: Wire) { self.wire = wire }

    func open() throws {
        let (stream, lines) = AsyncStream<Unchecked<JSON>>.makeStream()
        self.lines = lines
        try wire.open(
            line: { data in
                if let message = try? JSONSerialization.jsonObject(with: data) as? JSON {
                    lines.yield(Unchecked(message))
                }
            },
            ended: { lines.finish() })
        alive = true
        Task { [weak self] in
            for await line in stream { self?.receive(line.value) }
            self?.end()
        }
    }

    private func receive(_ message: JSON) {
        guard alive else { return }
        if message["method"] != nil { return event(message) }
        guard let id = message["id"] as? Int, let done = waiting.removeValue(forKey: id) else { return }
        if let error = message["error"] as? JSON {
            done(.failure(Refusal(error: error)))
        } else {
            done(.success(message["result"] as? JSON ?? [:]))
        }
    }

    func send(_ message: JSON) {
        if alive { wire.send(message) }
    }

    /// `done` runs before the next line is read, so it can note a turn's id
    /// before the first event of that turn arrives.
    func request(_ method: String, _ params: JSON = [:], done: @escaping (Result<JSON, Error>) -> Void) {
        guard alive else { return done(.failure(Gone())) }
        last += 1
        let id = last
        waiting[id] = done
        send(["id": id, "method": method, "params": params])
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.waiting.removeValue(forKey: id)?(.failure(Trouble(Mind.Words.slow)))
        }
    }

    func request(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        try await withCheckedThrowingContinuation { next in
            request(method, params) { result in next.resume(with: result.map(Unchecked.init)) }
        }.value
    }

    func close() {
        event = { _ in }
        ended = {}
        end()
    }

    private func end() {
        guard alive else { return }
        alive = false
        lines?.finish()
        wire.close()
        let open = waiting.values
        waiting = [:]
        open.forEach { $0(.failure(Gone())) }
        ended()
    }
}

// MARK: - Mind

/// Asks ChatGPT, through one app-server and one thread that stay warm.
@MainActor
final class Mind {
    typealias Act = @Sendable (Any) async throws -> (note: String, shot: Shot?)

    enum Words {
        nonisolated static let missing = "Avela needs the ChatGPT app. Install it, sign in, then try again."
        nonisolated static let signIn = "Open ChatGPT and sign in, then try again."
        nonisolated static let limit = "You’ve reached your ChatGPT usage limit. Try again later."
        nonisolated static let offline = "Can’t reach ChatGPT. Check your internet connection, then try again."
        nonisolated static let model = "That model isn’t available on your ChatGPT account. Choose another one."
        nonisolated static let broken = "ChatGPT’s helper didn’t start. Update the ChatGPT app, then try again."
        nonisolated static let slow = "ChatGPT is taking too long to answer. Try again."
        nonisolated static let busy = "ChatGPT is having trouble right now. Try again in a moment."
        nonisolated static let stopped = "ChatGPT stopped partway."
        nonisolated static let refused = "ChatGPT won’t help with that request."
        nonisolated static let long = "That got too long for one request. Ask for the next part."
        nonisolated static let failed = "ChatGPT couldn’t answer. Try again."
    }

    /// Quick enough to feel direct, and it sees well enough to click in the right place.
    nonisolated static let recommended = "gpt-6.1-terra"
    static let maxTurns = 30
    static let maxCorrections = 2
    static let toolName = "desktop"

    /// One request, from `ask` until it returns.
    private final class Run {
        let text: String
        let shot: Shot?
        let act: Act
        let said: @Sendable (String) -> Void
        var finish: CheckedContinuation<String, Error>?
        var work: Task<Void, Never>?
        var action: Task<Void, Never>?
        var turn: String?
        var begun = false
        var retried = false
        var call: Any?
        var jpeg: Data?
        var called = false
        var mistakes = 0
        var mistake: Trouble?
        var item: String?
        var part = ""
        var reply = ""
        var heard = ContinuousClock.now
        var done: Bool { finish == nil }

        init(text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) {
            self.text = text
            self.shot = shot
            self.act = act
            self.said = said
            jpeg = shot?.jpeg
        }
    }

    private(set) var models: [(id: String, name: String)] = []
    /// Nil until the first connection picks one. A change counts from the next request.
    var model: String?
    var fast = false

    private let instructions: String
    private let tool: JSON
    private let makeWire: () throws -> Wire
    private var link: Link?
    private var warming: Task<Void, Error>?
    private var warmth = 0
    private var closes = 0
    private var tiers: [String: String] = [:]
    private var thread: String?
    private var turns = 0
    /// A turn is open on the server, even if nobody waits for it any more.
    private var busy = false
    private var idle: [CheckedContinuation<Void, Never>] = []
    private var run: Run?
    /// The last exchange. A new thread gets it, so that “make it red” still makes sense.
    private var last: (asked: String, answered: String)?
    private var revived = false
    private var quitting: NSObjectProtocol?

    nonisolated static let patience = Duration.seconds(90)

    convenience init(instructions: String, tool: JSON) {
        self.init(instructions: instructions, tool: tool, wire: { try CodexProcess() })
    }

    init(instructions: String, tool: JSON, wire: @escaping () throws -> Wire) {
        self.instructions = instructions
        self.tool = tool
        makeWire = wire
        quitting = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    deinit {
        quitting.map(NotificationCenter.default.removeObserver)
    }

    // MARK: Connecting

    /// Connects and opens the thread, unless both are there already.
    func warm() async throws {
        let life = closes
        do {
            try await prepare()
        } catch is Gone {
            if closes != life { throw CancellationError() }
            // It may have been replaced by an update. One new start is worth a try.
            do { try await prepare() } catch is Gone { throw Trouble(Words.broken) }
        }
    }

    private func prepare() async throws {
        if link?.alive == true, thread != nil { return }
        if let warming { return try await warming.value }
        warmth += 1
        let mine = warmth
        let task = Task {
            defer { if warmth == mine { warming = nil } }
            do {
                try await connect()
            } catch let refusal as Refusal {
                let trouble = Self.trouble(refusal.error)
                // The next try has to read the sign-in again.
                if warmth == mine { hangUp() }
                throw trouble
            } catch {
                if warmth == mine { hangUp() }
                throw error
            }
        }
        warming = task
        try await task.value
    }

    private func connect() async throws {
        let link = try await connected()
        guard let model, models.contains(where: { $0.id == model }) else { throw Trouble(Words.model) }
        let folder = FileManager.default.temporaryDirectory.path
        // Servers can only be turned off by name. Without the names, don't start.
        guard let config = try await link.request("config/read", ["cwd": folder])["config"] as? JSON else {
            throw Trouble(Words.broken)
        }
        let servers = (config["mcp_servers"] as? JSON ?? [:]).mapValues { _ in ["enabled": false] }
        var params: JSON = [
            "model": model,
            "modelProvider": "openai",
            "ephemeral": true,
            "cwd": folder,
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "environments": [Any](),
            // Leaves out the person's own AGENTS.md as well.
            "isolatedDynamicTools": true,
            "baseInstructions": instructions + Self.toolRules,
            "developerInstructions": "",
            "dynamicTools": [[
                "type": "function",
                "name": Self.toolName,
                "description": tool["description"] as? String ?? "Look at the screen and act on it.",
                "inputSchema": tool,
            ] as JSON],
        ]
        params["config"] = ["mcp_servers": servers, "agents": ["enabled": false]] as JSON
        var started: JSON
        do {
            started = try await link.request("thread/start", params)
        } catch is Refusal {
            // An older version takes the setting for an agent called “enabled”.
            params["config"] = ["mcp_servers": servers] as JSON
            started = try await link.request("thread/start", params)
        }
        guard let id = (started["thread"] as? JSON)?["id"] as? String else { throw Trouble(Words.broken) }
        guard self.link === link, link.alive else { throw Gone() }
        thread = id
        turns = 0
        busy = false
    }

    /// Only account and model metadata. Settings never starts a conversation.
    func listModels() async throws -> [(id: String, name: String)] {
        _ = try await connected()
        return models
    }

    private func connected() async throws -> Link {
        if let link, link.alive { return link }
        let link = Link(try makeWire())
        self.link = link
        link.event = { [weak self] in self?.receive($0) }
        link.ended = { [weak self, weak link] in
            if let self, self.link === link { self.lost() }
        }
        try link.open()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        _ = try await link.request("initialize", [
            "clientInfo": ["name": "hover", "title": "Avela", "version": version],
            "capabilities": ["experimentalApi": true],
        ])
        link.send(["method": "initialized", "params": JSON()])
        async let who = link.request("account/read", ["refreshToken": false])
        async let list = link.request("model/list")
        guard (try await who["account"] as? JSON)?["type"] as? String == "chatgpt" else {
            throw Trouble(Words.signIn)
        }
        read(models: try await list["data"] as? [JSON] ?? [])
        return link
    }

    private func read(models list: [JSON]) {
        let usable = list.filter {
            $0["hidden"] as? Bool != true && ($0["inputModalities"] as? [String] ?? []).contains("image")
        }
        models = usable.compactMap { entry in
            (entry["model"] as? String).map { ($0, entry["displayName"] as? String ?? $0) }
        }
        tiers = [:]
        for entry in usable {
            let names = (entry["serviceTiers"] as? [JSON] ?? []).compactMap { $0["id"] as? String }
            if let id = entry["model"] as? String, names.contains("priority") { tiers[id] = "priority" }
        }
        if model == nil {
            let standard = usable.first { $0["isDefault"] as? Bool == true } ?? usable.first
            model = models.first { $0.id == Self.recommended }?.id ?? standard?["model"] as? String
        }
    }

    /// Newer models call the tool from a script and see only what it shows them.
    private static let toolRules = """


        Only use the \(toolName) function. Do not use a shell, files, other tools or agents.
        If you call \(toolName) from code, make one call per script and always show its whole result, exactly \
        like this: const r = await tools.\(toolName)({ … }); for (const line of String(r).split("\\n")) \
        line.startsWith("data:image/") ? image(line) : text(line);
        """

    private func hangUp() {
        let old = link
        link = nil
        old?.close()
        forget()
    }

    private func forget() {
        thread = nil
        release()
    }

    /// The server went away by itself.
    private func lost() {
        hangUp()
        if let run, run.begun {
            retry(run, or: Trouble(Words.stopped))
        } else if run == nil, !revived {
            // Get ready for the next request, but don't keep starting a broken server.
            revived = true
            Task { try? await prepare() }
        }
    }

    // MARK: Asking

    /// Runs one request. `said` gets the message being written so far. It starts
    /// again when the AI begins another message after an action.
    func ask(
        _ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let next = Run(text: text, shot: shot, act: act, said: said)
        if let run { settle(run, .failure(CancellationError())) }
        run = next
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { finish in
                next.finish = finish
                next.work = Task { await self.drive(next) }
                watch(next)
            }
        } onCancel: {
            Task { @MainActor in self.settle(next, .failure(CancellationError())) }
        }
    }

    func close() {
        if let run { settle(run, .failure(CancellationError())) }
        closes += 1
        warmth += 1
        warming = nil
        hangUp()
    }

    private func drive(_ run: Run) async {
        do {
            while !run.done {
                try await warm()
                if !busy { break }
                await quiet()
            }
            if !run.done { try begin(run) }
        } catch is Gone {
            retry(run, or: Trouble(Words.broken))
        } catch {
            settle(run, .failure(error))
        }
    }

    /// Input sent during an open turn would join that turn, so wait for its end.
    private func quiet() async {
        let old = (thread, turns)
        Task {
            try? await Task.sleep(for: .seconds(3))
            if busy, (thread, turns) == old { forget() }
        }
        await withCheckedContinuation { idle.append($0) }
    }

    private func release() {
        busy = false
        let waiting = idle
        idle = []
        waiting.forEach { $0.resume() }
    }

    private func begin(_ run: Run) throws {
        guard let link, let thread, let model else { throw Gone() }
        guard models.contains(where: { $0.id == model }) else { throw Trouble(Words.model) }
        var input: [JSON] = []
        if let shot = run.shot { input.append(["type": "image", "url": Self.address(shot)]) }
        var text = run.text
        if turns == 0, !text.contains(Recent.heading), let last {
            text = "Before this, the person asked: “\(last.asked)”. Your last words were: “\(last.answered)”.\n\nNow they ask: \(text)"
        }
        input.append(["type": "text", "text": text, "text_elements": [Any]()])
        busy = true
        turns += 1
        run.begun = true
        run.heard = .now
        link.request("turn/start", [
            "threadId": thread,
            "input": input,
            "model": model,
            "effort": "low",
            // Without this, the speed in the person's own settings would count.
            "serviceTierForTurn": fast ? tiers[model] ?? "default" : "default",
        ]) { [weak self, weak link] result in
            guard let self, self.link === link, self.thread == thread else { return }
            switch result {
            case .success(let answer):
                run.turn = (answer["turn"] as? JSON)?["id"] as? String
                if run.done { self.interrupt(run) }
            case .failure(let error):
                if error is Gone { return }
                self.release()
                self.fail(run, error)
            }
        }
    }

    private func interrupt(_ run: Run) {
        guard let thread, let turn = run.turn else { return }
        link?.request("turn/interrupt", ["threadId": thread, "turnId": turn]) { _ in }
    }

    /// Ends a request once, whatever the reason, and leaves nothing open.
    private func settle(_ run: Run, _ result: Result<String, Error>, over: Bool = false) {
        guard let finish = run.finish else { return }
        run.finish = nil
        if self.run === run { self.run = nil }
        run.work?.cancel()
        run.action?.cancel()
        if !over { interrupt(run) }
        if let call = run.call { answer(call, false, "Stopped. Nothing else ran.") }
        run.call = nil
        finish.resume(with: result)
    }

    /// Asks again on a new server or thread, but never repeats what was already done.
    private func retry(_ run: Run, or trouble: Trouble) {
        if run.done { return }
        run.action?.cancel()
        run.call = nil
        if run.retried || run.called {
            last = (run.text, run.reply)
            return settle(run, .failure(trouble), over: true)
        }
        run.retried = true
        run.begun = false
        run.turn = nil
        run.work = Task { await drive(run) }
    }

    private func fail(_ run: Run, _ error: Error) {
        guard let refusal = error as? Refusal else { return settle(run, .failure(error), over: true) }
        let trouble = Self.trouble(refusal.error)
        if Self.code(refusal.error) == "contextWindowExceeded" {
            forget()
            return retry(run, or: trouble)
        }
        settle(run, .failure(trouble), over: true)
        // The next request has to read the sign-in again.
        if trouble.words == Words.signIn { hangUp() }
    }

    /// Gives up on a server that says nothing while it's the one to speak.
    private func watch(_ run: Run) {
        Task { [weak self, weak run] in
            while let run, !run.done {
                if run.begun, run.call == nil, run.heard.duration(to: .now) > Self.patience {
                    self?.settle(run, .failure(Trouble(Words.slow)))
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Events

    private func receive(_ message: JSON) {
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? JSON ?? [:]
        let id = message["id"]
        if let id, method != "item/tool/call" {
            link?.send(["id": id, "error": ["code": -32601, "message": "Unsupported request"] as JSON])
            return
        }
        let turn = params["turnId"] as? String ?? (params["turn"] as? JSON)?["id"] as? String
        guard params["threadId"] as? String == thread, let run, let turn, run.turn == turn else {
            if let id { answer(id, false, "Stopped. Nothing ran.") }
            if method == "turn/completed", params["threadId"] as? String == thread { ended() }
            return
        }
        run.heard = .now
        switch method {
        case "item/tool/call":
            if let id { call(run, id, params) }
        case "item/agentMessage/delta":
            guard let piece = params["delta"] as? String else { return }
            write(run, item: params["itemId"] as? String, run.part + piece, piece)
        case "item/completed":
            guard let item = params["item"] as? JSON, item["type"] as? String == "agentMessage",
                let text = item["text"] as? String
            else { return }
            write(run, item: item["id"] as? String, text, text)
        case "error":
            // The whole message comes again, so the words so far would show twice.
            if params["willRetry"] as? Bool == true { run.part = "" }
        case "turn/completed":
            ended()
            conclude(run, params["turn"] as? JSON ?? [:])
        default:
            break
        }
    }

    private func write(_ run: Run, item: String?, _ whole: String, _ fresh: String) {
        let text = item == run.item ? whole : fresh
        run.item = item
        guard text != run.part else { return }
        run.part = text
        if text.contains(where: { !$0.isWhitespace }) {
            run.reply = text
            run.said(text)
        }
    }

    /// The open turn is over. A long thread gets slow, so a new one takes its place.
    private func ended() {
        release()
        guard turns >= Self.maxTurns, let old = thread else { return }
        thread = nil
        link?.request("thread/unsubscribe", ["threadId": old]) { _ in }
        Task { try? await prepare() }
    }

    private func conclude(_ run: Run, _ turn: JSON) {
        switch turn["status"] as? String {
        case "completed":
            revived = false
            if let mistake = run.mistake, run.part.isEmpty {
                return settle(run, .failure(mistake), over: true)
            }
            last = (run.text, run.reply)
            settle(run, .success(run.reply), over: true)
        case "interrupted":
            settle(run, .failure(Trouble(Words.stopped)), over: true)
        default:
            fail(run, Refusal(error: turn["error"] as? JSON ?? [:]))
        }
    }

    private func call(_ run: Run, _ id: Any, _ params: JSON) {
        guard params["tool"] as? String == Self.toolName else {
            run.mistakes += 1
            if run.mistakes > Self.maxCorrections {
                answer(id, false, "Unknown tool.")
                return settle(run, .failure(Trouble(Words.failed)))
            }
            return answer(id, false, "Only \(Self.toolName) is available.")
        }
        guard run.call == nil else {
            return answer(id, false, "Nothing ran. Make one call at a time and wait for its result.")
        }
        run.call = id
        run.called = true
        let arguments = Unchecked(params["arguments"] ?? JSON())
        run.part = ""
        run.action = Task { [act = run.act] in
            do {
                let (note, shot) = try await act(arguments.value)
                if run.call == nil { return }
                run.mistakes = 0
                run.mistake = nil
                report(run, id, note, shot)
            } catch let checkpoint as Checkpoint {
                guard self.run === run else { return }
                settle(run, .failure(checkpoint))
                last = nil
                hangUp()
            } catch is CancellationError {
                settle(run, .failure(CancellationError()))
            } catch {
                if run.call == nil { return }
                let trouble = error as? Trouble ?? Trouble(error.localizedDescription)
                run.mistakes += 1
                run.mistake = trouble
                if run.mistakes > Self.maxCorrections { return settle(run, .failure(trouble)) }
                run.call = nil
                run.heard = .now
                answer(id, false, trouble.words)
            }
        }
    }

    private func report(_ run: Run, _ id: Any, _ note: String, _ shot: Shot?) {
        var text = note.isEmpty ? "Done." : note
        var picture: String?
        if let shot {
            // Only the very same picture is left out. A ticked box or a few letters
            // are easy to miss, and the AI would do the step again.
            if shot.retry == .none, shot.jpeg == run.jpeg {
                text += "\nThe screen is exactly the same as in the last picture."
            } else {
                picture = Self.address(shot)
                run.jpeg = shot.jpeg
            }
        }
        run.call = nil
        run.heard = .now
        answer(id, true, text, picture)
    }

    private func answer(_ id: Any, _ success: Bool, _ text: String, _ picture: String? = nil) {
        var items: [JSON] = [["type": "inputText", "text": text]]
        if let picture { items.append(["type": "inputImage", "imageUrl": picture]) }
        link?.send(["id": id, "result": ["success": success, "contentItems": items] as JSON])
    }

    private static func address(_ shot: Shot) -> String {
        "data:image/jpeg;base64," + shot.jpeg.base64EncodedString()
    }

    // MARK: Wording

    /// Codex names a code, sometimes with the status of ChatGPT's answer.
    nonisolated private static func code(_ error: JSON) -> String {
        let info = error["codexErrorInfo"] ?? (error["data"] as? JSON)?["codexErrorInfo"]
        return info as? String ?? (info as? JSON)?.keys.first ?? ""
    }

    nonisolated private static func status(_ error: JSON) -> Int? {
        let info = error["codexErrorInfo"] as? JSON
        if let status = (info?.values.first as? JSON)?["httpStatusCode"] as? Int { return status }
        if let status = (error["data"] as? JSON)?["statusCode"] as? Int { return status }
        let message = error["message"] as? String ?? ""
        return message.firstMatch(of: #/\(HTTP (\d{3})\)/#).flatMap { Int($0.1) }
    }

    /// Codex's own words can hold addresses and folders, so people never see them.
    nonisolated static func trouble(_ error: JSON) -> Trouble {
        let message = (error["message"] as? String ?? "").lowercased()
        let code = code(error), status = status(error)
        func says(_ parts: String...) -> Bool { parts.contains { message.contains($0) } }

        if code == "unauthorized" || status == 401 || (error["data"] as? JSON)?["action"] as? String == "relogin"
            || says("sign in again", "unauthorized", "not logged in", "selected workspace missing")
        {
            return Trouble(Words.signIn)
        }
        if code == "modelNotFound"
            || says("model_not_found", "not supported when using codex", "newer version of codex")
        {
            return Trouble(Words.model)
        }
        if code == "contextWindowExceeded" { return Trouble(Words.long) }
        if code.hasSuffix("LimitExceeded") || code == "sessionBudgetExceeded" || status == 429 || status == 402
            || says("usage limit")
        {
            return Trouble(Words.limit)
        }
        if code.hasSuffix("Policy") || code == "misalignmentPolicyViolation" { return Trouble(Words.refused) }
        if ["internalServerError", "serverOverloaded", "flexUnavailable", "policyCapacityUnavailable"].contains(code)
            || (status ?? 0) >= 500
        {
            return Trouble(Words.busy)
        }
        if status == nil, code.hasPrefix("http") || code.hasPrefix("response")
            || says("error sending request", "dns", "offline", "network", "connection", "timed out", "cloud config",
                "workspace routing discovery")
        {
            return Trouble(Words.offline)
        }
        return Trouble(Words.failed)
    }
}
