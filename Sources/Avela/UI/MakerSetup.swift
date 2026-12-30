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
    /// The person knows what Anthropic says about it.
    @State private var accepts = false
    @State private var command: String?

    init(_ maker: Maker, done: @escaping (Bool) -> Void) {
        (self.maker, self.done) = (maker, done)
        saved = maker.key.exists
        _address = State(initialValue: maker.savedAddress)
    }

    var body: some View {
        if maker == .claudeCode && maker.isSetUp {
            ClaudeAccountView(done: done)
        } else {
            setup
        }
    }
    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(maker.name).font(.system(size: 24, weight: .bold))
            Text(about).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            if maker.hasOwnAddress {
                TextField("Address", text: $address, prompt: Text("https://example.com/v1")).textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if maker != .local, maker != .claudeCode {
                SecureField(saved && sameAddress ? "Key saved. Paste another to replace it" : maker.needsKey ? "API key" : "API key, if it needs one", text: $key)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if maker == .claudeCode {
                Toggle("I understand, and want to use my subscription here", isOn: $accepts).toggleStyle(.checkbox)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let command {
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .buttonStyle(.bordered)
            }
            HStack {
                if let page = maker.keys { Link("Get a key", destination: page) }
                Spacer()
                Button(trying == nil ? "Connect" : "Connecting…", action: connect)
                    .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                    .disabled(trying != nil || maker == .claudeCode && !accepts || maker.needsKey && !saved && clean.isEmpty || maker.hasOwnAddress && address.isEmpty)
            }
            .padding(.top, 10)
        }
        .windowMargins()
        .onDisappear { trying?.cancel() }
    }
    private var clean: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A key belongs to one server and is never sent to another.
    private var sameAddress: Bool { !maker.hasOwnAddress || Maker.url(address) == Maker.url(maker.savedAddress) }
    private var about: String {
        switch maker {
        case .claudeCode: "Uses your Claude subscription through Claude Code, without an API key.\n\nAnthropic says other apps should use an API key, not your subscription. It could limit your account for this. To be safe, choose Claude API instead.\n\nPictures of your screen go to Anthropic while Avela works."
        case .local: "Works with Ollama and LM Studio. Pictures of your screen stay on this Mac. Choose a model that can see images and use tools."
        case .other: "Any service that works with the OpenAI chat API. Pictures of your screen go there while Avela works."
        case .claude: "The Claude API needs a key, and is billed separately from a Claude subscription. Your ChatGPT plan is easier to set up, because it needs no key.\n\nPictures of your screen go to Anthropic while Avela works."
        default: "\(maker.name) charges your API key. Your ChatGPT plan is easier to set up, because it needs no key.\n\nPictures of your screen go to \(maker.name) while Avela works."
        }
    }
    /// Only kept once it works, so a wrong key never replaces a good one.
    private func connect() {
        (problem, command) = ("", nil)
        if maker == .claudeCode {
            trying = Task {
                defer { trying = nil }
                do {
                    guard try await ClaudeCode.isSignedIn() else {
                        command = ClaudeCode.signInCommand
                        return problem = "Claude Code isn’t signed in. Copy this command, run it in Terminal, then click Connect again."
                    }
                    UserDefaults.standard.set(true, forKey: "claudeCode")
                    done(true)
                } catch is CancellationError {} catch { problem = error.localizedDescription }
            }
            return
        }
        guard let url = Maker.url(maker.hasOwnAddress ? address : maker.address) else { return problem = "Use an https address, or http for this Mac or your own network." }
        let clean = clean, maker = maker, old = sameAddress
        trying = Task {
            defer { trying = nil }
            do {
                try await Keyed(maker, instructions: "", tool: [:], address: url.absoluteString, key: { !clean.isEmpty ? clean : old ? maker.key.read() : nil }).warm()
                if Task.isCancelled { return }
                if !clean.isEmpty || !old, !maker.key.save(clean) { return problem = "The key couldn’t be saved in your keychain." }
                if maker.hasOwnAddress { maker.savedAddress = url.absoluteString }
                key = ""
                done(true)
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}

/// Claude Code owns the login. Avela only displays the account it reports.
private struct ClaudeAccountView: View {
    let done: (Bool) -> Void
    @State private var current: ClaudeCode.Account?
    @State private var signingIn = false
    @State private var problem = ""
    @State private var operation: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Claude Code account").font(.system(size: 24, weight: .bold))
            if let current {
                Text(current.active ? (current.email ?? "Signed in to Claude") : "Not signed in to a Claude subscription")
                    .font(.headline).textSelection(.enabled)
            } else if problem.isEmpty {
                Text("Checking your account…")
            }
            Text(signingIn ? "Finish signing in with Claude in your browser. Avela will check the account when you’re done." : "This changes the account Claude Code uses on this Mac, including in Terminal. Choose another account in your browser.")
                .fixedSize(horizontal: false, vertical: true)
            if !problem.isEmpty {
                Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Copy Terminal Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ClaudeCode.signInCommand, forType: .string)
                }
            }
            HStack {
                Button(signingIn ? "Cancel" : "Done") { operation?.cancel(); done(false) }
                Spacer()
                Button("Refresh") { check(login: false) }.disabled(operation != nil)
                Button(signingIn ? "Signing In…" : current?.active == true ? "Switch Account…" : "Sign In…") {
                    check(login: true)
                }.buttonStyle(.glassProminent).tint(Mark.hue).disabled(operation != nil)
            }
        }
        .windowMargins()
        .onAppear { check(login: false) }
        .onDisappear { operation?.cancel() }
    }

    private func check(login: Bool) {
        guard operation == nil else { return }
        problem = ""
        signingIn = login
        operation = Task { @MainActor in
            defer { operation = nil; signingIn = false }
            do {
                let next = login ? try await ClaudeCode.signIn() : try await ClaudeCode.account()
                try Task.checkCancellation()
                let old = current
                current = next
                // The first time nobody knows which account the running one has.
                if old != next { ClaudeCode.accountChanged() }
                if let old, next.changed(from: old) {
                    done(true)
                } else if login {
                    if !next.active { problem = "Claude Code hasn’t signed in yet." }
                    else if old?.email != nil { problem = "Claude returned the same account. Choose a different account in your browser." }
                    else { done(true) }
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
