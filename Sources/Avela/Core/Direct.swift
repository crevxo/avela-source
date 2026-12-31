import AppKit

/// Events for one window, without borrowing the person's pointer.
struct Direct: Equatable, Sendable {
    let window: Hands.Window
    let action: Step.Action
    let point: CGPoint
    let end: CGPoint?
    let distance: Int
    let app: String
    let menu: Bool
    var needsMouse = false

    struct Attempt {
        let turn: Int, route: Direct, effect: Step.Effect, look: Int?
        var item = ""

        func failed(on next: Direct, turn: Int, seen: Int?) -> Bool {
            self.turn == turn && !route.menu && !route.needsMouse && look != nil && look == seen && next.repeats(route)
        }
    }

    static func canDrag(_ start: Hands.Window, to end: Hands.Window?, app: String, effect: Step.Effect) -> Bool {
        start == end && !start.desktop && app != "com.apple.finder" && effect != .move && effect != .delete
    }

    func repeats(_ last: Direct) -> Bool {
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) <= 5 }
        return app == last.app && window == last.window && action == last.action && distance == last.distance
            && near(point, last.point) && near(end ?? point, last.end ?? last.point)
    }

    private typealias SetLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setLocation: SetLocation? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(library, "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetLocation.self)
    }()
    static var available: Bool { setLocation != nil }

    static func local(_ point: CGPoint, in frame: CGRect, flipped: Bool = false) -> CGPoint {
        let y = point.y - frame.minY
        return CGPoint(x: point.x - frame.minX, y: flipped ? frame.height - y : y)
    }

    private func post(_ event: CGEvent, at p: CGPoint) {
        event.location = p
        Self.setLocation?(event, Self.local(p, in: window.frame))
        for field: CGEventField in [.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            event.setIntegerValueField(field, value: Int64(window.id))
        }
        event.setIntegerValueField(.eventSourceUserData, value: Hands.mark)
        event.postToPid(window.owner)
    }

    func send(pointer: Pointer?, covered: Bool = false, verify: Hands.Verify? = nil, check: () throws -> Void, onTarget: () -> Bool) async throws {
        func post(_ event: CGEvent, at point: CGPoint) {
            verify?(window, window.owner)
            self.post(event, at: point)
        }
        var number = 0, began = false
        func event(_ type: NSEvent.EventType, at p: CGPoint, count: Int = 0) throws -> CGEvent {
            let local = Self.local(p, in: window.frame, flipped: true)
            number += 1
            guard let event = NSEvent.mouseEvent(with: type, location: local,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                context: nil, eventNumber: number, clickCount: count, pressure: 1)?.cgEvent
            else { throw Trouble("Couldn't make a mouse event.") }
            return event
        }
        func next(beforeDown: Bool = false) async throws {
            try await Task.sleep(for: .milliseconds(18))
            do {
                try check()
                if beforeDown {
                    guard onTarget(), covered || Hands.window(at: point) == window else { throw Hands.Shared("The target changed.") }
                    try check()
                }
            } catch is Hands.Shared where began { throw Hands.Shared("The step ran partway. Check the result.", began: true) }
        }
        try check()
        post(try event(.mouseMoved, at: point), at: point)
        if action == .move { return }
        try await next(beforeDown: true)
        if action == .scroll {
            var left = distance
            while left != 0 {
                let part = max(-120, min(120, left))
                guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                          wheel1: Int32(-part), wheel2: 0, wheel3: 0)
                else { throw Trouble("Couldn't scroll.") }
                // A scroll doesn't know its window by itself, and AppKit drops it then.
                if let field = CGEventField(rawValue: 51) { wheel.setIntegerValueField(field, value: Int64(window.id)) }
                post(wheel, at: point)
                began = true
                left -= part
                if left != 0 { try await next() }
            }
        } else if let end {
            let back = try event(.leftMouseDragged, at: point)
            let release = try event(.leftMouseUp, at: point, count: 1)
            post(try event(.leftMouseDown, at: point, count: 1), at: point)
            began = true
            do {
                let steps = max(3, Int(Hands.glideTime(hypot(end.x - point.x, end.y - point.y)) / 0.018))
                for i in 1...steps {
                    try await next()
                    let part = Double(i) / Double(steps)
                    let p = CGPoint(x: point.x + (end.x - point.x) * part, y: point.y + (end.y - point.y) * part)
                    await pointer?.follow(p)
                    try check()
                    post(try event(.leftMouseDragged, at: p), at: p)
                }
                try await next()
                guard covered || Hands.window(at: end) == window else { throw Hands.Shared("The drop target changed.", began: true) }
                try check()
                post(try event(.leftMouseUp, at: end, count: 1), at: end)
            } catch {
                post(back, at: point)
                post(release, at: point)
                await pointer?.follow(point)
                if error is Hands.Shared { throw Hands.Shared("The drag was released at its start.", began: true) }
                throw error
            }
        } else {
            let right = action == .rightClick
            for count in 1...(action == .doubleClick ? 2 : 1) {
                if count == 2 { try await next(beforeDown: true) }
                let down = try event(right ? .rightMouseDown : .leftMouseDown, at: point, count: count)
                let up = try event(right ? .rightMouseUp : .leftMouseUp, at: point, count: count)
                post(down, at: point)
                began = true
                defer { post(up, at: point) }
                try await next()
            }
        }
    }
}
