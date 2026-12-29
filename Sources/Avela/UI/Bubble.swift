import SwiftUI

/// Makes the drop something to play with: it swells under the pointer, gives like
/// jelly when it's pulled, and springs back. A plain click does something.
struct Bubble: ViewModifier {
    let label: String
    let tap: () -> Void
    let menu: () -> NSMenu?
    @State private var pull = CGSize.zero
    @State private var over = false
    @State private var down = false

    func body(content: Content) -> some View {
        let far = hypot(pull.width, pull.height), way = Angle(radians: atan2(pull.height, pull.width))
        // The harder it's pulled, the less it gives.
        let give = far / (far + 60)
        let swell = down ? 0.92 : over ? 1.05 : 1
        content
            .rotationEffect(-way)
            .scaleEffect(x: 1 + 0.38 * give, y: 1 - 0.20 * give)
            .rotationEffect(way)
            .scaleEffect(swell)
            // Sideways it has room. Below is the pill, above the edge of the screen.
            .offset(x: 20 * give * cos(way.radians), y: 4 * give * sin(way.radians))
            .overlay { Touch(label: label, tap: tap, menu: menu, over: $over, down: $down, pull: $pull).frame(width: Presence.size, height: Presence.size) }
            .animation(.spring(duration: 0.3, bounce: 0.45), value: swell)
            .animation(down ? .interactiveSpring(duration: 0.12) : .spring(duration: 0.55, bounce: 0.6), value: pull)
    }
}

/// SwiftUI only follows the pointer in a window that is in use, and the bar never is.
private struct Touch: NSViewRepresentable {
    let label: String
    let tap: () -> Void
    let menu: () -> NSMenu?
    @Binding var over: Bool
    @Binding var down: Bool
    @Binding var pull: CGSize
    func makeNSView(context: Context) -> TouchView { TouchView() }
    func updateNSView(_ view: TouchView, context: Context) {
        view.tap = tap
        view.offer = menu
        view.changed = { (over, down, pull) = ($0, $1, $2) }
        view.toolTip = label
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(label)
    }
}
final class TouchView: NSView {
    var tap: () -> Void = {}
    var offer: () -> NSMenu? = { nil }
    var changed: (_ over: Bool, _ down: Bool, _ pull: CGSize) -> Void = { _, _, _ in }
    private var from: CGPoint?, moved = false, over = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// Only the round part counts.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return hypot(p.x - bounds.midX, p.y - bounds.midY) <= bounds.width / 2 ? self : nil
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { over = true; tell(.zero) }
    override func mouseExited(with event: NSEvent) { over = false; tell(.zero) }
    /// For a right click.
    override func menu(for event: NSEvent) -> NSMenu? { offer() }
    override func mouseDown(with event: NSEvent) {
        // The other way to right click.
        if event.modifierFlags.contains(.control), let menu = offer() { return NSMenu.popUpContextMenu(menu, with: event, for: self) }
        (from, moved) = (event.locationInWindow, false)
        tell(.zero)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let from else { return }
        let pull = CGSize(width: event.locationInWindow.x - from.x, height: from.y - event.locationInWindow.y)
        // A hand is never quite still.
        if hypot(pull.width, pull.height) > 4 { moved = true }
        if moved { tell(pull) }
    }
    override func mouseUp(with event: NSEvent) {
        let click = from != nil && !moved
        from = nil
        tell(.zero)
        if click { tap() }
    }
    override func accessibilityPerformPress() -> Bool { tap(); return true }
    private func tell(_ pull: CGSize) { changed(over, from != nil, pull) }
}
