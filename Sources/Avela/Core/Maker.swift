import Foundation

/// What Avela asks for its next step.
@MainActor
protocol Thinker: AnyObject {
    typealias Act = @Sendable (Any) async throws -> (note: String, shot: Shot?)
    var models: [(id: String, name: String)] { get }
    var model: String? { get set }
    var fast: Bool { get set }
    /// Whether a request that is dropped again still costs something.
    var charges: Bool { get }
    func warm() async throws
    func ask(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String
    func close()
}
extension Mind: Thinker {
    var charges: Bool { false }
}

/// Whose AI the person chose.
enum Maker: String, CaseIterable, Sendable {
    case chatGPT, claudeCode, claude, gemini, openAI, grok, openRouter, local, other

    static var chosen: Maker {
        get { UserDefaults.standard.string(forKey: "maker").flatMap(Maker.init) ?? .chatGPT }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "maker") }
    }
    var name: String {
        switch self {
        case .chatGPT: "ChatGPT plan"
        case .claudeCode: "Claude Code"
        case .claude: "Claude API"
        case .gemini: "Gemini"
        case .openAI: "OpenAI API"
        case .grok: "Grok"
        case .openRouter: "OpenRouter"
        case .local: "On this Mac"
        case .other: "Another service"
        }
    }
    /// What it takes, in a few words.
    var takes: String? {
        switch self {
        case .chatGPT: "No key needed"
        case .claudeCode: "Uses your Claude subscription"
        case .local: "Pictures stay on this Mac"
        case .other: nil
        default: "Billed to your API key"
        }
    }
    /// The model that did best in our own tests, for speed and for hitting the right spot.
    var recommended: String? {
        switch self {
        case .chatGPT: Mind.recommended
        case .claudeCode, .claude: "claude-sonnet-5-6"
        default: nil
        }
    }
    /// Claude has a language of its own. The others all speak the same one.
    var isClaude: Bool { self == .claude }
    /// Where the person can change it, this is only what stands there at first.
    var address: String {
        switch self {
        case .chatGPT, .claudeCode, .other: ""
        case .claude: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openAI: "https://api.openai.com/v1"
        case .grok: "https://api.x.ai/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .local: "http://localhost:11434/v1"
        }
    }
    var hasOwnAddress: Bool { self == .local || self == .other }
    var needsKey: Bool { ![.chatGPT, .claudeCode, .local, .other].contains(self) }
    var keys: URL? {
        switch self {
        case .chatGPT, .claudeCode, .local, .other: nil
        case .claude: URL(string: "https://platform.claude.com/settings/keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .grok: URL(string: "https://console.x.ai")
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")
        }
    }

    // MARK: What the person set

    var savedAddress: String {
        get { (hasOwnAddress ? UserDefaults.standard.string(forKey: "address." + rawValue) : nil) ?? address }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "address." + rawValue) }
    }
    var savedModel: String? {
        get { UserDefaults.standard.string(forKey: self == .chatGPT ? "model" : "model." + rawValue) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: self == .chatGPT ? "model" : "model." + rawValue) }
    }
    var key: LiveKey { LiveKey(account: "ai." + rawValue) }
    var isSetUp: Bool {
        switch self {
        case .chatGPT: true
        case .claudeCode: UserDefaults.standard.bool(forKey: "claudeCode")
        case .local, .other: UserDefaults.standard.string(forKey: "address." + rawValue) != nil
        default: key.exists
        }
    }
    /// A key only travels encrypted, except to a server on the person's own network.
    static func url(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let host = url.host()?.lowercased(), url.user() == nil, url.query() == nil else { return nil }
        let near = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".local")
        return url.scheme == "https" || url.scheme == "http" && near ? url : nil
    }

    /// Only models that can see and use a tool are any help, as far as the list says.
    func usable(_ list: [JSON]) -> [(id: String, name: String)] {
        let sorted = list.sorted { ($0["created"] as? Double ?? 0) > ($1["created"] as? Double ?? 0) }
        return sorted.compactMap { entry in
            guard var id = entry["id"] as? String else { return nil }
            if id.hasPrefix("models/") { id = String(id.dropFirst(7)) }
            let has = { (words: [String]) in words.contains { id.lowercased().contains($0) } }
            if has(["embed", "whisper", "tts", "audio", "realtime", "transcribe", "moderation", "dall-e", "sora", "imagen", "veo", "-live", "-image", "image-", "search-"]) { return nil }
            // With OpenAI, “instruct” is an old model for text. Elsewhere it is part of many names.
            if self == .openAI, !id.hasPrefix("gpt-") && id.wholeMatch(of: #/o\d.*/#) == nil || has(["instruct"]) && self == .openAI { return nil }
            if self == .gemini, !id.hasPrefix("gemini-") { return nil }
            if let kinds = (entry["architecture"] as? JSON)?["input_modalities"] as? [String], !kinds.contains("image") { return nil }
            if let can = entry["supported_parameters"] as? [String], !can.contains("tools") { return nil }
            if let sees = ((entry["capabilities"] as? JSON)?["image_input"] as? JSON)?["supported"] as? Bool, !sees { return nil }
            return (id, entry["display_name"] as? String ?? entry["name"] as? String ?? id)
        }
    }
}
