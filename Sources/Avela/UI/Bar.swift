import SwiftUI

/// At rest a bar to type or talk into. At work the logo, and below it a pill
/// that says what is going on. One piece of glass turns into the other.
struct Bar: View {
    let agent: Agent
    @Namespace private var glass
    @State private var over = false
    @State private var overField = false
    @State private var tug = Tug()

    private let shade = Color.black.opacity(0.42)

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            if drop {
                Pill(agent: agent)
                    .glassEffectID("words", in: glass)
                    // The drop lies over its top edge.
                    .padding(.top, Presence.size + Self.gap)
            } else {
                rest
            }
        }
        .overlay(alignment: .top) {
            if drop {
                Presence(phase: agent.phase, level: { agent.level }, tug: tug)
                    .modifier(Bubble(label: agent.tapLabel, tap: agent.tap, menu: agent.menu, tug: tug))
                .transition(.scale(scale: 0.2, anchor: .bottom).combined(with: .opacity))
            }
        }
        // Over the glass, not in it, or the bar would be drawn on top.
        .overlay(alignment: .top) {
            if !drop { closer.frame(width: barWidth, alignment: .leading).offset(x: -6, y: -6) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, Self.top)
        .animation(.spring(duration: 0.42, bounce: 0.18), value: drop)
        .animation(.smooth(duration: 0.25), value: agent.label)
        .environment(\.colorScheme, .dark)
    }

    /// On the corner, while the mouse is at the bar.
    private var closer: some View {
        Button(action: agent.close) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).lightsUp()
                .frame(width: 22, height: 22)
                .glassEffect(.regular.tint(.black.opacity(0.5)), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.lit)
        .help("Put away")
        .accessibilityLabel("Put away")
        .opacity(near ? 1 : 0)
        .scaleEffect(near ? 1 : 0.6)
        .allowsHitTesting(near)
        .animation(.easeOut(duration: 0.14), value: near)
    }
    /// The bar as it looks, for while it flies. Everything is where the real one has it.
    struct Words: View {
        let agent: Agent
        var body: some View {
            HStack(spacing: 6) {
                Text(agent.draft.isEmpty ? "Control computer" : agent.draft).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: agent.draft.isEmpty ? "mic" : "arrow.up").font(.system(size: 13, weight: .medium)).frame(width: 24, height: 24)
                    .background(agent.draft.isEmpty ? .clear : Mark.hue, in: .circle)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.leading, 15)
            .padding(.trailing, 6)
        }
    }
    /// From the top of the window. The X reaches a little above the bar.
    static let top: CGFloat = 5 + roof, roof: CGFloat = 8
    /// Between the drop and the pill. The drop covers a little of it.
    static let gap: CGFloat = -4
    /// From the top of the screen to what is written below the pill, without the pill.
    static let below: CGFloat = top - roof + Presence.size + gap + 24
    private var drop: Bool { agent.working }
    private var near: Bool { over || overField }

    private var rest: some View {
        HStack(spacing: 6) {
            Field(agent: agent, over: $overField, send: send)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(alignment: .leading) {
                    // macOS would dim a placeholder of its own.
                    if agent.draft.isEmpty {
                        Text("Control computer").fixedSize().allowsHitTesting(false)
                    }
                }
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
        .frame(width: barWidth, height: Self.height)
        .background(.black.opacity(0.28), in: .capsule)
        .glassEffect(.regular.tint(shade), in: .capsule)
        .glassEffectID("words", in: glass)
        .background { Nearby(over: $over).padding(-8) }
        .onDisappear { (over, overField) = (false, false) }
    }

    static let height: CGFloat = 35
    private var barWidth: CGFloat { Self.width(of: agent) }
    static func width(of agent: Agent) -> CGFloat {
        return max(240, min(440, width(agent.draft, 13) + 64))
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
                .lightsUp(from: 0.75)
                .frame(width: 24, height: 24)
                .background(filled ? Mark.hue : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.lit)
        .help(name)
        .accessibilityLabel(name)
    }
}

/// Whether the mouse is here. SwiftUI only tells that in a window that is in use.
struct Nearby: NSViewRepresentable {
    @Binding var over: Bool
    func makeNSView(context: Context) -> NearbyView { NearbyView() }
    func updateNSView(_ view: NearbyView, context: Context) { view.changed = { over = $0 } }
}
final class NearbyView: NSView {
    var changed: (Bool) -> Void = { _ in }
    /// Clicks are for what is on top of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { changed(true) }
    override func mouseExited(with event: NSEvent) { changed(false) }
}
/// Has to be told where the mouse is when its window starts or stops to take clicks,
/// because macOS says nothing then.
@MainActor protocol Hovers: NSView { func look(_ over: Bool) }
extension NearbyView: Hovers {
    func look(_ over: Bool) { changed(over) }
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
                    .lightsUp(from: 0.86)
                    .frame(width: 16, height: 16)
                    .contentShape(.circle.inset(by: -6))
            }
            .buttonStyle(.lit)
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

extension NSWindow.Level {
    /// Above other apps, menus and things that live in the notch, but below what a
    /// screenshot tool puts over the screen. Among Avela's own, notes are the lowest and the pointer goes over all of them.
    static let notes = top(0), bar = top(1), question = top(2), flight = top(3), pointer = top(4)
    private static func top(_ i: Int) -> NSWindow.Level { .init(Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1 + i) }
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
        level = .bar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }
    // What lies over it, such as the field of the bar, does the same. macOS only moves it along.
    override var alphaValue: CGFloat { didSet { childWindows?.forEach { $0.alphaValue = alphaValue } } }
    override var ignoresMouseEvents: Bool {
        didSet {
            childWindows?.forEach { $0.ignoresMouseEvents = ignoresMouseEvents }
            if ignoresMouseEvents != oldValue { tellHovers(contentView) }
        }
    }
    private func tellHovers(_ view: NSView?) {
        guard let view else { return }
        if let view = view as? any Hovers {
            let mouse = view.convert(convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            view.look(!ignoresMouseEvents && view.bounds.contains(mouse))
        }
        view.subviews.forEach(tellHovers)
    }
    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        // Its content places them once it can be seen.
        contentView?.needsLayout = true
        childWindows?.forEach { $0.orderFrontRegardless() }
        settleFields(contentView)
    }
    private func settleFields(_ view: NSView?) {
        (view as? FieldPlace)?.needsLayout = true
        view?.subviews.forEach(settleFields)
    }
}

/// Puts the bar at the top of the screen the mouse is on, and keeps it there.
@MainActor
final class BarWindow {
    /// Trials go beside an Avela that is already there.
    static var aside: CGFloat = 0
    private let agent: Agent
    let panel = FloatingPanel(size: CGSize(width: 460, height: 300))
    /// Avela clicks something itself, which may lie below the bar.
    var yields = false { didSet { sift() } }
    private var seen = false
    private var watch: Task<Void, Never>?
    var settingsOpen = false {
        didSet {
            if settingsOpen { panel.orderOut(nil) }
            else if flight.isOut { panel.orderFrontRegardless() }
        }
    }
    private var monitors: [Any?] = []
    private(set) var screen: NSScreen?
    var moved: (NSScreen) -> Void = { _ in }

    init(_ agent: Agent) {
        self.agent = agent
        flight.words = agent
        Flight.prepare()
        let view = NSHostingView(rootView: Bar(agent: agent))
        view.sizingOptions = []
        panel.contentView = view
        panel.ignoresMouseEvents = true
        heed()
    }
    let flight = Flight()

    /// The window is much larger than what is drawn in it, and all of it would take
    /// clicks. So it only takes them while the mouse is on something.
    private func sift() {
        var through = !seen || yields
        // Someone who pulls the drop holds on to it, wherever the mouse goes.
        if !through, NSEvent.pressedMouseButtons == 0 || panel.ignoresMouseEvents { through = !touches(NSEvent.mouseLocation) }
        if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }
        guard !through, watch == nil else { return }
        // Over a window of ours no monitor is sure to hear the mouse leave.
        watch = Task { [weak self] in
            while let self, !panel.ignoresMouseEvents {
                try? await Task.sleep(for: .milliseconds(50))
                sift()
            }
            self?.watch = nil
        }
    }
    private func touches(_ mouse: CGPoint) -> Bool {
        // The X sticks out a little.
        // Most moves are nowhere near the text. Measure it only at its height.
        let drop = dropPlace
        guard agent.working else {
            guard mouse.y >= drop.maxY - Bar.height - 8, mouse.y <= drop.maxY + 8 else { return false }
            return place.insetBy(dx: -8, dy: -8).contains(mouse)
        }
        if hypot(mouse.x - drop.midX, mouse.y - drop.midY) < drop.width / 2 + 4 { return true }
        guard mouse.y >= drop.minY - Bar.gap - agent.pillHeight - 4, mouse.y <= drop.minY - Bar.gap + 4 else { return false }
        let width = min(360, Bar.width(agent.label, 12)) + 39
        let pill = CGRect(x: drop.midX - width / 2, y: drop.minY - Bar.gap - agent.pillHeight, width: width, height: agent.pillHeight)
        return pill.insetBy(dx: -4, dy: -4).contains(mouse)
    }
    /// It can also change its shape under a mouse that rests.
    private func heed() {
        withObservationTracking {
            _ = (agent.working, agent.label, agent.pillHeight, agent.draft)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sift()
                self?.heed()
            }
        }
    }
    /// Where the window belongs, and how far from there it is while it comes in.
    private var home = CGPoint.zero, shift = CGSize.zero
    private func settle() {
        let at = CGPoint(x: home.x + shift.width, y: home.y + shift.height)
        if panel.frame.origin != at { panel.setFrameOrigin(at) }
    }
    /// Where the bar rests, in screen points.
    private var place: CGRect {
        let width = Bar.width(of: agent)
        return CGRect(x: home.x + panel.frame.width / 2 - width / 2, y: home.y + panel.frame.height - Bar.top - Bar.height, width: width, height: Bar.height)
    }
    /// The app that was in front before ours, which gets the keyboard back.
    private(set) var before: NSRunningApplication?

    /// The middle of the drop, or nil while it is in the Dock.
    var drop: CGPoint? {
        flight.isOut ? CGPoint(x: panel.frame.midX, y: panel.frame.maxY - Bar.top - Presence.size / 2) : nil
    }

    /// Comes out of the Dock, as the bar or as the drop alone.
    func open(asDrop: Bool = false, at mouse: CGPoint = NSEvent.mouseLocation) {
        guard !flight.isOut else { return }
        follow(mouse)
        guard let screen else { return }
        flight.out(to: asDrop ? dropPlace : place, on: screen, with: asDrop ? agent : nil) { [weak self] off, seen in
            guard let self, flight.isOut else { return }
            shift = off
            settle()
            // Not quite nothing, or it wouldn't be drawn.
            panel.alphaValue = seen ? 1 : 0.01
            self.seen = seen
            sift()
            if !settingsOpen && !panel.isVisible { panel.orderFrontRegardless() }
        }
    }
    private var dropPlace: CGRect {
        CGRect(x: home.x + (panel.frame.width - Presence.size) / 2, y: home.y + panel.frame.height - Bar.top - Presence.size, width: Presence.size, height: Presence.size)
    }
    /// Goes back into it. Call this before the work is stopped, while it still
    /// shows whether it is the drop or the bar.
    func close() {
        guard flight.isOut, let screen else { return }
        let drop = agent.working
        flight.home(from: drop ? dropPlace : place, on: screen, with: drop ? agent : nil)
        // Once the one that flies is there, or for a moment there would be none.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.014) { [weak self] in
            guard let self, !flight.isOut else { return }
            panel.orderOut(nil)
            shift = .zero
            settle()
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
        let see: (NSEvent) -> Void = { [weak self] event in
            // Avela's own moves can go to another screen. The bar stays with the person.
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.mark { return }
            MainActor.assumeIsolated {
                self?.follow(NSEvent.mouseLocation)
                self?.sift()
            }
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
        home = CGPoint(x: area.midX - panel.frame.width / 2 + Self.aside, y: area.maxY + Bar.roof - panel.frame.height)
        settle()
        moved(next)
    }
    /// Gives the keyboard back to the app you were in, or the AI's typing would
    /// end up in the bar.
    func letGo() {
        // The keyboard is with the field that lies over it.
        if panel.isKeyWindow || panel.childWindows?.contains(where: \.isKeyWindow) == true {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        stepBack()
    }
}
