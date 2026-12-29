import SwiftUI

/// At rest a bar to type or talk into. At work the logo, and below it a pill
/// that says what is going on. One piece of glass turns into the other.
struct Bar: View {
    @Bindable var agent: Agent
    @Namespace private var glass
    @FocusState private var typing: Bool
    @State private var over = false

    private let shade = Color.black.opacity(0.42)

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            if drop {
                Pill(agent: agent)
                    .glassEffectID("words", in: glass)
                    // A gap that is still there when the drop swells.
                    .padding(.top, Presence.size + Self.gap)
            } else {
                rest
            }
        }
        .overlay(alignment: .top) {
            if drop {
                Presence(phase: agent.phase, level: { agent.level })
                    .modifier(Bubble(label: agent.tapLabel, tap: agent.tap))
                .transition(.scale(scale: 0.2, anchor: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 5)
        .animation(.spring(duration: 0.42, bounce: 0.18), value: drop)
        .animation(.smooth(duration: 0.25), value: agent.label)
        .environment(\.colorScheme, .dark)
    }

    /// Between the drop and the pill.
    static let gap: CGFloat = 7
    private var drop: Bool { agent.working }

    private var rest: some View {
        HStack(spacing: 6) {
            TextField("", text: $agent.draft)
            .background(alignment: .leading) {
                // macOS would dim a placeholder of its own.
                if agent.draft.isEmpty {
                    Text(agent.hint.isEmpty ? "Control computer" : agent.hint).fixedSize().allowsHitTesting(false)
                }
            }
            .textFieldStyle(.plain)
            .focused($typing)
            .onSubmit(send)
            .accessibilityLabel("Ask Avela")
            if agent.draft.isEmpty {
                button("mic", "Talk", agent.listen)
            } else {
                button("arrow.up", "Send", send, filled: true)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.leading, 15)
        .padding(.trailing, 6)
        .frame(width: barWidth, height: 35)
        .background(.black.opacity(0.28), in: .capsule)
        .glassEffect(.regular.tint(shade).interactive(), in: .capsule)
        .glassEffectID("words", in: glass)
        .onReceive(NotificationCenter.default.publisher(for: .focusBar)) { _ in typing = true }
    }

    private var barWidth: CGFloat {
        let words = agent.draft.isEmpty ? agent.hint : agent.draft
        return max(240, min(440, Self.width(words, 13) + 64))
    }
    static func width(_ text: String, _ size: CGFloat) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width) + 2
    }

    private func send() {
        let text = agent.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        agent.draft = ""
        agent.submit(text)
    }

    private func button(_ symbol: String, _ name: String, _ action: @escaping () -> Void, filled: Bool = false) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 24, height: 24)
                .background(filled ? Mark.hue : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct PillGlass: ViewModifier {
    let flies: Bool
    func body(content: Content) -> some View {
        if flies {
            content.background(Color(white: 0.27).opacity(0.62), in: .rect(cornerRadius: 12.5))
        } else {
            content.glassEffect(.regular.tint(.black.opacity(0.52)), in: .rect(cornerRadius: 12.5))
        }
    }
}
/// Says what is going on, below the drop. It also goes along when the drop flies.
struct Pill: View {
    let agent: Agent
    /// Glass takes a moment to appear, and a flight is over by then.
    var flies = false
    private func width(_ text: String) -> CGFloat { min(360, Bar.width(text, 12)) }
    var body: some View {
        HStack(spacing: 7) {
            Text(agent.label)
                // Long words go on a new line. Nothing is ever cut off.
                .multilineTextAlignment(.leading)
                .contentTransition(.opacity)
                .modifier(Sweep(on: agent.phase == .thinking || agent.phase == .acting))
                .frame(width: width(agent.label))
                .fixedSize(horizontal: false, vertical: true)
            Button(action: agent.stop) {
                Circle().fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).fill(.black).frame(width: 6, height: 6))
                    .frame(width: 16, height: 16)
                    .contentShape(.circle.inset(by: -6))
            }
            .buttonStyle(.plain)
            .help("Stop")
            .accessibilityLabel("Stop")
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .frame(minHeight: 25)
        .background(.black.opacity(0.34), in: .rect(cornerRadius: 12.5))
        .modifier(PillGlass(flies: flies))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { agent.pillHeight = $0 }
    }
}

/// A soft light that passes over the words while a task goes on.
private struct Sweep: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { time in
                // 1.5 seconds across, then two of rest.
                let turn = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.5) / 1.5
                let at = min(turn, 1) * 1.8 - 0.4
                content.mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: max(0, min(1, at - 0.22))),
                            .init(color: .white.opacity(0.5), location: max(0, min(1, at))),
                            .init(color: .white, location: max(0, min(1, at + 0.22))),
                        ],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
            }
        } else {
            content
        }
    }
}

extension Notification.Name {
    static let focusBar = Notification.Name("focusBar")
}

/// Floats over everything, on every Space, without taking the app you're in
/// out of front.
class FloatingPanel: NSPanel {
    var takesKeys = false
    override var canBecomeKey: Bool { takesKeys }

    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }
}

/// Puts the bar at the top of the screen the mouse is on, and keeps it there.
@MainActor
final class BarWindow {
    /// Trials go beside an Avela that is already there.
    static var aside: CGFloat = 0
    private let agent: Agent
    let panel = FloatingPanel(size: CGSize(width: 460, height: 300))
    private var monitors: [Any?] = []
    private(set) var screen: NSScreen?
    var moved: (NSScreen) -> Void = { _ in }

    init(_ agent: Agent) {
        self.agent = agent
        panel.takesKeys = true
        let view = NSHostingView(rootView: Bar(agent: agent))
        view.sizingOptions = []
        panel.contentView = view
    }
    let flight = Flight()
    /// Where the bar rests, in screen points.
    private var place: CGRect {
        CGRect(x: panel.frame.midX - 120, y: panel.frame.maxY - 40, width: 240, height: 35)
    }
    /// The app that was in front before ours, which gets the keyboard back.
    private var before: NSRunningApplication?

    /// The middle of the drop, or nil while it is in the Dock.
    var drop: CGPoint? {
        flight.isOut ? CGPoint(x: panel.frame.midX, y: panel.frame.maxY - 5 - Presence.size / 2) : nil
    }

    /// Comes out of the Dock, as the bar or as the drop alone.
    func open(asDrop: Bool = false, at mouse: CGPoint = NSEvent.mouseLocation) {
        guard !flight.isOut else { return }
        follow(mouse)
        guard let screen else { return }
        panel.orderOut(nil)
        flight.out(to: asDrop ? dropPlace : place, on: screen, with: asDrop ? agent : nil) { [weak self] in
            guard let self, flight.isOut else { return }
            panel.orderFrontRegardless()
        }
    }
    private var dropPlace: CGRect {
        CGRect(x: panel.frame.midX - Presence.size / 2, y: panel.frame.maxY - 5 - Presence.size, width: Presence.size, height: Presence.size)
    }
    /// Goes back into it. Call this before the work is stopped, while it still
    /// shows whether it is the drop or the bar.
    func close() {
        guard flight.isOut, let screen else { return }
        let drop = agent.working
        flight.home(from: drop ? dropPlace : place, on: screen, with: drop ? agent : nil)
        // Once the one that flies is there, or for a moment there would be none.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.014) { [weak self] in
            if let self, !flight.isOut { panel.orderOut(nil) }
        }
    }
    /// A click in the Dock puts us in front. Step back at once, or typing would
    /// have nowhere to go.
    func stepBack() {
        guard NSApp.isActive, let before, !before.isTerminated else { return }
        NSApp.yieldActivation(to: before)
        before.activate()
    }

    func start() {
        follow(NSEvent.mouseLocation)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.processIdentifier != getpid() { self?.before = app }
            }
        }
        before = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        let see: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.follow(NSEvent.mouseLocation) }
        }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: see),
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { see($0); return $0 },
        ]
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screen = nil
                self?.follow(NSEvent.mouseLocation)
            }
        }
    }
    func follow(_ mouse: CGPoint) {
        guard let next = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              next != screen
        else { return }
        screen = next
        let area = next.visibleFrame
        panel.setFrameOrigin(CGPoint(x: area.midX - panel.frame.width / 2 + Self.aside, y: area.maxY - panel.frame.height))
        moved(next)
    }
    /// Gives the keyboard back to the app you were in, or the AI's typing would
    /// end up in the bar.
    func letGo() {
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        stepBack()
    }
    func focus() {
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .focusBar, object: nil)
    }
}
