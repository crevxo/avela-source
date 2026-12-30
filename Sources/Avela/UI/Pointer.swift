import SwiftUI

/// Avela's own pointer. It shows where it is about to act, while the real one
/// stays with the person.
@MainActor
final class Pointer {
    private static let size = CGSize(width: 44, height: 44)
    /// Where the tip is inside the window, from the top left.
    private static let tip = CGPoint(x: 12, y: 10)
    private let panel = FloatingPanel(size: size)
    private let state = State()
    private var watch: Task<Void, Never>?
    private var window: Hands.Window?
    private var spot = CGPoint.zero
    private var rest: Task<Void, Never>?
    /// The middle of the drop, in screen points. The pointer comes out of it.
    var home: () -> CGPoint? = { nil }

    @Observable final class State { var pressed = false; var shown = false }

    init() {
        let view = NSHostingView(rootView: PointerView(state: state))
        view.sizingOptions = []
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.level = .pointer
    }

    /// Glides to a point in global points from the top left.
    func go(to point: CGPoint, in window: Hands.Window? = nil) async {
        rest?.cancel()
        watch?.cancel()
        self.window = window
        let top = NSScreen.screens[0].frame.maxY
        let end = CGPoint(x: point.x - Self.tip.x, y: top - point.y - Self.size.height + Self.tip.y)
        if window == nil, !panel.isVisible {
            let mouse = home() ?? NSEvent.mouseLocation
            panel.setFrameOrigin(CGPoint(x: mouse.x - Self.tip.x, y: mouse.y - Self.size.height + Self.tip.y))
            panel.orderFrontRegardless()
            state.shown = true
        }
        let start = panel.frame.origin
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let time = still || !panel.isVisible ? 0 : Hands.glideTime(hypot(end.x - start.x, end.y - start.y))
        let began = ContinuousClock.now
        while time > 0, !Task.isCancelled {
            let part = began.duration(to: .now) / .seconds(time)
            if part >= 1 { break }
            let eased = 1 - pow(1 - part, 3)
            let x = start.x + (end.x - start.x) * eased
            let y = start.y + (end.y - start.y) * eased
            follow(CGPoint(x: x + Self.tip.x, y: top - y - Self.size.height + Self.tip.y))
            try? await Task.sleep(for: .milliseconds(7))
        }
        guard !Task.isCancelled else { return }
        follow(point)
        if window != nil {
            watch = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(60))
                    if !Task.isCancelled { follow(spot) }
                }
            }
        }
    }
    func follow(_ point: CGPoint) {
        spot = point
        var point = point
        if let window {
            guard let current = window.current else { panel.orderOut(nil); return }
            point.x += current.frame.minX - window.frame.minX
            point.y += current.frame.minY - window.frame.minY
            guard Hands.window(at: point) == current else { panel.orderOut(nil); return }
        }
        state.shown = true
        panel.setFrameOrigin(CGPoint(x: point.x - Self.tip.x, y: NSScreen.screens[0].frame.maxY - point.y - Self.size.height + Self.tip.y))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    func press() {
        state.pressed = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            state.pressed = false
        }
    }
    /// It stays between steps and leaves soon after the work ends.
    func leave(after seconds: Double = 0.7) {
        rest?.cancel()
        guard state.shown else { watch?.cancel(); return }
        rest = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            watch?.cancel()
            state.shown = false
            try? await Task.sleep(for: .milliseconds(180))
            if !state.shown { panel.orderOut(nil) }
        }
    }
}

private struct PointerView: View {
    let state: Pointer.State
    var body: some View {
        Arrow()
            .fill(Color(white: 0.05))
            .stroke(.white, style: .init(lineWidth: 1.6, lineJoin: .round))
            .frame(width: 16, height: 19)
            .shadow(color: .black.opacity(0.35), radius: 2.5, y: 1.5)
            .scaleEffect(state.pressed ? 0.6 : 1, anchor: .topLeading)
            .offset(x: 12, y: 10)
            .frame(width: 44, height: 44, alignment: .topLeading)
            .opacity(state.shown ? 1 : 0)
            .animation(.easeOut(duration: 0.08), value: state.pressed)
            .animation(.easeOut(duration: 0.16), value: state.shown)
            .accessibilityHidden(true)
    }
}
private struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: r.minX, y: r.minY))
            $0.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.66))
            $0.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.36, y: r.minY + r.height * 0.74), control: CGPoint(x: r.minX + r.width * 0.55, y: r.minY + r.height * 0.62))
            $0.addLine(to: CGPoint(x: r.minX + r.width * 0.06, y: r.maxY))
            $0.closeSubpath()
        }
    }
}
