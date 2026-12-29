import SwiftUI

/// Where you type in the bar. It has an invisible window of its own, right over its place.
/// Typing needs a window that has the keyboard, and glass looks different in one. This way
/// the bar's own window never gets it, so its glass always looks the same.
struct Field: NSViewRepresentable {
    let agent: Agent
    /// The mouse is on it. The bar below doesn't notice that.
    @Binding var over: Bool
    let send: () -> Void

    func makeNSView(context: Context) -> FieldPlace { FieldPlace(Words(agent: agent, over: $over, send: send)) }
    func updateNSView(_ view: FieldPlace, context: Context) {
        view.host.rootView = Words(agent: agent, over: $over, send: send)
        view.shows = !agent.working
    }
    static func dismantleNSView(_ view: FieldPlace, coordinator: ()) { view.leave() }

    struct Words: View {
        @Bindable var agent: Agent
        @Binding var over: Bool
        let send: () -> Void
        var body: some View {
            TextField("", text: $agent.draft)
                .textFieldStyle(.plain)
                .onSubmit(send)
                .accessibilityLabel("Ask Avela")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(.rect)
                .background { Nearby(over: $over) }
                .environment(\.colorScheme, .dark)
        }
    }
}

/// Keeps the place in the bar and moves the window along with it.
final class FieldPlace: NSView {
    let host: NSHostingView<Field.Words>
    private let panel = FloatingPanel(size: CGSize(width: 180, height: 24))
    var shows = true { didSet { if shows != oldValue { follow() } } }

    init(_ words: Field.Words) {
        host = NSHostingView(rootView: words)
        super.init(frame: .zero)
        host.sizingOptions = []
        panel.takesKeys = true
        panel.contentView = host
        // Said outright, it also gets clicks where nothing is drawn.
        panel.ignoresMouseEvents = false
        postsFrameChangedNotifications = true
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }

    /// Clicks are for the window over it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        follow()
    }
    override func layout() {
        super.layout()
        follow()
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        follow()
    }
    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        follow()
    }
    private func follow() {
        guard shows, let window, window.isVisible, bounds.width > 1, bounds.height > 1 else { return leave() }
        let place = window.convertToScreen(convert(bounds, to: nil))
        if panel.frame != place { panel.setFrame(place, display: true) }
        guard panel.parent !== window else { return }
        panel.parent?.removeChildWindow(panel)
        (panel.level, panel.alphaValue, panel.ignoresMouseEvents) = (window.level, window.alphaValue, window.ignoresMouseEvents)
        // It moves and goes along with the bar from here on.
        window.addChildWindow(panel, ordered: .above)
    }
    func leave() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}
