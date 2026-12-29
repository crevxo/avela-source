import SwiftUI

/// A card beside System Settings that shows how to give a permission. Since macOS
/// 27.3 its lists take no apps that are dragged in, so it names the steps. Before
/// that it holds Avela itself, to be dragged into the list.
@MainActor
final class DragHelp {
    enum Need: String, CaseIterable {
        case hands = "Privacy_Accessibility", screen = "Privacy_ScreenCapture"
        @MainActor var given: Bool { self == .screen ? Eyes.allowed : Hands.allowed }
        var fresh: String { self == .screen ? Fresh.see : Fresh.click }
        var title: String { self == .screen ? "Let Avela see your screen" : "Let Avela click and type" }
        /// In the words that System Settings uses.
        var steps: [String] {
            self == .screen
                ? ["Find Avela in the list", "Switch it on"]
                : ["Click + and pick Avela", "Choose Override System Protections", "Press each OK, then Allow"]
        }
    }
    /// Whether the lists still take an app that is dragged in.
    nonisolated static var drags: Bool {
        if #available(macOS 27.3, *) { false } else { true }
    }
    enum Side { case below, right, left, above }
    @Observable final class State { var dropped = false; var dragging = false; var side = Side.below
        var need = Need.hands
        /// What is allowed by now.
        var got: Set<Need> = []
        /// All that is left is for Avela to open again.
        var restarts = false
        init(_ need: Need = .hands) { self.need = need }
    }
    /// How it finds out and what it does. Trials put their own here.
    struct World {
        /// Counts for the Avela that is running.
        var given: @MainActor (Need) -> Bool = { $0.given }
        /// Counts for one that starts now.
        var fresh: @MainActor (Need) async -> Bool = { await Fresh.allowed($0.fresh) }
        var ask: @MainActor (Need) -> Void = { $0 == .screen ? Eyes.ask() : Hands.ask() }
        var reopen: @MainActor () -> Void = {
            // Then the setup window has a button for it.
            if !Setup.reopenOnce() { DragHelp.shared.done() }
        }
        var said: @MainActor (String) -> Void = { _ in }
    }
    var world = World()

    static let shared = DragHelp()
    var began: () -> Void = {}
    /// Once the permission is there, or the person is done with it.
    var done: () -> Void = {}
    private var panel: FloatingPanel?
    private var following: Task<Void, Never>?, checking: Task<Void, Never>?

    func show(_ first: Need) {
        close(back: false)
        began()
        let state = State(first), world = world
        let view = NSHostingView(rootView: DragHelpView(state: state) { [weak self] in self?.close(back: true) })
        view.sizingOptions = []
        let panel = FloatingPanel(size: Self.sizes(state).wide)
        panel.contentView = view
        // The Mac's own questions about permissions have to stay on top of it.
        panel.level = .statusBar
        self.panel = panel
        open(first, world)
        checking = Task { [weak self] in
            var asked = ContinuousClock.now
            while !Task.isCancelled {
                for need in Need.allCases where !state.got.contains(need) && world.given(need) { state.got.insert(need) }
                if asked.duration(to: .now) > .seconds(1) {
                    // Some of it only counts for an Avela that starts after that.
                    for need in Need.allCases where !state.got.contains(need) {
                        if await world.fresh(need) { state.got.insert(need) }
                    }
                    asked = .now
                }
                if Task.isCancelled { return }
                if state.got.contains(state.need) {
                    world.said("got \(state.need)")
                    // Long enough to see the tick.
                    try? await Task.sleep(for: .milliseconds(900))
                    if Task.isCancelled { return }
                    if !world.given(state.need) {
                        world.said("restarts")
                        state.restarts = true
                        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "guided")
                        // System Settings offers it as well. Whoever is first.
                        try? await Task.sleep(for: .seconds(12))
                        if Task.isCancelled { return }
                        self?.close(back: false)
                        return world.reopen()
                    } else if let next = Need.allCases.first(where: { !state.got.contains($0) }) {
                        world.said("next \(next)")
                        panel.orderOut(nil)
                        (state.need, state.dropped) = (next, false)
                        self?.open(next, world)
                    } else if Need.allCases.allSatisfy(world.given) {
                        world.said("finished")
                        self?.close(back: true)
                        return
                    } else {
                        self?.close(back: false)
                        return world.reopen()
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        following = Task { [weak self] in
            var missing = 0, seen = false, last: CGRect?, need = state.need
            var says: [AnyHashable] = [], sized = Self.sizes(state)
            while !Task.isCancelled {
                if state.need != need { (need, missing, seen, last) = (state.need, 0, false, nil) }
                var wait = 60
                if let settings = Self.settings() {
                    (missing, seen) = (0, true)
                    if settings.frame != last {
                        // While the window moves, the card would lag behind and cover it.
                        if !state.dragging { panel.orderOut(nil) }
                        wait = 120
                    } else {
                        // What it says can change while it is there.
                        let now: [AnyHashable] = [state.need, state.got, state.dropped, state.restarts]
                        if !panel.isVisible || now != says {
                            if now != says { (says, sized) = (now, Self.sizes(state)) }
                            let (frame, side) = Self.place(beside: settings.frame, in: settings.screen, wide: sized.wide, tall: sized.tall)
                            state.side = side
                            panel.setFrame(frame, display: true)
                            panel.orderFrontRegardless()
                        }
                    }
                    last = settings.frame
                    // It has to be gone before the window gets to it.
                    if panel.isVisible { wait = 8 }
                } else {
                    missing += 1
                    if missing > 3 { (last, _) = (nil, panel.orderOut(nil)) }
                    // It can take long to open. Once it was there, it means that it was closed.
                    if missing > (seen ? 40 : 1000) || seen && !Self.settingsRun { return self?.close(back: true) ?? () }
                }
                try? await Task.sleep(for: .milliseconds(wait))
            }
        }
    }
    var isOpen: Bool { panel != nil }
    /// Brings System Settings back to the front while the card is there. False without a card.
    func goOn() -> Bool {
        guard isOpen else { return false }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.id) {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        }
        return true
    }
    private func open(_ need: Need, _ world: World) {
        // Only apps that have asked are listed there.
        if !Self.drags { world.ask(need) }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(need.rawValue)")!)
    }
    /// It was in the middle of this when it had to open again.
    static var wasGuiding: Bool {
        let last = UserDefaults.standard.double(forKey: "guided")
        UserDefaults.standard.removeObject(forKey: "guided")
        return Date.now.timeIntervalSince1970 - last < 120
    }
    func close(back: Bool) {
        let was = panel != nil
        following?.cancel()
        following = nil
        checking?.cancel()
        checking = nil
        panel?.close()
        panel = nil
        if back, was { done() }
    }
    /// Whether something let go there went to System Settings.
    fileprivate static func isOver(_ point: CGPoint) -> Bool { settings()?.frame.contains(point) == true }

    private static let id = "com.apple.systempreferences"
    private static var settingsRun: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
    /// Its window in screen points, and the screen it is on.
    private static func settings() -> (frame: CGRect, screen: CGRect)? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // Its warnings are windows of their own, on top of the large one.
        let frames = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:)) }
        if let frame = frames.max(by: { $0.width * $0.height < $1.width * $1.height }), frame.width > 400, frame.height > 300 {
            let here = CGRect(x: frame.minX, y: NSScreen.screens[0].frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            let screen = NSScreen.screens.max { a, b in
                let (p, q) = (a.frame.intersection(here), b.frame.intersection(here))
                return p.width * p.height < q.width * q.height
            }
            return (here, screen?.visibleFrame ?? here)
        }
        return nil
    }
    /// As large as what it says, below the window and beside it.
    static func sizes(_ state: State) -> (wide: CGSize, tall: CGSize) {
        func size(_ side: Side) -> CGSize {
            let copy = State(state.need)
            (copy.dropped, copy.got, copy.restarts, copy.side) = (state.dropped, state.got, state.restarts, side)
            let fit = NSHostingController(rootView: DragHelpView(state: copy) {}).sizeThatFits(in: CGSize(width: 600, height: 900))
            return CGSize(width: ceil(fit.width), height: ceil(fit.height))
        }
        return (size(.below), size(.right))
    }
    /// Under the window if there's room, or else beside it, but never over it. Only
    /// a window that fills the whole screen leaves no such place.
    nonisolated static func place(beside window: CGRect, in screen: CGRect, wide: CGSize, tall: CGSize) -> (CGRect, Side) {
        func inside(_ x: Double, _ low: Double, _ high: Double) -> Double { max(low, min(x, high)) }
        // The list is to the right of the sidebar.
        let sidebar = 215.0
        let across = inside(window.minX + sidebar + (window.width - sidebar - wide.width) / 2, screen.minX, screen.maxX - wide.width)
        let up = inside(window.midY - tall.height / 2, screen.minY, screen.maxY - tall.height)
        let places: [(CGRect, Side)] = [
            (CGRect(origin: CGPoint(x: across, y: window.minY - wide.height), size: wide), .below),
            (CGRect(origin: CGPoint(x: window.maxX, y: up), size: tall), .right),
            (CGRect(origin: CGPoint(x: window.minX - tall.width, y: up), size: tall), .left),
            (CGRect(origin: CGPoint(x: across, y: window.maxY), size: wide), .above),
        ]
        return places.first { screen.contains($0.0) }
            ?? (CGRect(origin: CGPoint(x: screen.maxX - tall.width, y: screen.minY), size: tall), .right)
    }
}

struct DragHelpView: View {
    let state: DragHelp.State
    let close: () -> Void
    private var need: DragHelp.Need { state.need }

    var body: some View {
        let beside = state.side == .right || state.side == .left
        return Group {
            if DragHelp.drags { drag } else { guide }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        // The same on every side.
        .padding(18)
        .frame(width: beside ? 236 : 350)
        .fixedSize()
        .background(.black.opacity(0.45), in: .rect(cornerRadius: 22))
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: .rect(cornerRadius: 22))
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 26, height: 26).contentShape(.circle)
            }
            .buttonStyle(Springy()).accessibilityLabel("Close")
        }
        .padding(12)
        .environment(\.colorScheme, .dark)
    }
    private var guide: some View {
        let done = state.got.contains(need)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 34, height: 34)
                Text(state.restarts ? "Almost done" : need.title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    // Clear of the close button.
                    .padding(.trailing, 14)
            }
            if state.restarts {
                Text("Choose Quit & Reopen. If it isn’t there, Avela reopens by itself.").fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(need.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if done {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.green).frame(width: 10)
                        } else {
                            Text("\(i + 1)").fontWeight(.bold).foregroundStyle(Mark.hue).frame(width: 10)
                        }
                        Text(step).fixedSize(horizontal: false, vertical: true).opacity(done ? 0.6 : 1)
                    }
                }
            }
            // The other one can be allowed first, and that shouldn't go unnoticed.
            ForEach(DragHelp.Need.allCases.filter { $0 != need && state.got.contains($0) }, id: \.self) { other in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.green).frame(width: 10)
                    Text(other == .hands ? "Click and type is on" : "See your screen is on").opacity(0.6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var drag: some View {
        let beside = state.side == .right || state.side == .left
        let layout = beside ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            AppTile(state: state)
                .frame(width: 60, height: 60)
                .opacity(state.dragging ? 0.35 : 1)
                .accessibilityLabel("Avela")
            VStack(alignment: beside ? .center : .leading, spacing: 2) {
                Text(state.dropped ? "Switch Avela on" : "Drag Avela into the list").font(.system(size: 14, weight: .semibold))
                if state.dropped {
                    Text(need == .screen ? "It reopens by itself" : "It’s in the list").foregroundStyle(.white.opacity(0.75))
                } else {
                    // Adds it to the list as well, switched off.
                    Button("Add without dragging") {
                        need == .screen ? Eyes.ask() : Hands.ask()
                        state.dropped = true
                    }
                    .buttonStyle(.plain).underline().foregroundStyle(.white.opacity(0.75))
                }
            }
            .fixedSize()
            if !beside { Spacer(minLength: 8) }
            if !state.dropped { arrow }
        }
        .frame(maxWidth: .infinity)
    }
    /// Points at the list, wherever the card is.
    private var arrow: some View {
        let (name, way): (String, CGSize) = switch state.side {
        case .below: ("arrow.up", CGSize(width: 0, height: -5))
        case .above: ("arrow.down", CGSize(width: 0, height: 5))
        case .right: ("arrow.left", CGSize(width: -5, height: 0))
        case .left: ("arrow.right", CGSize(width: 5, height: 0))
        }
        return Image(systemName: name).font(.system(size: 18, weight: .bold)).foregroundStyle(Mark.hue)
            .phaseAnimator([false, true]) { view, out in
                view.offset(out && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? way : .zero)
            } animation: { _ in .easeInOut(duration: 0.6) }
    }
}

/// The app's own file, ready to be dragged like from the Finder.
private struct AppTile: NSViewRepresentable {
    let state: DragHelp.State
    func makeNSView(context: Context) -> AppTileView { AppTileView(state) }
    func updateNSView(_ view: AppTileView, context: Context) {}
}
final class AppTileView: NSView, NSDraggingSource, NSPasteboardItemDataProvider {
    private let state: DragHelp.State
    private let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    init(_ state: DragHelp.State) {
        self.state = state
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    /// The card is never the window in use, so the first press has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ dirty: NSRect) { icon.draw(in: bounds) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard !state.dragging else { return }
        let file = NSPasteboardItem()
        file.setDataProvider(self, forTypes: [.fileURL])
        let item = NSDraggingItem(pasteboardWriter: file)
        item.setDraggingFrame(bounds, contents: icon)
        state.dragging = true
        beginDraggingSession(with: [item], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
    }
    static var file: URL { Bundle.main.bundleURL }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        item.setData(Self.file.dataRepresentation, forType: type)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // System Settings turns down a drag that could be anything but a copy.
        context == .outsideApplication ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        state.dragging = false
        // Finder takes it too, but that gives no permission.
        if !operation.isEmpty, DragHelp.isOver(point) { state.dropped = true }
    }
}
