import Foundation

/// Any AI that is reached over the web with a key, or that runs on this Mac. Two
/// languages cover them: Claude's, and the one that nearly everyone else speaks.
@MainActor
final class Keyed: Thinker {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let maker: Maker
    private(set) var models: [(id: String, name: String)] = []
    var model: String?
    var fast = false
    /// On this Mac it costs no money, but the next answer has to wait for it.
    var charges: Bool { true }

    private let base: URL?
    private let key: () -> String?
    private let instructions: String
    private let tool: JSON
    private let send: Send
    /// What was said so far. It only ever grows, because what an AI has thought is
    /// only valid in the very conversation it belongs to, and because that is cheaper.
    private var talk: [JSON] = []
    private var asked = 0, pictures = 0
    /// Goes into the next request when the conversation begins anew.
    private var last: (asked: String, answered: String)?
    /// Which models can be told to think less.
    private var brief: Set<String> = []
    private var number = 0

    static let maxPictures = 24
    private static let patience = 120.0

    init(
        _ maker: Maker, instructions: String, tool: JSON, address: String? = nil, key: (() -> String?)? = nil,
        send: @escaping Send = { try await URLSession.shared.data(for: $0) }
    ) {
        (self.maker, self.instructions, self.tool, self.send) = (maker, instructions, tool, send)
        base = Maker.url(address ?? maker.savedAddress)
        self.key = key ?? { maker.key.read() }
        model = maker.savedModel
    }

    // MARK: Connecting

    func warm() async throws {
        guard models.isEmpty else { return }
        let list = try await call("models" + (maker.isClaude ? "?limit=100" : ""), nil)["data"] as? [JSON] ?? []
        models = maker.usable(list)
        brief = Set(list.compactMap { entry in
            let effort = (entry["capabilities"] as? JSON)?["effort"] as? JSON
            return effort?["supported"] as? Bool == true ? entry["id"] as? String : nil
        })
        if model == nil || !models.contains(where: { $0.id == model }) {
            model = models.first { $0.id == maker.recommended }?.id ?? models.first?.id
        }
        guard model != nil else { throw Trouble("\(maker.name) has no model that can see your screen.") }
    }
    func close() { (talk, asked, pictures, last) = ([], 0, 0, nil) }

    // The conversation can include many pictures. Encode its snapshot off the main thread.
    @concurrent private static func encode(_ body: Unchecked<JSON>) async throws -> Data {
        try JSONSerialization.data(withJSONObject: body.value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func call(_ path: String, _ body: JSON?) async throws -> JSON {
        guard let base, let url = URL(string: base.absoluteString + "/" + path) else { throw Trouble("Enter the address of \(maker.name) in Avela’s settings.") }
        let key = key() ?? ""
        if maker.needsKey, key.isEmpty { throw Trouble("Add your \(maker.name) key in Avela’s settings.") }
        var request = URLRequest(url: url, timeoutInterval: body == nil ? 20 : Self.patience)
        if !key.isEmpty { request.setValue(maker.isClaude ? key : "Bearer " + key, forHTTPHeaderField: maker.isClaude ? "x-api-key" : "Authorization") }
        if maker.isClaude { request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // Sorted, so that the same words are the same bytes and count as seen before.
            request.httpBody = try await Self.encode(Unchecked(body))
            try Task.checkCancellation()
        }
        for again in [true, false] {
            let (data, answer): (Data, URLResponse)
            do { (data, answer) = try await send(request) } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                throw Self.trouble(error, maker)
            }
            let status = (answer as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON
            if status == 200, let json { return json }
            // Busy for a moment. Nothing was done yet, so asking again is safe.
            if again, [500, 502, 503, 529].contains(status) {
                try await Task.sleep(for: .milliseconds(800))
                continue
            }
            throw Self.trouble(status, json, maker)
        }
        throw Trouble("\(maker.name) couldn’t answer. Try again.")
    }

    // MARK: Asking

    func ask(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
        number += 1
        let mine = number
        try await warm()
        guard let model else { throw Trouble("Choose a model in Avela’s settings.") }
        if asked >= Mind.maxTurns || pictures >= Self.maxPictures { (talk, asked, pictures) = ([], 0, 0) }
        let request = text
        var text = text
        if talk.isEmpty, !text.contains(Recent.heading), let last { text = "Before this, the person asked: “\(last.asked)”. Your last words were: “\(last.answered)”.\n\nNow they ask: \(text)" }
        // Joined to the rest only once it has ended well, so that no call is left without its result.
        var talk = talk + [["role": "user", "content": (shot.map { [picture($0)] } ?? []) + [words(text)]] as JSON]
        var seen = shot?.jpeg, count = pictures + (shot == nil ? 0 : 1), mistakes = 0, reply = ""
        do {
            while true {
                try Task.checkCancellation()
                let turn = try await think(talk, model)
                try Task.checkCancellation()
                talk.append(turn.message)
                // Words along with an action aren't the answer. The last ones are, even if there are none.
                reply = turn.text
                guard !turn.calls.isEmpty else {
                    if !reply.isEmpty { said(reply) }
                    break
                }
                var results: [(id: String, note: String, failed: Bool)] = [], new: Shot?
                for (i, call) in turn.calls.enumerated() {
                    guard i == 0 else {
                        results.append((call.id, "Nothing ran. Make one call at a time and wait for its result.", true))
                        continue
                    }
                    guard call.name == Mind.toolName else {
                        mistakes += 1
                        if mistakes > Mind.maxCorrections { throw Trouble("Only \(Mind.toolName) is available.") }
                        results.append((call.id, "Only \(Mind.toolName) is available.", true))
                        continue
                    }
                    do {
                        var (note, shot) = try await act(call.arguments)
                        mistakes = 0
                        if note.isEmpty { note = "Done." }
                        if let shot, shot.retry == .none, shot.jpeg == seen { note += "\nThe screen is exactly the same as in the last picture." } else { new = shot }
                        results.append((call.id, note, false))
                    } catch let checkpoint as Checkpoint {
                        throw checkpoint
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        mistakes += 1
                        if mistakes > Mind.maxCorrections { throw error }
                        results.append((call.id, error.localizedDescription, true))
                    }
                }
                if let new { (seen, count) = (new.jpeg, count + 1) }
                talk += answers(results, new)
            }
        } catch {
            // What was done can't be taken back, so the next request has to know of it.
            if mine == number { (self.talk, asked, pictures, last) = ([], 0, 0, (request, reply.isEmpty ? "(stopped)" : reply)) }
            if mine == number, error is Checkpoint { last = nil }
            throw error
        }
        if mine == number { (self.talk, asked, pictures, last) = (talk, asked + 1, count, (request, reply)) }
        return reply
    }

    // MARK: Both languages

    private struct Turn {
        var text = ""
        /// Goes back exactly as it came.
        var message: JSON
        var calls: [(id: String, name: String, arguments: Any)] = []
    }
    private func words(_ text: String) -> JSON { ["type": "text", "text": text] }
    private func picture(_ shot: Shot) -> JSON {
        let data = shot.jpeg.base64EncodedString()
        return maker.isClaude
            ? ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]]
            : ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + data]]
    }
    private func answers(_ results: [(id: String, note: String, failed: Bool)], _ shot: Shot?) -> [JSON] {
        if maker.isClaude {
            return [["role": "user", "content": results.enumerated().map { i, result in
                ["type": "tool_result", "tool_use_id": result.id, "is_error": result.failed,
                 "content": [words(result.note)] + (i == 0 ? shot.map { [picture($0)] } ?? [] : [])] as JSON
            }]]
        }
        // Their results hold only words. The picture follows on its own.
        return results.map { ["role": "tool", "tool_call_id": $0.id, "content": $0.note] }
            + (shot.map { [["role": "user", "content": [words("The screen now:"), picture($0)]]] } ?? [])
    }
    private func think(_ talk: [JSON], _ model: String) async throws -> Turn {
        let about = tool["description"] as? String ?? "Look at the screen and act on it."
        return maker.isClaude ? try await claude(talk, model, about) : try await open(talk, model, about)
    }
    private func claude(_ talk: [JSON], _ model: String, _ about: String) async throws -> Turn {
        var body: JSON = [
            "model": model, "max_tokens": 16000, "system": instructions, "messages": talk,
            "tools": [["name": Mind.toolName, "description": about, "input_schema": tool] as JSON],
            "tool_choice": ["type": "auto", "disable_parallel_tool_use": true] as JSON,
            // What was sent before costs a tenth.
            "cache_control": ["type": "ephemeral"],
        ]
        if brief.contains(model) { body["output_config"] = ["effort": "low"] }
        let answer = try await call("messages", body), parts = answer["content"] as? [JSON] ?? []
        var turn = Turn(message: ["role": "assistant", "content": parts])
        turn.text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        switch answer["stop_reason"] as? String {
        case "tool_use":
            turn.calls = parts.compactMap { part in
                guard part["type"] as? String == "tool_use", let id = part["id"] as? String else { return nil }
                return (id, part["name"] as? String ?? "", part["input"] ?? JSON())
            }
        case "refusal": throw Trouble("Claude won’t help with that request.")
        case "max_tokens", "model_context_window_exceeded": throw Trouble(Mind.Words.long)
        default:
            // An empty message can't be sent back.
            if parts.isEmpty { turn.message["content"] = [words("(nothing to say)")] }
        }
        return turn
    }
    private func open(_ talk: [JSON], _ model: String, _ about: String) async throws -> Turn {
        let answer = try await call("chat/completions", [
            "model": model, "messages": [["role": "system", "content": instructions] as JSON] + talk,
            "tools": [["type": "function", "function": ["name": Mind.toolName, "description": about, "parameters": tool] as JSON] as JSON],
        ])
        guard let choice = (answer["choices"] as? [JSON])?.first, var message = choice["message"] as? JSON else { throw Self.trouble(200, answer, maker) }
        if message["role"] == nil { message["role"] = "assistant" }
        let calls = message["tool_calls"] as? [JSON] ?? []
        // Some leave it out when there is a call, and then don't take it back like that.
        if calls.isEmpty, message["content"] == nil || message["content"] is NSNull { message["content"] = "" }
        var turn = Turn(message: message)
        turn.text = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice["finish_reason"] as? String {
        case "length": throw Trouble(Mind.Words.long)
        case "content_filter": throw Trouble("\(maker.name) won’t help with that request.")
        default: break
        }
        turn.calls = calls.map { call in
            let function = call["function"] as? JSON
            return (call["id"] as? String ?? "", function?["name"] as? String ?? "", function?["arguments"] ?? "{}")
        }
        return turn
    }

    // MARK: Wording

    nonisolated static func trouble(_ error: Error, _ maker: Maker) -> Trouble {
        switch (error as? URLError)?.code {
        case .timedOut: Trouble("\(maker.name) is taking too long to answer. Try again.")
        case .cannotConnectToHost where maker == .local: Trouble("No AI is running at that address on this Mac. Open Ollama or LM Studio, then try again.")
        default: Trouble("Can’t reach \(maker.name). Check your internet connection, then try again.")
        }
    }
    nonisolated static func trouble(_ status: Int, _ answer: JSON?, _ maker: Maker) -> Trouble {
        let error = answer?["error"] as? JSON, why = (error?["message"] as? String ?? answer?["error"] as? String ?? "").lowercased()
        let name = maker.name
        if status == 401 || status == 403 || why.contains("api key") { return Trouble("\(name) didn’t accept your key. Check it in Avela’s settings.") }
        if status == 402 || why.contains("credit") || why.contains("billing") || why.contains("quota") { return Trouble("Your \(name) account has no credit left, or reached its limit.") }
        if status == 429 { return Trouble("\(name) is getting too many requests from you. Wait a moment, then try again.") }
        if why.contains("context") || why.contains("too long") || status == 413 { return Trouble(Mind.Words.long) }
        if why.contains("image") || why.contains("vision") || why.contains("tool") { return Trouble("That model can’t see your screen or can’t click. Choose another one in Avela’s settings.") }
        if status == 404 { return Trouble("\(name) doesn’t have that model. Choose another one in Avela’s settings.") }
        if status >= 500 { return Trouble("\(name) is having trouble right now. Try again in a moment.") }
        return Trouble("\(name) couldn’t answer. Try again, or choose another model in Avela’s settings.")
    }
}
