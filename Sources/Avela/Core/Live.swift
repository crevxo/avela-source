import AVFoundation
import Foundation

/// Where Live's messages go. Tests put a fake here.
protocol LiveLine: AnyObject, Sendable {
    func open(_ request: URLRequest, heard: @escaping @Sendable (Result<Data, Error>) -> Void)
    func send(_ message: String)
    func close()
}
private final class Socket: LiveLine, @unchecked Sendable {
    private var task: URLSessionWebSocketTask?
    func open(_ request: URLRequest, heard: @escaping @Sendable (Result<Data, Error>) -> Void) {
        let task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 16 << 20
        self.task = task
        task.resume()
        listen(task, heard)
    }
    private func listen(_ task: URLSessionWebSocketTask, _ heard: @escaping @Sendable (Result<Data, Error>) -> Void) {
        task.receive { [weak self] result in
            switch result {
            case .success(.string(let text)): heard(.success(Data(text.utf8)))
            case .success(.data(let data)): heard(.success(data))
            case .success: break
            case .failure(let error):
                let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
                return heard(.failure(status >= 400 ? Live.refusal(status) : error))
            }
            self?.listen(task, heard)
        }
    }
    func send(_ message: String) { task?.send(.string(message)) { _ in } }
    func close() { task?.cancel(with: .normalClosure, reason: nil) }
}

/// Hears the person and sees the screen over one open line, so it can begin with
/// the first clause of a sentence. Paid by use with the person's own OpenAI key.
@MainActor
final class Live {
    typealias Act = Mind.Act
    enum Model: String, CaseIterable {
        case full = "gpt-realtime-2.1", mini = "gpt-realtime-2.1-mini"
        /// Dollars for a million tokens, from OpenAI's price list in December 2026.
        var price: (text: Double, audio: Double, image: Double, cachedText: Double, cachedAudio: Double, cachedImage: Double, out: Double) {
            switch self {
            case .full: (4, 32, 5, 0.4, 0.4, 0.5, 24)
            case .mini: (0.6, 10, 0.8, 0.06, 0.3, 0.08, 2.4)
            }
        }
    }
    static let quiet = Duration.seconds(20)
    /// This month's money is used up.
    struct OverLimit: Error {}
    static let maxRounds = 40

    private final class Run {
        let act: Act, said: @Sendable (String) -> Void
        let number: Int
        var finish: CheckedContinuation<String, Error>?
        var response: String?
        var reply = "", rounds = 0, mistakes = 0
        var work: Task<Void, Never>?
        /// A call the model waits for. It has to be answered, whatever happens.
        var open: Set<String> = []
        /// It is our turn while a step runs, and that can take as long as it likes.
        var acting = false
        var heard = ContinuousClock.now
        init(_ number: Int, _ act: @escaping Act, _ said: @escaping @Sendable (String) -> Void) {
            (self.number, self.act, self.said) = (number, act, said)
        }
    }

    var model = Model.full
    /// Told what each answer cost, in dollars.
    var spent: (Double) -> Void = { _ in }
    /// Asked before anything that costs more.
    var mayGoOn: () -> Bool = { true }
    var patience = Duration.seconds(25)
    private let instructions: String, tool: JSON
    private let key: () -> String?
    private let makeLine: () -> LiveLine
    private var line: LiveLine?
    private var ready = false
    private var waiting: [String] = []
    /// Sound from just before the line opened, so the first word isn't lost.
    private var sound = Data()
    private var run: Run?
    private var count = 0
    private var images: [String] = []
    private var last: (asked: String, answered: String)?
    private var sleep: Task<Void, Never>?
    private var heardSound = false

    init(instructions: String, tool: JSON, key: @escaping () -> String?, line: @escaping () -> LiveLine = { Socket() }) {
        self.instructions = instructions
        self.tool = tool
        self.key = key
        makeLine = line
    }

    // MARK: The line

    /// Opens the line if it's closed. Called with the first words, not before,
    /// because an open line costs money as soon as something is said into it.
    func wake() throws {
        rest()
        guard line == nil else { return }
        guard let key = key(), !key.isEmpty else { throw Trouble("Live needs an OpenAI API key. Add it in Avela’s settings.") }
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?model=\(model.rawValue)")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let line = makeLine()
        self.line = line
        ready = false
        line.open(request) { [weak self, weak line] result in
            let box = Unchecked(result)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let line, self.line === line else { return }
                    switch box.value {
                    case .success(let data): self.receive(data)
                    case .failure(let error): self.lost(error)
                    }
                }
            }
        }
        var words = instructions
        if let last { words += "\n\nBefore this, the person asked: “\(last.asked)”. You answered: “\(last.answered)”." }
        line.send(Self.text([
            "type": "session.update",
            "session": [
                "type": "realtime",
                "model": model.rawValue,
                "output_modalities": ["text"],
                "reasoning": ["effort": "low"],
                "instructions": words,
                "tools": [[
                    "type": "function", "name": "desktop",
                    "description": "Look at the screen and act on it.", "parameters": tool,
                ] as JSON],
                // Avela itself knows when a clause is over, from the words on this Mac.
                "audio": ["input": ["format": ["type": "audio/pcm", "rate": 24000] as JSON, "turn_detection": NSNull()] as JSON],
            ] as JSON,
        ]))
    }
    func close() {
        if let run { settle(run, .failure(CancellationError())) }
        hangUp()
        sound = Data()
        heardSound = false
    }
    private func hangUp() {
        sleep?.cancel()
        line?.close()
        line = nil
        ready = false
        waiting = []
        images = []
        heardSound = false
    }
    /// Hangs up after a while of quiet.
    private func rest() {
        sleep?.cancel()
        sleep = Task { [weak self] in
            try? await Task.sleep(for: Self.quiet)
            guard !Task.isCancelled, let self else { return }
            if run == nil { hangUp() } else { rest() }
        }
    }
    private func lost(_ error: Error) {
        let trouble = error as? Trouble ?? Trouble("Live lost its connection. Try again.")
        let old = run
        hangUp()
        if let old { settle(old, .failure(trouble)) }
    }
    nonisolated static func refusal(_ status: Int) -> Trouble {
        switch status {
        case 401: Trouble("OpenAI didn’t accept your API key. Check it in Avela’s settings.")
        case 403: Trouble("Your OpenAI key can’t use Live. Check its permissions.")
        case 429: Trouble("Your OpenAI key has reached its limit or has no credit left.")
        case 500...: Trouble("Live is having trouble right now. Try again in a moment.")
        default: Trouble("OpenAI refused the connection.")
        }
    }
    private func send(_ message: JSON) {
        let text = Self.text(message)
        if ready { line?.send(text) } else { waiting.append(text) }
    }
    private static func text(_ message: JSON) -> String {
        (try? JSONSerialization.data(withJSONObject: message)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: Asking

    /// 24 kHz mono, 16 bits.
    func hear(_ piece: Data) {
        if ready {
            heardSound = true
            line?.send(Self.text(["type": "input_audio_buffer.append", "audio": piece.base64EncodedString()]))
        } else {
            sound.append(piece)
            // While nobody speaks, the last second and a half is enough.
            let most = line == nil ? 72_000 : 720_000
            if sound.count > most { sound = Data(sound.suffix(most)) }
        }
    }
    /// What was heard so far wasn't a request.
    func forget() {
        sound = Data()
        guard ready, heardSound else { return }
        heardSound = false
        send(["type": "input_audio_buffer.clear"])
    }

    /// Runs one request. With `spoken` the model listens to the sound itself, and
    /// `text` is only for the record.
    func ask(_ text: String, spoken: Bool, more: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
        if let run { settle(run, .failure(CancellationError())) }
        guard mayGoOn() else { throw OverLimit() }
        try wake()
        count += 1
        let next = Run(count, act, said)
        run = next
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { finish in
                next.finish = finish
                if spoken {
                    flush()
                    send(["type": "input_audio_buffer.commit"])
                    heardSound = false
                }
                var parts: [JSON] = []
                if let shot { parts.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + shot.jpeg.base64EncodedString()]) }
                let words = (spoken ? "" : text) + more
                if !words.isEmpty { parts.append(["type": "input_text", "text": words]) }
                if !parts.isEmpty { item(parts, image: shot != nil) }
                last = (text, "")
                respond(next)
                watch(next)
            }
        } onCancel: {
            Task { @MainActor in self.settle(next, .failure(CancellationError())) }
        }
    }
    /// Passes on the sound that came while the line was opening.
    private func flush() {
        guard !sound.isEmpty else { return }
        send(["type": "input_audio_buffer.append", "audio": sound.base64EncodedString()])
        sound = Data()
        heardSound = true
    }
    /// Every image counts again with every answer, so only the last two stay.
    private func item(_ parts: [JSON], image: Bool) {
        count += 1
        let id = "avela_\(count)"
        send(["type": "conversation.item.create", "item": ["id": id, "type": "message", "role": "user", "content": parts] as JSON])
        guard image else { return }
        images.append(id)
        while images.count > 2 { send(["type": "conversation.item.delete", "item_id": images.removeFirst()]) }
    }
    private func respond(_ run: Run) {
        run.response = nil
        run.reply = ""
        run.heard = .now
        send(["type": "response.create", "response": ["metadata": ["run": String(run.number)]] as JSON])
    }
    private func watch(_ run: Run) {
        Task { [weak self, weak run] in
            // A line can go dead without saying so, at any point.
            while let now = run, now.finish != nil, let patience = self?.patience {
                if !now.acting, now.heard.duration(to: .now) > patience {
                    self?.lost(Trouble("Live is taking too long to answer. Try again."))
                    return
                }
                try? await Task.sleep(for: min(.seconds(1), patience / 4))
            }
        }
    }
    private func settle(_ run: Run, _ result: Result<String, Error>) {
        guard let finish = run.finish else { return }
        run.finish = nil
        run.work?.cancel()
        if self.run === run { self.run = nil }
        if case .failure = result {
            if run.response != nil || run.rounds == 0 { send(["type": "response.cancel"]) }
            for call in run.open { answer(call, "Stopped. The person went on talking or stopped it. It may be partly done, so look first.") }
        }
        run.open = []
        rest()
        finish.resume(with: result)
    }
    private func answer(_ call: String, _ note: String) {
        send(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": call, "output": note] as JSON])
    }

    // MARK: Hearing back

    private func receive(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? JSON else { return }
        run?.heard = .now
        switch event["type"] as? String {
        case "session.updated":
            guard !ready else { return }
            ready = true
            // Sound comes first, then what was waiting for it.
            let queue = waiting
            waiting = []
            if !sound.isEmpty, !queue.contains(where: { $0.contains("input_audio_buffer.append") }) { flush() }
            queue.forEach { line?.send($0) }
        case "response.created":
            guard let response = event["response"] as? JSON, let run,
                  (response["metadata"] as? JSON)?["run"] as? String == String(run.number)
            else { return }
            run.response = response["id"] as? String
        case "response.output_text.delta":
            guard let run, run.response != nil, event["response_id"] as? String == run.response, let piece = event["delta"] as? String else { return }
            run.reply += piece
            run.said(run.reply)
        case "response.done":
            guard let response = event["response"] as? JSON else { return }
            spent(Self.cost(response["usage"] as? JSON ?? [:], model))
            guard let run, (response["metadata"] as? JSON)?["run"] as? String == String(run.number) else { return }
            done(run, response)
        case "error":
            let error = event["error"] as? JSON ?? [:], code = error["code"] as? String ?? ""
            // Both only mean that we were late, or that there was nothing to do.
            if ["response_cancel_not_active", "input_audio_buffer_commit_empty", "item_delete_invalid_item_id"].contains(code) { return }
            guard let run else { return }
            settle(run, .failure(code.contains("quota") || code.contains("limit") ? Self.refusal(429) : Trouble("Live couldn’t answer. Try again.")))
        default: break
        }
    }
    private func done(_ run: Run, _ response: JSON) {
        run.response = nil
        guard response["status"] as? String == "completed" else {
            if response["status"] as? String == "cancelled" { return }
            let error = (response["status_details"] as? JSON)?["error"] as? JSON
            let code = error?["code"] as? String ?? ""
            return settle(run, .failure(code.contains("quota") || code.contains("limit") ? Self.refusal(429) : Trouble("Live couldn’t answer. Try again.")))
        }
        let calls = (response["output"] as? [JSON] ?? []).filter { $0["type"] as? String == "function_call" }
        guard !calls.isEmpty else {
            last?.answered = run.reply
            return settle(run, .success(run.reply))
        }
        run.rounds += 1
        guard run.rounds <= Self.maxRounds else { return settle(run, .failure(Trouble(Mind.Words.rounds))) }
        run.open = Set(calls.compactMap { $0["call_id"] as? String })
        guard mayGoOn() else { return settle(run, .failure(OverLimit())) }
        run.acting = true
        run.work = Task { await act(run, calls) }
    }
    private func act(_ run: Run, _ calls: [JSON]) async {
        var shot: Shot?
        for (i, call) in calls.enumerated() {
            guard let id = call["call_id"] as? String else { continue }
            var note = "Not done. Make one call at a time and look at the new picture first."
            if i == 0 {
                do {
                    let result = try await run.act(call["arguments"] as? String ?? "{}")
                    (note, shot) = (result.note, result.shot)
                    run.mistakes = 0
                } catch is CancellationError {
                    return settle(run, .failure(CancellationError()))
                } catch {
                    run.mistakes += 1
                    note = error.localizedDescription
                    if run.mistakes > Mind.maxCorrections { return settle(run, .failure(Trouble(note))) }
                }
            }
            guard run.finish != nil else { return }
            run.open.remove(id)
            answer(id, note)
        }
        guard run.finish != nil else { return }
        run.acting = false
        if let shot { item([["type": "input_image", "image_url": "data:image/jpeg;base64," + shot.jpeg.base64EncodedString()]], image: true) }
        respond(run)
    }

    // MARK: Money

    nonisolated static func cost(_ usage: JSON, _ model: Model) -> Double {
        func number(_ from: JSON?, _ key: String) -> Double { (from?[key] as? NSNumber)?.doubleValue ?? 0 }
        let into = usage["input_token_details"] as? JSON, cached = into?["cached_tokens_details"] as? JSON
        let price = model.price
        func part(_ key: String, _ full: Double, _ less: Double) -> Double {
            let all = number(into, key), old = min(all, number(cached, key))
            return (all - old) * full + old * less
        }
        let sum = part("text_tokens", price.text, price.cachedText) + part("audio_tokens", price.audio, price.cachedAudio)
            + part("image_tokens", price.image, price.cachedImage) + number(usage, "output_tokens") * price.out
        return sum / 1_000_000
    }
}

/// What Live has cost this month, and where it stops.
@MainActor
enum Budget {
    private static let store = UserDefaults.standard
    private static var month: String { Date.now.formatted(.iso8601.year().month()) }
    static var limit: Double {
        get { store.object(forKey: "liveLimit") as? Double ?? 5 }
        set { store.set(newValue, forKey: "liveLimit") }
    }
    static var spent: Double { store.string(forKey: "liveMonth") == month ? store.double(forKey: "liveSpent") : 0 }
    static func add(_ dollars: Double) {
        let sum = spent + dollars
        store.set(month, forKey: "liveMonth")
        store.set(sum, forKey: "liveSpent")
    }
    static var left: Bool { spent < limit }
}

/// Keeps the key in the login keychain, readable by Avela only.
struct LiveKey {
    /// The one for Live.
    static let live = LiveKey(account: "openai")
    let account: String
    private var place: [CFString: Any] { [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "com.avela.app", kSecAttrAccount: account,
    ] }
    func read() -> String? {
        var result: CFTypeRef?
        var query = place
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func save(_ key: String) -> Bool {
        SecItemDelete(place as CFDictionary)
        guard !key.isEmpty else { return true }
        var item = place
        item[kSecValueData] = Data(key.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    var exists: Bool {
        var query = place
        query[kSecReturnAttributes] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}
