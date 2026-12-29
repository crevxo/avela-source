import SwiftUI

/// Where the person adds the key or the address of the AI they chose.
struct MakerSetup: View {
    let maker: Maker
    /// Says whether it can be used now.
    let done: (Bool) -> Void
    @State private var key = ""
    @State private var address = ""
    @State private var problem = ""
    @State private var trying: Task<Void, Never>?
    private let saved: Bool

    init(_ maker: Maker, done: @escaping (Bool) -> Void) {
        (self.maker, self.done) = (maker, done)
        saved = maker.key.exists
        _address = State(initialValue: maker.savedAddress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(maker.name).font(.system(size: 24, weight: .bold))
            Text(about).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            if maker.hasOwnAddress {
                TextField("Address", text: $address, prompt: Text("https://example.com/v1")).textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if maker != .local {
                SecureField(saved ? "Key saved. Paste another to replace it" : maker.needsKey ? "API key" : "API key, if it needs one", text: $key)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let page = maker.keys { Link("Get a key", destination: page) }
                Spacer()
                Button(trying == nil ? "Connect" : "Connecting…", action: connect)
                    .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                    .disabled(trying != nil || maker.needsKey && !saved && clean.isEmpty || maker.hasOwnAddress && address.isEmpty)
            }
            .padding(.top, 10)
        }
        .windowMargins()
        .onDisappear { trying?.cancel() }
    }
    private var clean: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var about: String {
        switch maker {
        case .local: "Works with Ollama and LM Studio. Pictures of your screen stay on this Mac. Choose a model that can see images and use tools."
        case .other: "Any service that works with the OpenAI chat API. Pictures of your screen go there while Avela works."
        case .claude: "Claude needs an API key, which is billed separately from a Claude subscription. Anthropic doesn’t let other apps use your subscription. Your ChatGPT plan is easier to set up, because it needs no key.\n\nPictures of your screen go to Anthropic while Avela works."
        default: "\(maker.name) charges your API key. Your ChatGPT plan is easier to set up, because it needs no key.\n\nPictures of your screen go to \(maker.name) while Avela works."
        }
    }
    /// Only kept once it works, so a wrong key never replaces a good one.
    private func connect() {
        problem = ""
        guard let url = Maker.url(maker.hasOwnAddress ? address : maker.address) else { return problem = "Use an https address, or http for this Mac or your own network." }
        let clean = clean, maker = maker
        trying = Task {
            defer { trying = nil }
            do {
                try await Keyed(maker, instructions: "", tool: [:], address: url.absoluteString, key: { clean.isEmpty ? maker.key.read() : clean }).warm()
                if Task.isCancelled { return }
                if !clean.isEmpty, !maker.key.save(clean) { return problem = "The key couldn’t be saved in your keychain." }
                if maker.hasOwnAddress { maker.savedAddress = url.absoluteString }
                key = ""
                done(true)
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}
