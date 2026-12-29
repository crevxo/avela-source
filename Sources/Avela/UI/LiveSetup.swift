import SwiftUI

/// Where the person pastes their own key.
struct LiveSetup: View {
    /// Says whether there is a new key.
    let done: (Bool) -> Void
    private let saved = LiveKey.live.exists
    @State private var key = ""
    @State private var problem = ""
    @State private var limit = Budget.limit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Live").font(.system(size: 24, weight: .bold))
            Text("Optional. Avela works without it. Live reacts while you’re still talking, and OpenAI charges your API key for it, even if you have a ChatGPT plan. While you use it, your voice and pictures of your screen go to OpenAI.")
                .foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            SecureField(saved ? "Key saved. Paste another to replace it" : "OpenAI API key", text: $key).textFieldStyle(.roundedBorder).controlSize(.large)
            HStack {
                Text("Stop at")
                Picker("", selection: $limit) {
                    ForEach([2.0, 5, 10, 20], id: \.self) { Text("$\(Int($0)) a month").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            HStack {
                Link("Get a key", destination: URL(string: "https://platform.openai.com/api-keys")!)
                Spacer()
                Button(saved && key.isEmpty ? "Save" : "Turn On") {
                    let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if saved, clean.isEmpty {
                        Budget.limit = limit
                        return done(false)
                    }
                    guard clean.hasPrefix("sk-") else { return problem = "That doesn’t look like an OpenAI key. It starts with sk-." }
                    guard LiveKey.live.save(clean) else { return problem = "The key couldn’t be saved in your keychain." }
                    Budget.limit = limit
                    key = ""
                    done(true)
                }
                .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                .disabled(key.isEmpty && !saved)
            }
            .padding(.top, 10)
        }
        .windowMargins()
    }
}
