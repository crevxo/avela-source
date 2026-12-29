import SwiftUI

/// The way between the Dock and the top of the screen. The drop leaves the icon,
/// stretches into the bar on its way up, and becomes a drop again going home.
@MainActor
final class Flight {
    private var panel: FloatingPanel?
    private(set) var isOut = false
    private var turn = 0
    /// How long the drop lies still over the icon while the Dock changes it below.
    private static let rest = 0.06

    /// Leaves from the Dock icon. `landed` is when the real bar takes over. With an
    /// agent it is the drop, and its pill comes along.
    func out(to bar: CGRect, on screen: NSScreen, with agent: Agent? = nil, landed: @escaping () -> Void) {
        isOut = true
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: true, agent.map { Pill(agent: $0, flies: true) }, landed)
        let mine = turn, empty = Self.emptySlot
        Task {
            // Once the drop lies over the icon, or its place would flash empty.
            try? await Task.sleep(for: .milliseconds(25))
            if mine == turn { NSApp.applicationIconImage = empty }
        }
    }
    func home(from bar: CGRect, on screen: NSScreen, with agent: Agent? = nil) {
        isOut = false
        // What it says now. The work is over by the time it gets there.
        let still = agent.map { Agent(like: $0) }
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: false, still.map { Pill(agent: $0, flies: true) }) {
            NSApp.applicationIconImage = nil
        }
    }

    private func fly(from slot: CGRect, to bar: CGRect, on screen: NSScreen, up: Bool, _ pill: Pill?, _ landed: @escaping () -> Void) {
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
            slot: inside(slot), hole: slot.width, bar: inside(bar), size: bar.size, up: up, pill: pill, began: .now + (up ? Self.rest : 0)
        ))
        view.sizingOptions = []
        panel.contentView = view
        panel.orderFrontRegardless()
        Task {
            try? await Task.sleep(for: .seconds(FlightView.time(up) + (up ? Self.rest : 0)))
            guard mine == turn else { return }
            landed()
            // The bar is there before this one goes, so nothing flickers.
            if up { try? await Task.sleep(for: .milliseconds(30)) } else {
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
                // The Dock draws on whole pixels.
                let point = CGPoint(x: ((at.x + size.width / 2) * 2).rounded(.down) / 2, y: top - at.y - size.height / 2)
                let wide = min(size.width, size.height) * Slot.share * Slot.drop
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
    /// The drop as it is in the icon, down to the light in it.
    static let ball: NSImage? = {
        let renderer = ImageRenderer(content: Slot.inIcon(512))
        renderer.scale = 1
        return renderer.nsImage
    }()
}

struct FlightView: View {
    let slot: CGPoint
    /// How wide the drop is in the icon.
    let hole: CGFloat
    let bar: CGPoint
    let size: CGSize
    let up: Bool
    /// Below the drop, and as open as the drop is far.
    let pill: Pill?
    let began: Date

    static func time(_ up: Bool) -> Double { up ? 0.28 : 0.30 }
    /// When it touches the icon on its way home. The rest is for coming to rest.
    static let lands = 0.72
    /// How fast it still is then, next to its average.
    private static let touch = 0.5

    /// How far along the way it is.
    static func way(_ t: Double, up: Bool) -> Double {
        if up { return 1 - pow(1 - pow(max(0, min(1, t)), 1.2), 3) }
        // Off at once, and a little slower where it lands.
        let x = max(0, min(1, t / lands)), start = 1.2
        return (start + touch - 2) * x * x * x + (3 - 2 * start - touch) * x * x + start * x
    }
    /// Straight from one to the other, whichever way that slants.
    static func spot(_ high: Double, _ slot: CGPoint, _ bar: CGPoint) -> (at: CGPoint, tangent: Angle) {
        (
            CGPoint(x: slot.x + (bar.x - slot.x) * high, y: slot.y + (bar.y - slot.y) * high),
            Angle(radians: atan2(bar.y - slot.y, bar.x - slot.x))
        )
    }

    var body: some View {
        TimelineView(.animation) { clock in
            let t = max(0, min(1, clock.date.timeIntervalSince(began) / Self.time(up)))
            let gone = Self.way(t, up: up)
            // How far up it is, whichever way it goes.
            let high = up ? gone : 1 - gone
            // From 0 to 1, from the way itself, so it never jumps.
            let speed = min(1, max(0, (Self.way(t + 0.01, up: up) - Self.way(t - 0.01, up: up)) / 0.02 / 3))
            // A drop near the Dock, a bar near the top.
            let wide = smooth(0.22, 0.86, high)
            let width = hole + (size.width - hole) * wide, height = hole + (size.height - hole) * wide
            // Near the Dock it turns into the very drop of the icon, long before it
            // lies there. Nobody sees one being swapped for the other then.
            let own = 1 - smooth(0.16, 0.6, high)
            // It is drawn out along its way. Where it lands, that swings out in the icon.
            let rest = up ? 0 : max(0, t - Self.lands) / (1 - Self.lands)
            let turn = 2.4 * Double.pi * rest, still = 0.26 * Self.touch / Self.lands / 3
            let drawn = rest > 0
                ? exp(-3.5 * rest) * (1 - rest) * (still * cos(turn) - 0.17 * sin(turn))
                : 0.26 * speed * (1 - wide)
            let (at, tangent) = Self.spot(high, slot, bar)
            ZStack {
            ZStack {
                // On its way to being the drop, it stays one.
                Capsule()
                    .fill(Color(white: 0.24).opacity(0.86))
                    .stroke(.white.opacity(0.16), lineWidth: 0.7)
                    .opacity(size.width > 60 ? smooth(0.25, 0.6, high) : 0)
                Presence(phase: size.width > 60 ? .acting : .listening, level: { 0 }, rate: 120, calm: 1 - smooth(0.45, 0.95, high))
                    .scaleEffect(x: width / 46, y: height / 46)
                    .opacity(own >= 1 ? 0 : size.width > 60 ? 1 - smooth(0.3, 0.62, high) : 1)
                if own > 0, let ball = Flight.ball {
                    Image(nsImage: ball).resizable().interpolation(.high)
                        .frame(width: height / Slot.drop, height: height / Slot.drop)
                        .opacity(own)
                }
            }
            .frame(width: width, height: height)
            // Turned there and back, so only the stretch follows the way.
            .rotationEffect(-tangent)
            .scaleEffect(x: 1 + drawn, y: 1 / (1 + drawn).squareRoot())
            .rotationEffect(tangent)
            .blur(radius: 6 * speed * smooth(0.08, 0.4, high))
            .position(at)
            if let pill {
                let open = smooth(0.12, 0.9, high)
                pill
                    .fixedSize()
                    .scaleEffect(x: 0.25 + 0.75 * open, y: 0.45 + 0.55 * open, anchor: .top)
                    .opacity(smooth(0.1, 0.55, high))
                    // Its top edge keeps its distance from the drop.
                    .frame(width: 440, height: 80, alignment: .top)
                    .position(x: at.x, y: at.y + height / 2 + Bar.gap * open + 40)
                    .allowsHitTesting(false)
            }
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
    private func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
