import SwiftUI

/// What Avela needs before it can help. Rows turn green by themselves.
struct Setup: View {
    let shortcut: String
    let done: () -> Void
    @State private var mic = Ears.allowed
    @State private var screen = Eyes.allowed
    @State private var hands = Hands.allowed
    /// macOS often tells a running app nothing about this one until it opens again.
    @State private var askedForScreen = false
    private let look = Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Mark().fill(.white).frame(width: 34, height: 34)
            Text("Let Avela help").font(.system(size: 26, weight: .bold)).padding(.top, 14)
            Text("macOS asks for each of these once.")
                .foregroundStyle(.white.opacity(0.75)).padding(.top, 3).padding(.bottom, 18)
            row("See your screen", "To find the right button", screen) {
                Eyes.ask()
                askedForScreen = true
                open("Privacy_ScreenCapture")
            }
            Divider()
            row("Click and type", "Only when you ask for something", hands) {
                Hands.ask()
                open("Privacy_Accessibility")
            }
            Divider()
            row("Hear you", "Speech turns into text on this Mac", mic) {
                Task { if !(await Ears.ask()) { open("Privacy_Microphone") } }
            }
            Spacer(minLength: 20)
            HStack {
                if askedForScreen, !screen {
                    Text("Allowed your screen? Reopen Avela.").foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("Reopen", action: reopen)
                        .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                } else {
                    Text("Press \(shortcut) to talk").foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("Start", action: done)
                        .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                        .disabled(!(screen && hands))
                }
            }
        }
        .padding(28)
        .frame(width: 440, height: 390)
        .onReceive(look) { _ in (mic, screen, hands) = (Ears.allowed, Eyes.allowed, Hands.allowed) }
    }
    private func row(_ title: String, _ detail: String, _ on: Bool, _ turnOn: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            if on {
                Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(.green).accessibilityLabel("On")
            } else {
                Button("Turn On", action: turnOn).buttonStyle(.glass)
            }
        }
        .frame(height: 58)
    }
    private func reopen() {
        // Waits until this one is gone, or macOS would only bring it forward.
        let task = Process()
        task.executableURL = URL(filePath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
