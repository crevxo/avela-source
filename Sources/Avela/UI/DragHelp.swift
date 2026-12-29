import SwiftUI

/// A card below System Settings that holds Avela itself. Dragged into the list
/// there, it gets the permission.
@MainActor
final class DragHelp {
    enum Need: String {
        case screen = "Privacy_ScreenCapture", hands = "Privacy_Accessibility"
        @MainActor var given: Bool { self == .screen ? Eyes.allowed : Hands.allowed }
    }
    enum Side { case below, right, left, above }
    @Observable final class State { var dropped = false; var dragging = false; var side = Side.below }

    static let shared = DragHelp()
    var began: () -> Void = {}
    /// Once the permission is there, or the person is done with it.
    var done: () -> Void = {}
    private var panel: FloatingPanel?
    private var following: Task<Void, Never>?

    func show(_ need: Need, always: Bool = false) {
        close(back: false)
        began()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(need.rawValue)")!)
        let state = State()
        let view = NSHostingView(rootView: DragHelpView(state: state, need: need) { [weak self] in self?.close(back: true) })
        view.sizingOptions = []
        let panel = FloatingPanel(size: Self.wide)
        panel.contentView = view
        self.panel = panel
        following = Task { [weak self] in
            var missing = 0, seen = false, last: CGRect?
            while !Task.isCancelled {
                if need.given, !always {
                    self?.close(back: true)
                    return
                }
                var wait = 60
                if let settings = Self.settings() {
                    (missing, seen) = (0, true)
                    if settings.frame != last {
                        // While the window moves, the card would lag behind and cover it.
                        if !state.dragging { panel.orderOut(nil) }
                        wait = 120
                    } else if !panel.isVisible {
                        let (frame, side) = Self.place(beside: settings.frame, in: settings.screen)
                        state.side = side
                        panel.setFrame(frame, display: true)
                        panel.orderFrontRegardless()
                    }
                    last = settings.frame
                    // It has to be gone before the window gets to it.
                    if panel.isVisible { wait = 8 }
                } else {
                    missing += 1
                    if missing > 3 { (last, _) = (nil, panel.orderOut(nil)) }
                    // It can take long to open. Once it was there, it means that it was closed.
                    if missing > (seen ? 40 : 1000) || seen && !Self.isOpen { return self?.close(back: true) ?? () }
                }
                try? await Task.sleep(for: .milliseconds(wait))
            }
        }
    }
    func close(back: Bool) {
        let was = panel != nil
        following?.cancel()
        following = nil
        panel?.close()
        panel = nil
        if back, was { done() }
    }
    /// Whether something let go there went to System Settings.
    fileprivate static func isOver(_ point: CGPoint) -> Bool { settings()?.frame.contains(point) == true }

    private static let id = "com.apple.systempreferences"
    private static var isOpen: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
    /// Its window in screen points, and the screen it is on.
    private static func settings() -> (frame: CGRect, screen: CGRect)? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in list where window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 400, frame.height > 300
            else { continue }
            let here = CGRect(x: frame.minX, y: NSScreen.screens[0].frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            let screen = NSScreen.screens.max { a, b in
                let (p, q) = (a.frame.intersection(here), b.frame.intersection(here))
                return p.width * p.height < q.width * q.height
            }
            return (here, screen?.visibleFrame ?? here)
        }
        return nil
    }
    nonisolated static let wide = CGSize(width: 374, height: 124), tall = CGSize(width: 204, height: 226)
    /// Under the window if there's room, or else beside it, but never over it. Only
    /// a window that fills the whole screen leaves no such place.
    nonisolated static func place(beside window: CGRect, in screen: CGRect) -> (CGRect, Side) {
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

private struct DragHelpView: View {
    let state: DragHelp.State
    let need: DragHelp.Need
    let close: () -> Void

    var body: some View {
        let beside = state.side == .right || state.side == .left
        let layout = beside ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            AppTile(state: state)
                .frame(width: 60, height: 60)
                .opacity(state.dragging ? 0.35 : 1)
                .accessibilityLabel("Avela")
            VStack(alignment: beside ? .center : .leading, spacing: 2) {
                Text(state.dropped ? "Switch Avela on" : "Drag Avela into the list").font(.system(size: 14, weight: .semibold))
                if state.dropped {
                    Text(need == .screen ? "Then reopen it" : "It’s in the list").foregroundStyle(.white.opacity(0.75))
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
            if state.dropped, need == .screen {
                Button("Reopen", action: Setup.reopen).buttonStyle(.glassProminent).tint(Mark.hue)
            } else if !state.dropped {
                arrow
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .padding(.horizontal, beside ? 8 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.45), in: .rect(cornerRadius: 22))
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: .rect(cornerRadius: 22))
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 26, height: 26).contentShape(.circle)
            }
            .buttonStyle(.plain).accessibilityLabel("Close")
        }
        .padding(12)
        .environment(\.colorScheme, .dark)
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
final class AppTileView: NSView, NSDraggingSource {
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
        let item = NSDraggingItem(pasteboardWriter: Self.file)
        item.setDraggingFrame(bounds, contents: icon)
        state.dragging = true
        beginDraggingSession(with: [item], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
    }
    static var file: NSURL { Bundle.main.bundleURL as NSURL }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link, .generic]
    }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        state.dragging = false
        // Finder takes it too, but that gives no permission.
        if !operation.isEmpty, DragHelp.isOver(point) { state.dropped = true }
    }
}
