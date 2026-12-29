import SwiftUI

/// What Avela needs before it can help. Rows turn green by themselves.
struct Setup: View {
    let shortcut: String
    /// Whether its window is on the screen.
    var visible: () -> Bool = { true }
    let done: () -> Void
    @State private var mic = Ears.allowed
    @State private var screen = Eyes.allowed
    @State private var hands = Hands.allowed
    /// Allowed, but only an Avela that starts now can use it.
    @State private var reopens: Set<DragHelp.Need> = []
    private var waits: Bool { reopens.contains(.screen) && !screen || reopens.contains(.hands) && !hands }
    private let look = Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Mark().fill(.white).frame(width: 34, height: 34)
            Text("Let Avela help").font(.system(size: 24, weight: .bold)).padding(.top, 14)
            Text("macOS asks for each of these once.")
                .foregroundStyle(.white.opacity(0.75)).padding(.top, 3).padding(.bottom, 12)
            row("See your screen", "To find the right button", screen || reopens.contains(.screen)) {
                DragHelp.shared.show(.screen)
            }
            Divider()
            row("Click and type", "Only when you ask for something", hands || reopens.contains(.hands)) {
                DragHelp.shared.show(.hands)
            }
            Divider()
            row("Hear you", "Speech turns into text on this Mac", mic) {
                Task { if !(await Ears.ask()) { open("Privacy_Microphone") } }
            }
            HStack {
                if waits {
                    Text("Reopen Avela to finish.").foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("Reopen", action: Self.reopen)
                        .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                } else {
                    Text("Press \(shortcut) to talk").foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("Start", action: done)
                        .buttonStyle(.glassProminent).tint(Mark.hue).controlSize(.large)
                        .disabled(!(screen && hands))
                }
            }
            .padding(.top, 20)
        }
        .windowMargins()
        .onReceive(look) { _ in (mic, screen, hands) = (Ears.allowed, Eyes.allowed, Hands.allowed) }
        .task {
            // Also when it was switched on without the card.
            while !Task.isCancelled, !(screen && hands) {
                try? await Task.sleep(for: .seconds(2))
                for need in DragHelp.Need.allCases where visible() && !need.given && !reopens.contains(need) {
                    if await Fresh.allowed(need.fresh), !need.given { reopens.insert(need) }
                }
            }
        }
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
    /// Without being asked, but never twice in a row, or it could go on forever.
    /// Says whether it does.
    static func reopenOnce() -> Bool {
        let last = UserDefaults.standard.double(forKey: "reopened"), now = Date.now.timeIntervalSince1970
        guard now - last > 30 else { return false }
        UserDefaults.standard.set(now, forKey: "reopened")
        reopen()
        return true
    }
    static func reopen() {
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
