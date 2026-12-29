import SwiftUI

/// The way between the Dock and the top of the screen. The drop leaves the icon,
/// stretches into the bar on its way up, and becomes a drop again going home.
@MainActor
final class Flight {
    private var panels: [FloatingPanel] = []
    private(set) var isOut = false
    private var turn = 0
    /// When the real bar takes over from the one that flies. Both look the same by
    /// then and still move, so nobody sees one being swapped for the other.
    static let handover = 0.25

    /// Makes the pictures ahead of time. In the middle of a flight that would hold it up.
    static func prepare() {
        _ = (ball, emptySlot, Renderer.make())
        // The first change of the icon takes much longer than the ones after it.
        NSApp.applicationIconImage = NSApp.applicationIconImage
        NSApp.applicationIconImage = nil
    }


    /// Whose words the bar shows on its way.
    weak var words: Agent?

    /// Leaves from the Dock icon. With an agent it is the drop, and its pill comes
    /// along. `carry` moves the real bar for the last part: how far it still is from
    /// its place, and whether it can be seen yet.
    func out(to bar: CGRect, on screen: NSScreen, with agent: Agent? = nil, carry: @escaping (_ off: CGSize, _ seen: Bool) -> Void) {
        isOut = true
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: true, agent ?? words ?? Agent(), drop: agent != nil, carry)
    }
    func home(from bar: CGRect, on screen: NSScreen, with agent: Agent? = nil) {
        isOut = false
        // What it says now. The work is over by the time it gets there.
        let still = (agent ?? words).map { Agent(like: $0) } ?? Agent()
        fly(from: Self.slot(on: screen), to: bar, on: screen, up: false, still, drop: agent != nil) { _, _ in
            NSApp.applicationIconImage = nil
        }
    }

    /// A longer way, to the Dock on another screen, takes a little more time.
    nonisolated static func pace(from a: CGRect, to b: CGRect) -> Double {
        min(1.5, pow(max(1, hypot(a.midX - b.midX, a.midY - b.midY) / 1200), 0.4))
    }
    /// The screens it can be seen on along the way, with room for its size.
    nonisolated static func crossed(_ screens: [CGRect], from a: CGRect, to b: CGRect) -> [CGRect] {
        screens.filter { screen in
            (0...60).contains { i in
                let part = Double(i) / 60, at = CGPoint(x: a.midX + (b.midX - a.midX) * part, y: a.midY + (b.midY - a.midY) * part)
                // Its way is a little bent, and the pill hangs below it.
                return screen.insetBy(dx: -160, dy: -80).contains(at)
            }
        }
    }

    private func fly(from slot: CGRect, to bar: CGRect, on screen: NSScreen, up: Bool, _ agent: Agent, drop: Bool, _ carry: @escaping (CGSize, Bool) -> Void) {
        turn += 1
        let mine = turn
        panels.forEach { $0.close() }
        panels = []
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if up { NSApp.applicationIconImage = Self.emptySlot }
            return carry(.zero, true)
        }
        let start = FlightStart(), pace = Self.pace(from: slot, to: bar)
        func inside(_ r: CGRect, _ frame: CGRect) -> CGPoint { CGPoint(x: r.midX - frame.minX, y: frame.maxY - r.midY) }
        // One for each screen on the way. A window can be cut off where its screen ends.
        let panels = Self.crossed(NSScreen.screens.map(\.frame), from: slot, to: bar).map { frame in
            let panel = FloatingPanel(size: frame.size)
            panel.level = .flight
            panel.ignoresMouseEvents = true
            panel.setFrameOrigin(frame.origin)
            let view = NSHostingView(rootView: FlightView(
                slot: inside(slot, frame), hole: slot.width, bar: inside(bar, frame), size: bar.size, up: up, agent: agent, drop: drop, pace: pace, start: start
            ))
            view.sizingOptions = []
            panel.contentView = view
            return panel
        }
        self.panels = panels
        // Glass and light need a moment to appear, so the real one is made now.
        if up { carry(.zero, false) }
        for panel in panels {
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
        }
        CATransaction.flush()
        // The drop lies over the icon now, so nobody sees its place get empty. Later it
        // would hold up the flight for a moment.
        if up { NSApp.applicationIconImage = Self.emptySlot }
        let began = Date.now
        start.at = began
        Task {
            func gone() -> Double { Date.now.timeIntervalSince(began) / pace }
            try? await Task.sleep(for: .seconds(((up ? Self.handover : FlightPose.duration(up)) - gone()) * pace))
            guard mine == turn else { return }
            guard up else {
                carry(.zero, true)
                // The drop in the icon takes over from the one that flew.
                try? await Task.sleep(for: .milliseconds(50))
                await NSAnimationContext.runAnimationGroup {
                    $0.duration = 0.12
                    for panel in panels { panel.animator().alphaValue = 0 }
                }
                panels.forEach { $0.close() }
                if mine == turn { self.panels = [] }
                return
            }
            let frame = screen.frame, end = inside(bar, frame)
            var seen = true
            while mine == turn, gone() < FlightPose.duration(up) {
                let at = FlightPose(seconds: gone(), up: true, slot: inside(slot, frame), hole: slot.width, bar: end, target: bar.size, drop: drop).at
                carry(CGSize(width: at.x - end.x, height: end.y - at.y), true)
                if seen {
                    seen = false
                    for panel in panels { panel.alphaValue = 0 }
                }
                try? await Task.sleep(for: .milliseconds(6))
            }
            panels.forEach { $0.close() }
            if mine == turn {
                self.panels = []
                carry(.zero, true)
            }
        }
    }

    /// Where the drop lies in our Dock icon, on whichever screen the Dock is. Without
    /// one, below the bottom edge.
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
                return NSScreen.screens.contains { $0.frame.insetBy(dx: -40, dy: -40).contains(point) }
                    ? CGRect(x: point.x - wide / 2, y: point.y - wide / 2, width: wide, height: wide) : edge
            }
        }
        return edge
    }

    /// The icon while the drop is out: its place is empty.
    private static let emptySlot: NSImage? = {
        let renderer = ImageRenderer(content: Slot.empty(1024))
        renderer.scale = 0.25
        return renderer.nsImage
    }()
    /// The drop as it is in the icon, down to the light in it.
    static let ball: NSImage? = {
        let renderer = ImageRenderer(content: Slot.inIcon(512))
        renderer.scale = 1
        return renderer.nsImage
    }()
}

/// Where it is and what it looks like at a moment of the flight.
struct FlightPose {
    let at: CGPoint
    let size: CGSize
    let glass: Double
    let ink: Double
    let opacity: Double
    let blur: Double
    let shear: Double

    static func duration(_ up: Bool) -> Double { up ? 0.65 : 0.50 }

    init(seconds: Double, up: Bool, slot: CGPoint, hole: CGFloat, bar: CGPoint, target: CGSize, drop: Bool) {
        let t = max(0, seconds)
        let start = up ? slot : bar, end = up ? bar : slot
        let dx = end.x - start.x, dy = end.y - start.y

        // Settle on the exact point before swapping windows.
        let tail = min(1, max(0, (Self.duration(up) - t - 0.032) / 0.08))
        let weight = tail * tail * (3 - 2 * tail)

        // Each axis has its own spring. Velocity is in trips per second.
        func spring(_ response: Double, _ damping: Double, _ velocity: Double) -> Double {
            if t == 0 { return 0 }
            let w = 2 * Double.pi / response
            let decay = damping * w, frequency = w * sqrt(1 - damping * damping)
            let wave = cos(frequency * t) + (decay - velocity) / frequency * sin(frequency * t)
            return max(0, 1 - weight * exp(-decay * t) * wave)
        }
        let x = up ? spring(0.416, 0.885, 5.94) : spring(0.367, 0.899, -1.86)
        let y = up ? spring(0.434, 0.861, 1.25) : spring(0.354, 0.903, 2.76)
        at = tail == 0 ? end : CGPoint(x: start.x + dx * x, y: start.y + dy * y)

        // Interpolate in milliseconds, independent of the refresh rate.
        func track(_ keys: [(Double, Double)]) -> Double {
            let ms = t * 1000
            var (a, value) = keys[0]
            for (b, next) in keys.dropFirst() {
                if ms <= b { return value + (next - value) * (ms - a) / (b - a) }
                (a, value) = (b, next)
            }
            return value
        }

        let swell, spread, flat, slant: Double
        if up {
            swell = track([(0, 1), (17, 1.28), (33, 1.6)])
            spread = track([(0, 0), (67, 0), (83, 0.025), (100, 0.10), (150, 0.475),
                            (200, 0.805), (217, 0.895), (233, 0.95), (267, 1.01),
                            (300, 1.034), (333, 1.037), (400, 1.018), (483, 1)])
            flat = track([(0, 0), (83, 0), (100, 0.27), (117, 0.85), (133, 1)])
            glass = track([(0, 0), (67, 0), (100, 0.35), (133, 1)])
            ink = track([(0, 0), (167, 0), (183, 0.22), (200, 0.52), (233, 0.9), (300, 1)])
            opacity = track([(0, 1), (17, 0.94), (50, 0.63), (83, 0.32), (100, 0.3),
                             (150, 0.5), (183, 0.53), (217, 0.86), (233, 1)])
            blur = track([(0, 0), (17, 3), (33, 8.5), (100, 10), (150, 7), (183, 4), (217, 0)])
            slant = track([(0, 0), (33, 0.2), (100, 0.2), (133, 0.08), (183, 0.05), (217, 0)])
        } else {
            swell = track([(0, 1.57), (167, 1.57), (200, 1.42), (233, 1.2), (283, 1)])
            spread = track([(0, 1), (17, 0.94), (50, 0.625), (83, 0.36), (117, 0.18),
                            (150, 0.08), (183, 0.03), (217, 0)])
            flat = track([(0, 1), (83, 1), (117, 0.65), (167, 0)])
            glass = flat
            ink = track([(0, 1), (17, 0.9), (33, 0.45), (50, 0)])
            opacity = track([(0, 1), (17, 0.94), (50, 0.43), (83, 0.31), (117, 0.45),
                             (150, 0.76), (200, 1)])
            blur = track([(0, 0), (17, 0.6), (33, 2), (50, 10.5), (83, 10), (133, 7),
                          (183, 3), (250, 0)])
            slant = track([(0, 0), (17, 0), (50, 0.16), (167, 0.16), (217, 0.09), (267, 0)])
        }

        let diameter = hole * swell
        let width = diameter + (target.width - diameter) * spread
        let height = diameter + (target.height - diameter) * flat
        size = spread == 1 ? target : CGSize(width: width, height: drop ? width : height)
        // Only the sides lean. The line of type stays level.
        shear = slant * max(-1, min(1, 2.4 * dx * dy / max(1, dx * dx + dy * dy)))
    }
}

/// Set once the first picture is on the screen, so that no part of the way is lost
/// while the window is still being made.
@MainActor @Observable
final class FlightStart {
    var at: Date?
}

struct FlightView: View {
    let slot: CGPoint
    /// How wide the drop is in the icon.
    let hole: CGFloat
    let bar: CGPoint
    let size: CGSize
    let up: Bool
    let agent: Agent
    /// The drop with its pill, or the bar.
    let drop: Bool
    let pace: Double
    let start: FlightStart

    var body: some View {
        TimelineView(.animation) { clock in
            let seconds = start.at.map { clock.date.timeIntervalSince($0) / pace } ?? 0
            let pose = FlightPose(seconds: seconds, up: up, slot: slot, hole: hole, bar: bar, target: size, drop: drop)
            ZStack {
                if drop {
                    // Its top edge stays under the drop.
                    Pill(agent: agent, flies: true)
                        .fixedSize()
                        .scaleEffect(0.4 + 0.6 * pose.ink, anchor: .top)
                        .opacity(pose.ink)
                        .frame(width: 440, height: 80, alignment: .top)
                        .position(x: pose.at.x, y: pose.at.y + pose.size.height / 2 + Bar.gap + 40)
                }
                thing(pose).position(pose.at)
            }
        }
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func thing(_ pose: FlightPose) -> some View {
        let width = pose.size.width, height = pose.size.height
        // Blurred more along the way than across it.
        let squeeze = 1 / (1 + pose.blur * 0.25)
        return ZStack {
            Group {
                if drop {
                    Presence(phase: agent.phase, level: { 0 }, rate: 120, calm: 1 - pose.glass)
                } else {
                    // Real glass takes a moment to appear, and by then this is over.
                    Bar.Words(agent: agent).opacity(pose.ink)
                        .frame(width: size.width, height: size.height)
                        // Still some of the drop's blue until the words are there, or it would
                        // be lost on a dark screen.
                        .background(Color(red: 0.46, green: 0.56, blue: 0.68).mix(with: Color(white: 0.24), by: pose.ink).opacity(0.86), in: .capsule)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
                }
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(x: width / size.width, y: height / size.height)
            .opacity(pose.glass)
            // Near the Dock it is the very drop of the icon.
            if pose.glass < 1, let ball = Flight.ball {
                Image(nsImage: ball).resizable().interpolation(.high)
                    .frame(width: width / Slot.drop, height: height / Slot.drop)
                    .opacity(1 - pose.glass)
            }
        }
        .frame(width: width, height: height)
        .scaleEffect(y: squeeze)
        .blur(radius: pose.blur * squeeze)
        .scaleEffect(y: 1 / squeeze)
        .transformEffect(CGAffineTransform(a: 1, b: 0, c: pose.shear, d: 1, tx: -pose.shear * height / 2, ty: 0))
        .opacity(max(pose.opacity, 0.68 * pose.glass))
    }
}
