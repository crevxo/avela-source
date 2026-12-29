import SwiftUI

/// The way between the Dock and the top of the screen. The drop leaves the icon,
/// stretches into the bar on its way up, and becomes a drop again going home.
@MainActor
final class Flight {
    private var panel: FloatingPanel?
    private(set) var isOut = false
    private var turn = 0
    /// How long the drop lies still over the icon while the Dock changes it below.
    private static let rest = 0.1

    /// Leaves from the Dock icon. `landed` is when the real bar takes over.
    func out(to bar: CGRect, on screen: NSScreen, landed: @escaping () -> Void) {
        isOut = true
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: true, landed)
        let mine = turn, empty = Self.emptySlot
        Task {
            // Once the drop lies over the icon, or its place would flash empty.
            try? await Task.sleep(for: .milliseconds(25))
            if mine == turn { NSApp.applicationIconImage = empty }
        }
    }
    func home(from bar: CGRect, on screen: NSScreen) {
        isOut = false
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: false) {
            NSApp.applicationIconImage = nil
        }
    }

    private func fly(from slot: CGRect, to bar: CGRect, on screen: NSScreen, up: Bool, _ landed: @escaping () -> Void) {
        turn += 1
        let mine = turn
        panel?.close()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return landed() }
        let panel = FloatingPanel(size: screen.frame.size)
        self.panel = panel
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(screen.frame.origin)
        func inside(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX - screen.frame.minX, y: screen.frame.maxY - r.midY) }
        let view = NSHostingView(rootView: FlightView(
            slot: inside(slot), hole: slot.width, bar: inside(bar), size: bar.size, up: up, began: .now + (up ? Self.rest : 0)
        ))
        view.sizingOptions = []
        panel.contentView = view
        panel.orderFrontRegardless()
        Task {
            try? await Task.sleep(for: .seconds(FlightView.time(up) + (up ? Self.rest : 0)))
            guard mine == turn else { return }
            landed()
            // The bar is there before this one goes, so nothing flickers.
            if up { try? await Task.sleep(for: .milliseconds(60)) } else {
                // The drop in the icon takes over from the one that flew.
                try? await Task.sleep(for: .milliseconds(50))
                await NSAnimationContext.runAnimationGroup {
                    $0.duration = 0.12
                    panel.animator().alphaValue = 0
                }
            }
            if self.panel === panel { self.panel = nil }
            panel.close()
        }
    }

    /// Where the drop lies in our Dock icon. On a screen without the Dock, below
    /// the bottom edge.
    static func slot(on screen: NSScreen) -> CGRect {
        let edge = CGRect(x: screen.frame.midX - 20, y: screen.frame.minY - 50, width: 40, height: 40)
        guard Hands.allowed, let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return edge }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        for list in get(app, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            for item in get(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] where get(item, kAXTitleAttribute) as? String == "Avela" {
                var at = CGPoint.zero, size = CGSize.zero
                guard let p = get(item, kAXPositionAttribute), let s = get(item, kAXSizeAttribute),
                      AXValueGetValue(p as! AXValue, .cgPoint, &at), AXValueGetValue(s as! AXValue, .cgSize, &size)
                else { return edge }
                let top = NSScreen.screens[0].frame.maxY
                let point = CGPoint(x: at.x + size.width / 2, y: top - at.y - size.height / 2)
                let wide = min(size.width, size.height) * Slot.drop
                return screen.frame.insetBy(dx: -40, dy: -40).contains(point)
                    ? CGRect(x: point.x - wide / 2, y: point.y - wide / 2, width: wide, height: wide) : edge
            }
        }
        return edge
    }

    /// The icon while the drop is out: its place is empty.
    private static let emptySlot: NSImage? = {
        let renderer = ImageRenderer(content: Slot.empty(1024))
        renderer.scale = 0.5
        return renderer.nsImage
    }()
}

private struct FlightView: View {
    let slot: CGPoint
    /// How wide the drop is in the icon.
    let hole: CGFloat
    let bar: CGPoint
    let size: CGSize
    let up: Bool
    let began: Date

    static func time(_ up: Bool) -> Double { up ? 0.40 : 0.42 }

    var body: some View {
        TimelineView(.animation) { clock in
            let t = max(0, min(1, clock.date.timeIntervalSince(began) / Self.time(up)))
            // Fast at first, then it settles. Going home it falls the last bit and
            // comes to rest in its hollow.
            let gone = up ? 1 - pow(1 - pow(t, 1.4), 3) : smooth(0, 0.88, t)
            // How far up it is, whichever way it goes.
            let high = up ? gone : 1 - gone
            let speed = up ? pow(1 - t, 2) * smooth(0, 0.2, t) : pow(sin(.pi * min(1, t / 0.88)), 2) * 0.8
            // A drop near the Dock, a bar near the top.
            let wide = smooth(0.22, 0.86, high)
            let width = hole + (size.width - hole) * wide, height = hole + (size.height - hole) * wide
            // The logo is only on it while it lies in the icon.
            let mark = 1 - smooth(0.02, 0.22, high)
            // It gives a little as it lands.
            let land = up ? 0 : max(0, t - 0.88) / 0.12, squash = 0.05 * sin(.pi * land)
            let at = CGPoint(x: slot.x + (bar.x - slot.x) * pow(high, 1.12), y: slot.y + (bar.y - slot.y) * high)
            let lean = (bar.x - slot.x) / max(1, abs(bar.y - slot.y))
            ZStack {
                // On its way to being the drop, it stays one.
                Capsule()
                    .fill(Color(white: 0.24).opacity(0.86))
                    .stroke(.white.opacity(0.16), lineWidth: 0.7)
                    .opacity(size.width > 60 ? smooth(0.25, 0.6, high) : 0)
                Presence(phase: .acting, level: { 0 }, calm: 1 - smooth(0.05, 0.35, high))
                    .scaleEffect(x: width / 46, y: height / 46)
                    .opacity(size.width > 60 ? 1 - smooth(0.3, 0.62, high) : 1)
                if mark > 0 {
                    Mark().fill(.white).frame(width: hole * Slot.mark, height: hole * Slot.mark).opacity(mark)
                }
            }
            .frame(width: width, height: height)
            // It leaves a smear along its way, more so the faster it goes.
            .scaleEffect(y: 1 + 0.5 * speed)
            .transformEffect(CGAffineTransform(a: 1, b: 0, c: -lean * 0.5 * speed, d: 1, tx: 0, ty: 0))
            .blur(radius: 7 * speed)
            .scaleEffect(x: 1 + squash, y: 1 - squash)
            .position(at)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
    private func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
