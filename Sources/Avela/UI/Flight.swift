import SwiftUI

/// The way between the Dock and the top of the screen. The drop leaves the icon,
/// stretches into the bar on its way up, and becomes a drop again going home.
@MainActor
final class Flight {
    private var panel: FloatingPanel?
    private(set) var isOut = false
    private var turn = 0

    /// Leaves from the Dock icon. `landed` is when the real bar takes over.
    func out(to bar: CGRect, on screen: NSScreen, landed: @escaping () -> Void) {
        isOut = true
        NSApp.applicationIconImage = Self.emptySlot
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: true, landed)
    }
    func home(from bar: CGRect, on screen: NSScreen) {
        isOut = false
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: false) {
            NSApp.applicationIconImage = nil
        }
    }

    private func fly(from slot: CGPoint, to bar: CGRect, on screen: NSScreen, up: Bool, _ landed: @escaping () -> Void) {
        turn += 1
        let mine = turn
        panel?.close()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return landed() }
        let panel = FloatingPanel(size: screen.frame.size)
        self.panel = panel
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(screen.frame.origin)
        func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen.frame.minX, y: screen.frame.maxY - p.y) }
        let view = NSHostingView(rootView: FlightView(
            slot: inside(slot), bar: inside(CGPoint(x: bar.midX, y: bar.midY)), size: bar.size, up: up, began: .now
        ))
        view.sizingOptions = []
        panel.contentView = view
        panel.orderFrontRegardless()
        Task {
            try? await Task.sleep(for: .seconds(FlightView.time(up)))
            guard mine == turn else { return }
            landed()
            // The bar is there before this one goes, so nothing flickers.
            try? await Task.sleep(for: .milliseconds(up ? 60 : 90))
            if self.panel === panel { self.panel = nil }
            panel.close()
        }
    }

    /// The middle of our Dock icon. On a screen without the Dock, the bottom edge.
    private static func slot(on screen: NSScreen) -> CGPoint {
        let edge = CGPoint(x: screen.frame.midX, y: screen.frame.minY - 30)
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
                return screen.frame.insetBy(dx: -40, dy: -40).contains(point) ? point : edge
            }
        }
        return edge
    }

    /// The icon while the drop is out: its place is empty.
    private static let emptySlot: NSImage? = {
        let view = ZStack {
            RoundedRectangle(cornerRadius: 186, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.92, green: 0.95, blue: 0.99), Color(red: 0.80, green: 0.86, blue: 0.94)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
            Mark().fill(Color(red: 0.62, green: 0.73, blue: 0.88)).frame(width: 540, height: 540)
            Circle().fill(Color(red: 0.16, green: 0.24, blue: 0.36)).frame(width: 220, height: 220)
            Image(systemName: "chevron.down").font(.system(size: 104, weight: .bold)).foregroundStyle(.white).offset(y: 6)
        }
        .frame(width: 1024, height: 1024)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 0.5
        return renderer.nsImage
    }()
}

private struct FlightView: View {
    let slot: CGPoint, bar: CGPoint
    let size: CGSize
    let up: Bool
    let began: Date

    static func time(_ up: Bool) -> Double { up ? 0.40 : 0.32 }

    var body: some View {
        TimelineView(.animation) { clock in
            let t = max(0, min(1, clock.date.timeIntervalSince(began) / Self.time(up)))
            // Fast at first, then it settles.
            let gone = 1 - pow(1 - t, 3)
            // How far up it is, whichever way it goes.
            let high = up ? gone : 1 - gone
            let speed = pow(1 - t, 2)
            // A drop near the Dock, a bar near the top.
            let wide = smooth(0.22, 0.86, high)
            let width = 44 + (size.width - 44) * wide, height = 44 + (size.height - 44) * wide
            let at = CGPoint(x: slot.x + (bar.x - slot.x) * pow(high, 1.12), y: slot.y + (bar.y - slot.y) * high)
            let lean = (bar.x - slot.x) / max(1, abs(bar.y - slot.y))
            ZStack {
                // On its way to being the drop, it stays one.
                Capsule()
                    .fill(Color(white: 0.24).opacity(0.86))
                    .stroke(.white.opacity(0.16), lineWidth: 0.7)
                    .opacity(size.width > 60 ? smooth(0.25, 0.6, high) : 0)
                Presence(phase: .acting, level: { 0 })
                    .scaleEffect(x: width / 46, y: height / 46)
                    .opacity(size.width > 60 ? 1 - smooth(0.3, 0.62, high) : 1)
            }
            .frame(width: width, height: height)
            // It leaves a smear along its way, more so the faster it goes.
            .scaleEffect(y: 1 + 0.5 * speed)
            .transformEffect(CGAffineTransform(a: 1, b: 0, c: -lean * 0.5 * speed, d: 1, tx: 0, ty: 0))
            .blur(radius: 7 * speed)
            .scaleEffect(up ? min(1, 0.55 + 1.6 * t) : 1 - 0.3 * smooth(0.9, 1, t))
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
