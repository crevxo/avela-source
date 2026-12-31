import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Moves the pointer and presses keys. Stopping throws CancellationError, after
/// everything that was held down is let go.
final class Hands: @unchecked Sendable {
    /// Marks our own events, so they aren't taken for the person's.
    static let mark: Int64 = 0x486F_7665_72

    static var allowed: Bool { AXIsProcessTrusted() }
    static func ask() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    let takeover: Takeover
    let background: Bool
    // A confined trial may only post directly to its own helper. The verifier
    // ends the process on a mismatch, including during deferred releases.
    typealias Verify = @Sendable (Window?, pid_t?) -> Void
    private let verify: Verify?
    private var taskWindow: Window?
    var window: Window? {
        get { appLock.withLock { taskWindow } }
        set { appLock.withLock { taskWindow = newValue } }
    }
    var separate: Bool { window.map { Self.front?.processIdentifier != $0.owner } ?? false }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var foreground: Set<String> = []
    private func needsFront(_ window: Window) -> Bool {
        Self.lock.withLock { Self.foreground.contains(window.name) }
    }
    private func aimed(at point: CGPoint) -> Window? {
        guard let window else { return Self.window(at: point) }
        guard window.frame.contains(point), window.current == window else { return nil }
        // A menu or a bubble that is open over it is a window of its own.
        return window.pops.first { $0.frame.contains(point) } ?? window
    }

    private let source: CGEventSource?
    /// An app that was opened and wasn't in front yet. Steps run one at a time.
    private let appLock = NSLock()
    private var pendingApp: (pid: pid_t, at: ContinuousClock.Instant)?
    private var slow: (pid: pid_t, at: ContinuousClock.Instant)? {
        get { appLock.withLock { pendingApp } }
        set { appLock.withLock { pendingApp = newValue } }
    }

    init(takeover: Takeover = Takeover(), background: Bool = false, window: Window? = nil, verify: Verify? = nil) {
        self.verify = verify
        self.takeover = takeover
        self.background = background
        taskWindow = window
        // A private state keeps keys the person is holding out of our shortcuts.
        source = CGEventSource(stateID: .privateState)
        source?.userData = Self.mark
        // By default macOS ignores the real mouse and keyboard briefly after such an event.
        source?.localEventsSuppressionInterval = 0
    }

    // MARK: Doing

    /// Returns a sentence for the AI when there is something to tell it. `sure`
    /// means that the person said yes to this step.
    func perform(_ step: Step, on area: CGRect, sure: Bool = false, quick: Bool = false,
                 focus: Focus? = nil, since: Int? = nil, aim: Aim? = nil, real: Bool = false, drawn: Pointer? = nil,
                 stop: @escaping @Sendable () -> Bool) async throws -> String? {
        if let verify {
            verify(window, window?.owner)
            guard [.click, .doubleClick, .rightClick, .scroll, .type].contains(step.action),
                  !real, step.action == .type || (aim?.route?.menu == false && aim?.route?.needsMouse == false)
            else { throw Trouble("This trial requires direct events.") }
        }
        if step.action.draws { return nil }
        try check(stop)
        let acts = since ?? takeover.mouse.acts
        if step.action == .open { return try await open(step.text ?? "", quick, acts, stop) }
        if step.action == .wait {
            try await pause(1, stop)
            return nil
        }
        guard Self.allowed else {
            throw Trouble("Avela can't use the mouse and keyboard yet. Allow it in System Settings under Accessibility.")
        }
        if let window {
            let keys = step.action == .press || step.action == .type
            guard window.current == window else { throw Shared("The task window changed.") }
            let direct = !window.inFront
            // Only a background step needs to decide whether to borrow the foreground.
            let share = direct && (real || aim?.route?.needsMouse == true || step.action == .window
                || needsFront(window) || (keys && !window.isActive))
            if verify != nil && (share || !direct) { throw Trouble("This step would require the foreground.") }
            if share {
                let document = Self.document(in: window)
                return try await borrow(window, stop) { acts in
                    guard Self.document(in: window) == document, aim == nil || self.danger(step, on: area) == aim
                    else { throw Shared("The target changed.") }
                    return try await self.execute(step, area, sure, quick, focus, acts, aim, real, drawn, false, stop)
                }
            }
            return try await execute(step, area, sure, quick, focus, acts, aim, real, drawn, direct, stop)
        }
        return try await execute(step, area, sure, quick, focus, acts, aim, real, drawn, false, stop)
    }

    private func execute(_ step: Step, _ area: CGRect, _ sure: Bool, _ quick: Bool, _ focus: Focus?,
                         _ acts: Int, _ aim: Aim?, _ real: Bool, _ drawn: Pointer?, _ direct: Bool,
                         _ stop: @escaping @Sendable () -> Bool) async throws -> String? {
        var place = Self.point(step.x, step.y, on: area)
        if step.action == .scroll, place == nil, let frame = window?.frame ?? Windows.inUse() { place = CGPoint(x: frame.midX, y: frame.midY) }
        switch step.action {
        case .move, .click, .doubleClick, .rightClick, .drag, .scroll:
            let spot = try needed(place)
            let before = step.action == .click ? Self.menu(at: spot, in: self.window) : nil
            let expected = aim ?? danger(step, on: area, at: spot)
            let route = expected.route
            guard let route, aimed(at: spot) == route.window else { throw Shared("The window changed.") }
            if route.menu, danger(step, on: area) != expected { throw Shared("The menu changed.") }
            if !real, !route.needsMouse {
                func watch() throws {
                    try check(stop)
                    if direct {
                        guard route.window.current == route.window, self.window?.inFront == false else { throw Shared("The window changed.") }
                    } else if self.window?.inFront == false || takeover.mouse.acts != acts || busy(pointer: false) {
                        throw Shared("The pointer step was interrupted.")
                    }
                }
                try watch()
                if route.menu {
                    if try direct || !Self.pressMenu(route, check: watch) {
                        guard Direct.available else { throw Shared("The menu could not be pressed.") }
                        try await route.send(pointer: drawn, covered: direct, verify: verify, check: watch) {
                            danger(step, on: area) == expected
                        }
                    }
                } else {
                    if !direct, ![.move, .scroll].contains(step.action) {
                        try await bringForward(at: spot, stop, watching: watch)
                        guard Self.window(at: spot) == route.window,
                              route.end.map({ Self.window(at: $0) == route.window }) ?? true
                        else { throw Shared("The window changed.") }
                    }
                    try await route.send(pointer: drawn, covered: direct, verify: verify, check: watch) {
                        step.action == .scroll || danger(step, on: area) == expected
                    }
                    if direct, step.action == .click { try await focusField(at: spot, stop) }
                }
            } else {
                try await pointer(step, spot, area, acts, expected, stop)
                if let end = route.end, !stop() { await drawn?.follow(end) }
            }
            return await Self.menuNote(before, stop) { Self.menu(at: spot, in: self.window) }
        case .press:
            if let aim, danger(step, on: area) != aim { throw Shared("The key target changed.") }
            try await press(step.text ?? "", focus ?? Self.destination(in: window), acts, direct, stop)
        case .type:
            if let aim, danger(step, on: area) != aim { throw Shared("The field changed.") }
            try await type(step.text ?? "", sure ? aim?.effect ?? step.effect : .none, focus ?? Self.destination(in: window), acts, direct, stop)
        case .window:
            try ready(acts, quick, stop)
            // Or it would move the window of the app before.
            if let focus, focus.pid == nil || focus.pid != Self.front?.processIdentifier { throw Shared("The foreground app changed.") }
            if let slow, slow.at.duration(to: .now) < .seconds(10), Self.front?.processIdentifier != slow.pid {
                throw Trouble("The app that was opened isn't in front yet, so no window was moved. Look again first.")
            }
            slow = nil
            return try await Windows.arrange(Windows.Place(rawValue: step.text ?? "") ?? .full, of: focus?.pid, target: window)
        case .screenshot, .open, .wait, .password, .screen, .include, .later, .remember, .forget, .chats, .chat, .copy, .reply, .picture, .openChat, .note, .sketch, .arrow, .clear:
            break
        }
        return nil
    }

    /// From 0...1000 to global points. Stays on the screen's last pixel at 1000,
    /// because the next one belongs to the screen beside it.
    static func point(_ x: Double?, _ y: Double?, on area: CGRect) -> CGPoint? {
        guard let x, let y else { return nil }
        func along(_ value: Double, _ start: Double, _ length: Double) -> Double {
            start + max(0, min(length - 1, value / 1000 * length))
        }
        return CGPoint(x: along(x, area.minX, area.width), y: along(y, area.minY, area.height))
    }
    private func needed(_ point: CGPoint?) throws -> CGPoint {
        guard let point else { throw Trouble("That step needs a position on the screen.") }
        return point
    }

    private func check(_ stop: () -> Bool) throws {
        if stop() || Task.isCancelled { throw CancellationError() }
    }
    /// Sleeps in short pieces, so stopping never waits long.
    private func pause(_ seconds: Double, _ stop: () -> Bool, watching: () throws -> Void = {}) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        try check(stop)
        while true {
            let left = ContinuousClock.now.duration(to: end)
            if left <= .zero { return }
            try await Task.sleep(for: min(left, .milliseconds(20)))
            try check(stop)
            try watching()
        }
    }

    // MARK: Mouse

    private func mouse(_ kind: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, count: Int64 = 0) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: point, mouseButton: button)
        else { return }
        if count > 0 { event.setIntegerValueField(.mouseEventClickState, value: count) }
        post(event, [])
    }
    private func post(_ event: CGEvent, _ flags: CGEventFlags, to pid: pid_t? = nil) {
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        verify?(window, pid)
        if let pid { return event.postToPid(pid) }
        event.post(tap: .cghidEventTap)
    }

    enum Speed: String, CaseIterable {
        case relaxed = "Relaxed", fast = "Fast", instant = "Instant"
        static var chosen: Speed {
            get { UserDefaults.standard.string(forKey: "mouse").flatMap(Speed.init) ?? .fast }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "mouse") }
        }
    }
    /// How long the pointer is on its way.
    static func glideTime(_ distance: Double, _ speed: Speed = .chosen) -> Double {
        guard distance >= 1 else { return 0 }
        return switch speed {
        case .relaxed: min(0.32, 0.16 + distance / 8000)
        case .fast: min(0.09, 0.035 + distance / 30000)
        case .instant: 0
        }
    }
    private func glide(to end: CGPoint, as kind: CGEventType = .mouseMoved, from: CGPoint? = nil, _ stop: () -> Bool, watching: () throws -> Void) async throws {
        let start = from ?? CGEvent(source: nil)?.location ?? end
        let time = Self.glideTime(hypot(end.x - start.x, end.y - start.y))
        let began = ContinuousClock.now
        while time > 0 {
            try check(stop)
            try watching()
            let part = began.duration(to: .now) / .seconds(time)
            if part >= 1 { break }
            let eased = 1 - pow(1 - part, 3)
            mouse(kind, CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased))
            try await Task.sleep(for: .milliseconds(8))
        }
        try check(stop)
        try watching()
        mouse(kind, end)
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var held: Bool {
        // Our own button-up may still be in the event queue.
        CGEventSource.buttonState(.hidSystemState, button: .left)
            || CGEventSource.buttonState(.hidSystemState, button: .right)
            || NSEvent.pressedMouseButtons & ~3 != 0
    }
    /// The person went first. The AI goes on from a new picture.
    struct Shared: LocalizedError {
        let errorDescription: String?
        /// Part of the step was done already.
        let began: Bool
        init(_ words: String, began: Bool = false) { (errorDescription, self.began) = (words, began) }
    }
    func busy(pointer: Bool) -> Bool {
        takeover.mouse.turn(at: now, held: held, pointer: pointer) == .wait
    }

    /// Input can arrive after the session checked.
    @discardableResult
    private func ready(_ acts: Int, _ quick: Bool, _ stop: () -> Bool) throws -> Mouse {
        try check(stop)
        let mouse = takeover.mouse
        guard mouse.acts == acts, mouse.turn(at: now, held: held, pointer: !quick) == .ready else {
            throw Shared("The screen may have changed.")
        }
        return mouse
    }

    private func pointer(_ step: Step, _ point: CGPoint, _ area: CGRect, _ acts: Int, _ expected: Aim, _ stop: () -> Bool) async throws {
        let borrowed = try ready(acts, false, stop)
        func checkPointer() throws {
            try check(stop)
            if takeover.mouse.changes != borrowed.changes || held { throw Shared("The pointer step didn't finish.") }
        }
        try checkPointer()
        func checkTarget(began: Bool = false) throws {
            guard Self.window(at: point) == expected.route?.window, danger(step, on: area, at: point) == expected else { throw Shared("The target changed.", began: began) }
            do { try checkPointer() }
            catch is Shared where began { throw Shared("Only the first click ran.", began: true) }
        }
        if let window, !window.inFront { throw Shared("The window changed.") }
        if step.action != .scroll && step.action != .move {
            try await bringForward(at: point, stop, watching: checkPointer)
        }
        let home = CGEvent(source: nil)?.location
        try checkPointer()
        defer {
            // Back to where it was, plus the way the person moved it meanwhile. Not in
            // the middle of a drag of theirs.
            let current = takeover.mouse
            if let home, !held { giveBack(CGPoint(x: home.x + current.x - borrowed.x, y: home.y + current.y - borrowed.y)) }
        }
        if step.action == .move {
            try await glide(to: point, stop, watching: checkPointer)
            return
        }
        if step.action == .drag {
            let end = try needed(Self.point(step.tx, step.ty, on: area))
            try await glide(to: point, stop, watching: checkPointer)
            try await pause(0.03, stop, watching: checkPointer)
            try checkTarget()
            guard let destination = expected.places.last?.window else { throw Shared("No drop target.") }
            try await drag(from: point, to: end, destination: destination, stop, watching: checkPointer)
        } else {
            mouse(.mouseMoved, point)
            // Some controls only take a click after they noticed the pointer.
            try await pause(0.008, stop)
            try checkTarget()
            if step.action == .scroll {
                try await scroll(step.dy ?? 0, stop, changes: borrowed.changes)
            } else {
                let button: CGMouseButton = step.action == .rightClick ? .right : .left
                try await click(point, button, count: 1, stop)
                if step.action == .doubleClick {
                    try await pause(0.03, stop)
                    guard takeover.mouse.changes == borrowed.changes, !held else {
                        throw Shared("Only the first click ran.", began: true)
                    }
                    try checkTarget(began: true)
                    try await click(point, button, count: 2, stop)
                }
            }
        }
    }

    private func click(_ point: CGPoint, _ button: CGMouseButton, count: Int64, _ stop: () -> Bool) async throws {
        let left = button == .left
        let up = try release(point, button, count)
        mouse(left ? .leftMouseDown : .rightMouseDown, point, button, count: count)
        defer { post(up, []) }
        try await pause(0.014, stop)
    }

    private func release(_ point: CGPoint, _ button: CGMouseButton, _ count: Int64) throws -> CGEvent {
        guard let up = CGEvent(mouseEventSource: source, mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                               mouseCursorPosition: point, mouseButton: button) else { throw Trouble("Couldn't prepare a mouse release.") }
        up.setIntegerValueField(.mouseEventClickState, value: count)
        return up
    }

    private func giveBack(_ home: CGPoint) {
        CGWarpMouseCursorPosition(home)
        // Without this the real mouse would be stuck for a moment.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
    /// The first click in a window that isn't in use only brings it forward, and
    /// the app never hears of it. So bring it forward first.
    private func bringForward(at point: CGPoint, _ stop: () -> Bool, watching: () throws -> Void) async throws {
        guard let owner = Self.window(at: point)?.owner, let front = Self.front, owner != front.processIdentifier,
              let app = NSRunningApplication(processIdentifier: owner), app.activationPolicy == .regular
        else { return }
        let element = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(element, 0.25)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &hit) == .success, let hit,
           let window = Self.element(hit, kAXWindowAttribute) {
            try watching()
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        try watching()
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        for _ in 0..<20 where Self.front?.processIdentifier != owner { try await pause(0.02, stop, watching: watching) }
        try await pause(0.04, stop, watching: watching)
    }

    private func drag(from start: CGPoint, to end: CGPoint, destination: Window, _ stop: () -> Bool, watching: () throws -> Void) async throws {
        func watch() throws {
            if takeover.mouse.interrupted {
                throw Shared("The drag was released at its start.", began: true)
            }
        }
        let up = try release(start, .left, 1)
        takeover.beginDrag()
        try watching()
        mouse(.leftMouseDown, start, count: 1)
        do {
            try await pause(0.12, stop, watching: watch)
            try await glide(to: end, as: .leftMouseDragged, from: start, stop, watching: watch)
            // Give the target time to notice before letting go.
            try await pause(0.12, stop, watching: watch)
            guard Self.window(at: end) == destination else { throw Shared("The drop target changed.", began: true) }
            try check(stop)
            try watch()
        } catch {
            // Letting go halfway would drop it there. Back at the start, it stays where it was.
            mouse(.leftMouseDragged, start)
            post(up, [])
            throw error
        }
        up.location = end
        post(up, [])
    }

    private func scroll(_ distance: Int, _ stop: () -> Bool, changes: Int? = nil) async throws {
        var left = distance
        while left != 0 {
            try check(stop)
            if let changes, changes != takeover.mouse.changes {
                if left == distance { throw Shared("Nothing was scrolled.") }
                throw Shared("Scrolled partway.", began: true)
            }
            let part = max(-120, min(120, left))
            left -= part
            // The system counts up as positive.
            if let event = CGEvent(
                scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: Int32(-part), wheel2: 0, wheel3: 0
            ) { post(event, []) }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    // MARK: Keyboard

    private func key(_ code: CGKeyCode) throws -> (down: CGEvent, up: CGEvent) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { throw Trouble("Couldn't prepare the keys.") }
        return (down, up)
    }

    /// Two unnamed fields can look alike. Compare the controls themselves.
    struct Focus: @unchecked Sendable, Equatable {
        let pid: pid_t?
        let field: AXUIElement?
        var document: URL?
        func contains(_ point: CGPoint, in window: Window) -> Bool {
            guard let field, let parent = Hands.element(field, kAXWindowAttribute), window.holds(parent),
                  let frame = Scan.frame(field) else { return false }
            return frame.contains(point)
        }
    }
    static func destination(in window: Window? = nil) -> Focus {
        if let window { return Focus(pid: window.owner, field: focus(in: window), document: document(in: window)) }
        guard let pid = front?.processIdentifier, pid != getpid() else { return Focus(pid: nil, field: nil) }
        let field = focus(in: nil)
        guard front?.processIdentifier == pid else { return Focus(pid: nil, field: nil) }
        return Focus(pid: pid, field: field, document: document())
    }
    private func matches(_ focus: Focus, _ acts: Int, direct: Bool, writing: Bool) -> Bool {
        if let window {
            guard window.isActive,
                  !writing || focus.field != nil, focus == Self.destination(in: window) else { return false }
            let front = Self.front?.processIdentifier == window.owner
            return direct ? !front : (front && takeover.mouse.acts == acts && !held)
        }
        if let slow, focus.pid != slow.pid { return false }
        guard takeover.mouse.acts == acts, focus.pid != nil, !writing || focus.field != nil else { return false }
        guard focus == Self.destination(), takeover.mouse.acts == acts, !held else { return false }
        slow = nil
        return true
    }

    /// Only the key carries the flags. No modifier is ever held down.
    func screenshot(_ shortcut: Screenshot.Shortcut, send: (CGEventTapLocation, CGEvent) -> Void = { $1.post(tap: $0) }) throws {
        // A shortcut can arrive while another window is receiving direct keys.
        let pair = try Hands().key(shortcut.code)
        for event in [pair.down, pair.up] {
            event.flags = shortcut.flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.mark)
            verify?(window, nil)
            send(.cghidEventTap, event)
        }
    }

    private func press(_ text: String, _ focus: Focus, _ acts: Int, _ direct: Bool, _ stop: () -> Bool) async throws {
        var parts = try Steps.shortcut(text).components(separatedBy: "+")
        // "cmd++" splits into cmd and two empty parts.
        if parts.last == "" { parts = parts.dropLast(2) + ["+"] }
        let name = parts.removeLast()
        let command = parts.contains("cmd")
        let writes = Keys.named[name] == nil || name == "space"
        // One letter at a time is still typing, and so is pasting.
        let writing = (writes && !command && !parts.contains("ctrl")) || (command && name == "v") || (parts.contains("ctrl") && name == "y")
        func checkKeys() throws {
            guard matches(focus, acts, direct: direct, writing: writing || name == "return") else { throw Shared("The shortcut wasn't sent. Check the focus.") }
            try check(stop)
        }
        try checkKeys()
        if writing || name == "return" || (window != nil && focus.field != nil) { try refuseSecrets() }

        let code: CGKeyCode
        if let named = Keys.named[name] {
            code = named
        } else {
            let found = await MainActor.run { Keys.find(name, command: command) }
            guard let found else { throw Trouble("This keyboard has no key for \(name).") }
            code = found.code
            if found.shift, !parts.contains("shift") { parts.append("shift") }
        }
        try checkKeys()
        var flags = CGEventFlags()
        let pid = window != nil || writing || name == "return" ? focus.pid : nil
        var releases: [(CGEvent, CGEventFlags)] = []
        defer {
            for (up, flags) in releases.reversed() { post(up, flags, to: pid) }
        }
        for part in parts {
            guard let modifier = Keys.modifiers[part] else { continue }
            let pair = try key(modifier)
            releases.append((pair.up, flags))
            flags.formUnion(Keys.flags[modifier] ?? [])
            post(pair.down, flags, to: pid)
        }
        if !releases.isEmpty {
            try await pause(0.01, stop)
            try checkKeys()
        }
        if writing || name == "return" || (window != nil && focus.field != nil) { try refuseSecrets() }
        try checkKeys()
        let pair = try key(code)
        flags.formUnion(Keys.extra(code))
        try check(stop)
        post(pair.down, flags, to: pid)
        defer { post(pair.up, flags, to: pid) }
        try await pause(0.012, stop)
    }

    enum Piece: Equatable { case text(String), key(CGKeyCode) }
    /// Short runs of whole characters, with Return and Tab as real keys.
    /// macOS cuts off longer runs in a single event.
    static func pieces(_ text: String) -> [Piece] {
        var pieces: [Piece] = [], run = ""
        func flush() {
            if !run.isEmpty { pieces.append(.text(run)) }
            run = ""
        }
        for character in text {
            if character.isNewline || character == "\t" {
                flush()
                pieces.append(.key(CGKeyCode(character == "\t" ? kVK_Tab : kVK_Return)))
                continue
            }
            if run.utf16.count + character.utf16.count > 16 { flush() }
            run.append(character)
        }
        flush()
        return pieces
    }

    struct Reading: Equatable {
        let value: String?
        let length: Int
        let selection: NSRange?

        enum Delivery { case arrived, missing, unknown }
        func delivery(_ text: String, after: Reading?) -> Delivery {
            guard let after, !text.isEmpty else { return .unknown }
            let count = text.utf16.count
            if let value, let result = after.value {
                if let selection, selection.location >= 0, selection.length >= 0,
                   selection.location <= length, selection.length <= length - selection.location {
                    let expected = (value as NSString).replacingCharacters(in: selection, with: text)
                    if expected == result { return expected == value ? .unknown : .arrived }
                } else if after.length == length + count {
                    // Without a selection, the only change must be the insertion.
                    let prefix = value.commonPrefix(with: result)
                    if result == prefix + text + value.dropFirst(prefix.count) { return .arrived }
                }
                if self == after, !value.contains(text) { return .missing }
            } else if value == nil, after.value == nil {
                if after.length == length + count - (selection?.length ?? 0), after.length != length { return .arrived }
                if self == after, length == 0 || selection?.length == 0 { return .missing }
            }
            return .unknown
        }
    }

    private func reading(_ focus: Focus) throws -> Reading? {
        guard let field = focus.field, Self.writable.contains(Self.string(field, kAXRoleAttribute) ?? "") else { return nil }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard status == .success || status == .attributeUnsupported || status == .noValue,
              subrole as? String != kAXSecureTextFieldSubrole else { throw Trouble("Can't safely read this field.") }
        do { try refuseSecrets() } catch is Shared { return nil }
        guard focus == Self.destination(in: window) else { return nil }
        let value = Self.string(field, kAXValueAttribute)
        guard let length = value?.utf16.count ?? Self.value(field, kAXNumberOfCharactersAttribute) as? Int, (0...Int.max / 2).contains(length) else { return nil }
        var selection: NSRange?, range = CFRange()
        if let raw = Self.value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID(),
           AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0,
           range.location <= length, range.length <= length - range.location {
            selection = NSRange(location: range.location, length: range.length)
        }
        return Reading(value: value, length: length, selection: selection)
    }

    private func write(_ run: String, to pid: pid_t?) throws {
        let (down, up) = try key(0)
        let units = Array(run.utf16)
        for event in [down, up] {
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(event, [], to: pid)
        }
    }

    private func type(_ text: String, _ approved: Step.Effect, _ focus: Focus, _ acts: Int, _ direct: Bool,
                      _ stop: () -> Bool) async throws {
        var sent = 0
        func checkTyping() throws {
            try check(stop)
            guard matches(focus, acts, direct: direct, writing: true) else {
                throw Shared("Sent \(sent) of \(text.count) characters. Check the text in the intended field before typing only what is missing.", began: sent > 0)
            }
            try check(stop)
        }
        func safeField() throws {
            do { try refuseSecrets() }
            catch is Shared where sent > 0 { throw Shared("Some text was sent. Check the field before continuing.", began: true) }
        }
        try checkTyping()
        try safeField()
        var confirmed = false
        let pieces = Self.pieces(text)
        guard !pieces.contains(where: { if case .text(let run) = $0 { return run.utf16.count > 16 }; return false })
        else { throw Trouble("This text contains a character Avela can’t type safely.") }
        var index = 0
        while index < pieces.count {
            try checkTyping()
            try safeField()
            switch pieces[index] {
            case .text:
                var chunk = ""
                let before = window == nil ? nil : try reading(focus)
                while index < pieces.count, case .text(let run) = pieces[index] {
                    try safeField()
                    try checkTyping()
                    try write(run, to: focus.pid)
                    chunk += run
                    sent += run.count
                    index += 1
                    try await pause(direct ? 0.015 : 0.008, stop)
                }
                guard let window else { continue }
                let uncertain = Shared("Typing may be partial. Inspect the new picture before confirming or typing only what is missing. Never repeat the whole entry blindly.", began: true)
                guard let before else { throw uncertain }
                var delivery = Reading.Delivery.unknown, unchanged = true
                for delay in [0.06, 0.15, 0.3] {
                    try await pause(delay, stop)
                    try checkTyping()
                    delivery = before.delivery(chunk, after: try reading(focus))
                    unchanged = unchanged && delivery == .missing
                    if delivery == .arrived { break }
                }
                if delivery == .arrived { continue }
                guard direct, !confirmed, unchanged else { throw uncertain }
                _ = Self.lock.withLock { Self.foreground.insert(window.name) }
                // A delayed event can still arrive after activation. Never replay it.
                throw uncertain
            case .key(let code):
                index += 1
                if code == CGKeyCode(kVK_Return) {
                    let landing = Self.landing(on: "return", in: window)
                    let app = Self.effect(typing: "\n", in: window?.name ?? Self.front?.bundleIdentifier ?? "")
                    if confirmed || (approved != .none && index != pieces.count) || (landing != .none && landing != approved) || (app != .none && app != approved) {
                        throw Shared("Sent \(sent) characters. Check the field and request Return separately.", began: sent > 0)
                    }
                    confirmed = approved != .none
                }
                try safeField()
                try checkTyping()
                let pair = try key(code)
                post(pair.down, [], to: focus.pid)
                post(pair.up, [], to: focus.pid)
                sent += 1
                // These can move on to a password field or another app.
                try await pause(0.035, stop)
                try checkTyping()
                try safeField()
            }
        }
    }

    private func refuseSecrets() throws {
        if let pid = window?.owner ?? Self.front?.processIdentifier, pid != getpid() {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.25)
            // Some apps never say which field has the focus. macOS still tells of a password field.
            guard let focused = Self.element(element, kAXFocusedUIElementAttribute) else {
                if IsSecureEventInputEnabled() { throw Shared("Avela couldn’t check which field has focus.") }
                return
            }
            var role: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(focused, kAXSubroleAttribute as CFString, &role)
            guard result == .success || result == .attributeUnsupported || result == .noValue else {
                throw Shared("Avela couldn’t check whether this is a password field.")
            }
            if role as? String == kAXSecureTextFieldSubrole {
                throw Trouble("That's a password field. The person has to fill it in themselves.")
            }
        }
        if IsSecureEventInputEnabled() {
            throw Trouble("An app is protecting the keyboard, as password fields do. The person has to type this themselves.")
        }
    }

    /// A borrowed foreground lasts for one step, even on cancellation.
    private func borrow<T>(_ target: Window, _ stop: () -> Bool, action: (Int) async throws -> T) async throws -> T {
        while busy(pointer: true) { try await pause(0.03, stop) }
        let acts = takeover.mouse.acts
        let prior = Self.front
        let previous = prior.flatMap { Window.active($0.processIdentifier) }
        try ready(acts, false, stop)
        defer {
            if Self.front?.processIdentifier == target.owner, takeover.mouse.mayRestore(since: acts), previous != target {
                if let prior, prior.processIdentifier != target.owner { prior.activate() }
                else if let previous, target.inFront { try? previous.raise() }
            }
        }
        if !target.inFront {
            try target.raise()
            for _ in 0..<20 where !target.inFront { try await pause(0.025, stop) }
            try await pause(0.05, stop)
        }
        guard target.inFront, target.current == target else { throw Shared("The task window isn't in front.") }
        try ready(acts, false, stop)
        return try await action(acts)
    }

    // MARK: Apps

    private static var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    /// Opens a link in the app it belongs to and waits for that app. False without one.
    func show(_ url: URL, since acts: Int, stop: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return false }
        _ = try await launch(url, false, acts, stop)
        return true
    }

    private func launch(_ url: URL, _ quick: Bool, _ acts: Int, _ stop: () -> Bool) async throws -> NSRunningApplication {
        func open(activating: Bool) async throws -> NSRunningApplication {
            try check(stop)
            let setup = NSWorkspace.OpenConfiguration()
            setup.activates = activating
            if url.isFileURL { return try await NSWorkspace.shared.openApplication(at: url, configuration: setup) }
            return try await NSWorkspace.shared.open(url, configuration: setup)
        }
        if background {
            var prior = Self.front, input = takeover.mouse.acts
            let app: NSRunningApplication
            do { app = try await open(activating: false) }
            catch {
                try check(stop)
                guard url.isFileURL else { throw error }
                while busy(pointer: true) { try await pause(0.03, stop) }
                prior = Self.front
                input = takeover.mouse.acts
                app = try await open(activating: true)
            }
            defer {
                if let prior, Self.front == app, prior != app, takeover.mouse.mayRestore(since: input) { prior.activate() }
            }
            try await pause(0.15, stop)
            for attempt in 0..<60 {
                if let opened = Window.main(app.processIdentifier) {
                    try check(stop)
                    window = opened
                    return app
                }
                if attempt == 30, Self.front != app {
                    while busy(pointer: true) { try await pause(0.03, stop) }
                    try check(stop)
                    prior = Self.front
                    input = takeover.mouse.acts
                    app.activate()
                }
                try await pause(0.05, stop)
            }
            throw Trouble("The app opened without a usable window.")
        }
        try ready(acts, quick, stop)
        let app = try await open(activating: true)
        try check(stop)
        slow = (app.processIdentifier, .now)
        for _ in 0..<100 where Self.front?.processIdentifier != app.processIdentifier { try await pause(0.03, stop) }
        slow = Self.front?.processIdentifier == app.processIdentifier ? nil : (app.processIdentifier, .now)
        return app
    }
    /// A spoken command ignores motion alone.
    private func open(_ text: String, _ quick: Bool, _ acts: Int, _ stop: () -> Bool) async throws -> String? {
        if text.contains("/") || text.contains(":") {
            guard let url = Steps.web(text) else { throw Trouble("Only apps and https addresses can be opened.") }
            _ = try await launch(url, quick, acts, stop)
            return "Opened \(url.host() ?? "the page") in the browser."
        }
        let name = Self.clean(text)
        let url: URL
        if ["browser", "web browser", "default browser"].contains(name), let web = URL(string: "https://example.com"),
           let browser = NSWorkspace.shared.urlForApplication(toOpen: web) {
            url = browser
        } else {
            let apps = Self.apps()
            let found = Self.match(name, among: Array(apps.keys))
            guard let first = found.first, let app = apps[first] else {
                throw Trouble("There's no app called \(text) on this Mac.")
            }
            guard found.count == 1 else {
                throw Trouble("Several apps fit \(text): \(found.prefix(6).joined(separator: ", ")). Give the full name.")
            }
            url = app
        }
        // Opening it again would put it away, like a click in the Dock.
        if url.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL { return "That is you. You are open already." }
        let app = try await launch(url, quick, acts, stop)
        let title = url.deletingPathExtension().lastPathComponent
        if background { return "Opened \(title)." }
        return Self.front?.processIdentifier == app.processIdentifier
            ? "\(title) is in front." : "\(title) was opened but isn't in front yet."
    }

    /// Installed apps by name, and running ones that live somewhere else.
    private static func apps() -> [String: URL] {
        let files = FileManager.default
        var found: [String: URL] = [:]
        func add(_ folder: URL, deeper: Bool) {
            let items = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    let name = item.deletingPathExtension().lastPathComponent
                    if found[name] == nil { found[name] = item }
                } else if deeper, (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    add(item, deeper: false)
                }
            }
        }
        let home = files.homeDirectoryForCurrentUser.appending(path: "Applications").path
        for path in ["/Applications", "/System/Applications", home] { add(URL(filePath: path), deeper: true) }
        found["Finder"] = URL(filePath: "/System/Library/CoreServices/Finder.app")
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let name = app.localizedName, let url = app.bundleURL, found[name] == nil { found[name] = url }
        }
        return found
    }

    static func clean(_ name: String) -> String {
        var name = name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for ending in [".app", " app"] where name.hasSuffix(ending) { name.removeLast(ending.count) }
        return ["vs code": "visual studio code", "vscode": "visual studio code", "system preferences": "system settings"][name] ?? name
    }
    /// The app with that name, or else every app with those words in its name.
    static func match(_ name: String, among names: [String]) -> [String] {
        let wanted = clean(name)
        guard !wanted.isEmpty else { return [] }
        if let exact = names.first(where: { clean($0) == wanted }) { return [exact] }
        return names.filter { " \(clean($0)) ".contains(" \(wanted) ") }.sorted()
    }
    struct Window: Equatable, Sendable {
        let owner: pid_t, id: CGWindowID, frame: CGRect
        var desktop = false, menu = false
    }
    fileprivate struct Place: Equatable, Sendable {
        let window: Window?
        let role: String?, name: String?, frame: CGRect?
    }
    private func place(at point: CGPoint) -> Place {
        let window = aimed(at: point)
        let hit = hitTarget(at: point, in: window)
        let control = hit.flatMap(Self.control)
        return Place(window: window, role: control?.role, name: control?.name, frame: hit.flatMap { Scan.frame($0) })
    }

    /// In the background, some text fields take a click but not the cursor. Then they get it this way.
    private func focusField(at point: CGPoint, _ stop: () -> Bool) async throws {
        guard let window, let field = hitTarget(at: point, in: aimed(at: point)),
              Self.writable.contains(Self.string(field, kAXRoleAttribute) ?? "") else { return }
        try await pause(0.05, stop)
        if let now = Self.focus(in: window), CFEqual(now, field) { return }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try await pause(0.03, stop)
    }
    /// The control under a point. Values are never read, because they can be private.
    func target(at point: CGPoint) -> (role: String, name: String)? {
        hitTarget(at: point, in: aimed(at: point)).flatMap(Self.control)
    }
    private func hitTarget(at point: CGPoint, in target: Window?) -> AXUIElement? {
        guard let hit = Self.hit(at: point, in: target) else { return nil }
        if let window {
            let parent = Self.element(hit, kAXWindowAttribute)
            // Not every menu says which window it is in.
            if let target, target != window {
                if let parent, target.matches(parent) { return hit }
                guard parent == nil || parent.map(window.matches) == true,
                      Self.control(hit).map({ Self.menuRoles.contains($0.role) }) == true else { return nil }
                return hit
            }
            guard let parent, window.matches(parent) else { return nil }
        }
        return hit
    }

    private static func hit(at point: CGPoint, in window: Window?, timeout: Float = 0.25) -> AXUIElement? {
        guard allowed, let window else { return nil }
        let app = AXUIElementCreateApplication(window.owner)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    private static let menuRoles = ["AXMenuItem", "AXMenuBarItem", "AXDockItem"]
    private static func pressMenu(_ route: Direct, check: () throws -> Void) throws -> Bool {
        var hit = hit(at: route.point, in: route.window, timeout: 0.15)
        for _ in 0..<5 {
            guard let item = hit else { break }
            AXUIElementSetMessagingTimeout(item, 0.15)
            if menuRoles.contains(string(item, kAXRoleAttribute) ?? "") {
                guard window(at: route.point) == route.window else { throw Shared("The menu changed.") }
                try check()
                let action = route.action == .rightClick ? kAXShowMenuAction : kAXPressAction
                let result = AXUIElementPerformAction(item, action as CFString)
                // An open menu can hold the reply until it closes.
                if result == .success || result == .cannotComplete { return true }
                throw Shared("The menu action may have run. Check before trying again.", began: true)
            }
            hit = element(item, kAXParentAttribute)
        }
        return false
    }

    /// Something that opens a menu, and whether that is open. A second click closes it, and
    /// on many pages its name stays highlighted all the same.
    static let isOpen = "is open now"
    struct Menu: Equatable, Sendable { let name: String, open: Bool }
    static func menu(at point: CGPoint, in target: Window? = nil) -> Menu? {
        var hit = hit(at: point, in: target ?? window(at: point), timeout: 0.1)
        for _ in 0..<3 {
            guard let here = hit else { return nil }
            if value(here, "AXHasPopup") as? Bool == true, let open = value(here, kAXExpandedAttribute) as? Bool {
                return Menu(name: name(here), open: open)
            }
            hit = element(here, kAXParentAttribute)
        }
        return nil
    }
    /// What the click did to it. A slow page gets a moment to open it.
    static func menuNote(_ before: Menu?, _ stop: @Sendable () -> Bool, _ look: @Sendable () -> Menu?) async -> String? {
        guard let before else { return nil }
        let name = before.name.isEmpty ? "That menu" : "The menu “\(before.name.prefix(40))”"
        for _ in 0..<12 {
            // Gone or another one: the picture tells more.
            guard let now = look(), now.name == before.name else { return nil }
            if now.open != before.open {
                return now.open ? "\(name) \(isOpen). Choose from it. Clicking it again would close it."
                    : "\(name) was open already, and this click closed it, even if its name still looks highlighted. Click it once more only if you need it."
            }
            // The click is done, so stopping here must not look as if it wasn't.
            if stop() || Task.isCancelled { return nil }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return before.open ? nil : "\(name) didn't open. Look at the picture before clicking it again."
    }

    static func window(at point: CGPoint) -> Window? {
        // Window bounds alone include overlays that ignore clicks.
        @MainActor func hit() -> Int {
            guard let top = NSScreen.screens.first?.frame.maxY else { return 0 }
            let location = CGPoint(x: point.x, y: top - point.y)
            var id = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
            var skipped = Set<Int>()
            while id > 0, let own = NSApp?.window(withWindowNumber: id) {
                guard own.ignoresMouseEvents, skipped.insert(id).inserted else { return 0 }
                id = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: id)
            }
            return id
        }
        let number = Thread.isMainThread ? MainActor.assumeIsolated { hit() } : DispatchQueue.main.sync { hit() }
        guard number > 0, number <= Int(UInt32.max) else { return nil }
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]] ?? []
        for window in list {
            guard var owner = window[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let id = window[kCGWindowNumber as String] as? CGWindowID, Int(id) == number,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point)
            else { continue }
            // The menu bar's window belongs to the system, but its items to the app in front.
            let bar = window[kCGWindowOwnerName as String] as? String == "Window Server"
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            if bar {
                guard layer == CGWindowLevelForKey(.mainMenuWindow) else { continue }
                guard let front, front.processIdentifier != getpid() else { continue }
                owner = front.processIdentifier
            }
            return Window(owner: owner, id: id, frame: frame, desktop: layer < 0,
                          menu: bar || layer == CGWindowLevelForKey(.popUpMenuWindow))
        }
        return nil
    }

    private static let pressable: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton",
        "AXCheckBox", "AXRadioButton", "AXDockItem",
    ]
    private static let containers: Set<String> = [
        "AXWindow", "AXApplication", "AXSheet", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXTabGroup",
        "AXList", "AXTable", "AXOutline", "AXToolbar", "AXMenu", "AXMenuBar",
    ]
    private static let writable: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// A hit often lands on the label or icon inside a button, so look a few levels up.
    private static func control(_ hit: AXUIElement) -> (role: String, name: String)? {
        var element = hit
        var named: (role: String, name: String)?
        for _ in 0..<5 {
            AXUIElementSetMessagingTimeout(element, 0.25)
            // What a page, list or window is called says nothing about the thing in it.
            guard let role = string(element, kAXRoleAttribute), !containers.contains(role) else { break }
            let name = name(element)
            if writable.contains(role) { return (role, name) }
            if menuRoles.contains(role) { return (role, name.isEmpty ? named?.name ?? "" : name) }
            if pressable.contains(role), !name.isEmpty { return (role, name) }
            if named == nil, !name.isEmpty { named = (role, name) }
            guard let parent = Self.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        return named
    }
    private static func name(_ element: AXUIElement) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let text = string(element, attribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return String(text.prefix(200))
            }
        }
        return ""
    }
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }
    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    // MARK: Danger

    struct Aim: Equatable, Sendable {
        let effect: Step.Effect
        fileprivate let places: [Place]
        var route: Direct?
        var document: URL?
        var unknown: Bool { places.first?.role == nil }
    }

    /// Keep the same hit for the safety check and for comparison after a wait.
    func danger(_ step: Step, on area: CGRect, at spot: CGPoint? = nil) -> Aim {
        let frontApp = window?.name ?? Self.front?.bundleIdentifier ?? ""
        var found = Step.Effect.none
        var places: [Place] = []
        switch step.action {
        case .move, .scroll:
            if let point = spot ?? Self.point(step.x, step.y, on: area) {
                places.append(Place(window: aimed(at: point), role: nil, name: nil, frame: nil))
            }
        case .click, .doubleClick, .rightClick, .drag:
            if let point = Self.point(step.x, step.y, on: area) {
                let hit = place(at: point)
                places.append(hit)
                if [.click, .doubleClick].contains(step.action), let role = hit.role, let name = hit.name,
                   !Self.writable.contains(role) {
                    found = Self.effect(named: name)
                    if found == .none, name.count > 60 {
                        found = Self.effect(named: String(name.prefix(60)))
                    }
                    if found == .none, ["anyone with the link", "commenter", "editor", "viewer", "share"].contains(name.lowercased()) { found = .agree }
                }
            }
            if step.action == .drag, let end = Self.point(step.tx, step.ty, on: area) {
                let hit = place(at: end)
                places.append(hit)
                if hit.role == "AXDockItem", let name = hit.name, ["trash", "bin"].contains(name.lowercased()) {
                    found = .delete
                }
            }
        case .press:
            found = Self.effect(pressing: step.text ?? "", in: frontApp)
            if let keys = try? Steps.shortcut(step.text ?? "") {
                let key = ["ctrl+m", "ctrl+j"].contains(keys) ? "return" : keys
                found = Self.stronger(found, Self.landing(on: key, in: window))
            }
        case .type:
            found = Self.effect(typing: step.text ?? "", in: frontApp)
            if step.text?.contains(where: \.isNewline) == true {
                found = Self.stronger(found, Self.landing(on: "return", in: window))
            }
        default:
            break
        }
        // Taking out text while writing isn't deleting anything, and cmd+z brings it back.
        if found == .none, step.effect == .delete, Self.erases(step), let role = Self.focused(in: window)?.role, Self.writable.contains(role) {
            return Aim(effect: .none, places: places)
        }
        var aim = Aim(effect: Self.stronger(step.effect, found), places: places)
        guard let first = places.first, let window = first.window,
              let point = spot ?? Self.point(step.x, step.y, on: area) else { return aim }
        let app = NSRunningApplication(processIdentifier: window.owner)?.bundleIdentifier ?? "pid-\(window.owner)"
        if [.click, .doubleClick, .rightClick, .drag].contains(step.action) {
            aim.document = Self.document(at: point, in: self.window)
        }
        let menu = [.click, .doubleClick, .rightClick].contains(step.action)
            && (window.menu || app == "com.apple.dock" || Self.menuRoles.contains(first.role ?? ""))
        let end = step.action == .drag ? Self.point(step.tx, step.ty, on: area) : nil
        let drag = step.action == .drag && (end == nil || !Direct.canDrag(window, to: places.last?.window, app: app, effect: aim.effect))
        aim.route = Direct(window: window, action: step.action, point: point, end: end, distance: step.dy ?? 0, app: app, menu: menu,
                           needsMouse: drag || (!menu && !Direct.available))
        return aim
    }
    /// Keys that take out text where the cursor is.
    static func erases(_ step: Step) -> Bool {
        if step.action == .type { return step.text?.contains(where: \.isNewline) == false }
        guard step.action == .press, let keys = try? Steps.shortcut(step.text ?? "") else { return false }
        return keys == "cmd+x" || ["delete", "forwarddelete"].contains(keys.split(separator: "+").last.map(String.init) ?? "")
    }
    /// Some browsers expose the address of the active tab.
    static func document(at point: CGPoint? = nil, in task: Window? = nil) -> URL? {
        if let task { return task.ax.flatMap(address) }
        let target = point.flatMap { window(at: $0) }
        guard let pid = target?.owner ?? front?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let hitWindow = point.flatMap { hit(at: $0, in: target) }.flatMap { element($0, kAXWindowAttribute) }
        return (point == nil ? element(app, kAXFocusedWindowAttribute) : hitWindow).flatMap(address)
    }
    private static func address(_ window: AXUIElement) -> URL? {
        guard let address = string(window, kAXDocumentAttribute), let url = URL(string: address),
              ["https", "http"].contains(url.scheme) else { return nil }
        return url
    }

    /// The control with the keyboard, which is what a key is about to reach.
    static func focused(in window: Window? = nil) -> (role: String, name: String)? {
        focus(in: window).map { (string($0, kAXRoleAttribute) ?? "", name($0)) }
    }
    private static func focus(in window: Window?) -> AXUIElement? {
        guard allowed, let pid = window?.owner ?? front?.processIdentifier, pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let field = element(app, kAXFocusedUIElementAttribute) else { return nil }
        if let window {
            guard let parent = element(field, kAXWindowAttribute),
                  window.holds(parent) else { return nil }
        }
        return field
    }
    /// What Return or Space does where the keyboard is now: it presses the button
    /// that has it, or the one that a form or a dialog is sent with.
    private static func landing(on keys: String, in window: Window?) -> Step.Effect {
        guard ["return", "space"].contains(keys), let focus = focus(in: window) else { return .none }
        return landing(on: keys, at: focus)
    }
    /// For trials: what the keys would do in the first control of each kind.
    static func landings(in pid: pid_t) -> [String] {
        var next = [AXUIElementCreateApplication(pid)], at = 0, found: [String] = []
        while at < next.count, at < 3000 {
            let role = string(next[at], kAXRoleAttribute) ?? ""
            if ["AXTextField", "AXTextArea", "AXButton"].contains(role), name(next[at]).isEmpty == false {
                found.append("\(role) “\(name(next[at]))”: return \(landing(on: "return", at: next[at])), space \(landing(on: "space", at: next[at]))")
            }
            next += value(next[at], kAXChildrenAttribute) as? [AXUIElement] ?? []
            at += 1
        }
        return found
    }
    private static func landing(on keys: String, at focus: AXUIElement) -> Step.Effect {
        AXUIElementSetMessagingTimeout(focus, 0.25)
        let role = string(focus, kAXRoleAttribute) ?? ""
        if pressable.contains(role) {
            let label = control(focus)?.name ?? ""
            if ["anyone with the link", "commenter", "editor", "viewer", "share"].contains(label.lowercased()) { return .agree }
            return effect(named: String(label.prefix(60)))
        }
        // In a larger field Return only starts a new line.
        guard keys == "return", role != "AXTextArea", string(focus, kAXSubroleAttribute) != kAXSearchFieldSubrole else { return .none }
        if let window = element(focus, kAXWindowAttribute), let button = element(window, kAXDefaultButtonAttribute) {
            let effect = effect(named: name(button))
            if effect != .none { return effect }
        }
        guard ["AXTextField", "AXComboBox"].contains(role) else { return .none }
        // The closest group around the field that has buttons is its form.
        var around: AXUIElement? = focus, form: Step.Effect?
        for _ in 0..<40 {
            around = around.flatMap { element($0, kAXParentAttribute) }
            guard let place = around, let role = string(place, kAXRoleAttribute), role != kAXWindowRole else { return .none }
            if form == nil {
                let names = buttons(in: place)
                if !names.isEmpty { form = names.map(effect(named:)).reduce(.none, stronger) }
            }
            // Only on a page. The address bar has buttons beside it too.
            if role == "AXWebArea" { return form ?? .none }
        }
        return .none
    }
    private static func buttons(in place: AXUIElement) -> [String] {
        var next = [place], at = 0, names: [String] = []
        while at < next.count, at < 150 {
            if string(next[at], kAXRoleAttribute) == kAXButtonRole {
                let name = control(next[at])?.name ?? ""
                if !name.isEmpty { names.append(name) }
            } else {
                next += (value(next[at], kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(60)
            }
            at += 1
        }
        return names
    }

    private static let strength: [Step.Effect] = [.none, .agree, .move, .send, .run, .delete, .pay]
    static func stronger(_ a: Step.Effect, _ b: Step.Effect) -> Step.Effect {
        strength.firstIndex(of: a)! >= strength.firstIndex(of: b)! ? a : b
    }

    private static let words: [(Step.Effect, [String])] = [
        (.pay, [
            "pay", "buy", "purchase", "order now", "place order", "place your order", "place my order", "submit order",
            "confirm order", "complete order", "complete your order", "confirm payment", "submit payment", "complete payment",
            "confirm purchase", "complete purchase", "confirm and pay", "subscribe", "donate", "book now", "send money",
        ]),
        (.delete, [
            "delete", "remove", "erase", "empty trash", "empty bin", "move to trash", "move to bin", "discard", "uninstall",
            "don't save", "clear history", "clear all history",
        ]),
        (.send, ["send", "post", "publish", "submit", "tweet"]),
        (.agree, ["agree", "i agree", "accept terms", "accept the terms", "accept and", "accept &", "install", "allow", "authorize"]),
    ]
    /// What a control's name says it does. The name has to be one of the words or start with it.
    static func effect(named name: String) -> Step.Effect {
        var name = name.lowercased().replacing("’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for opener in ["yes, ", "ok, "] where name.hasPrefix(opener) { name.removeFirst(opener.count) }
        // Longer ones are headlines and messages. The others only sound like it.
        if name.count > 60 || name.hasPrefix("accept all cookies") || name.hasPrefix("accept cookies") { return .none }
        if ["send to back", "send backward", "post office"].contains(where: name.hasPrefix) { return .none }
        for (effect, words) in words {
            for word in words where name.hasPrefix(word) {
                let next = name.dropFirst(word.count).first
                if next == nil || !(next!.isLetter || next!.isNumber) { return effect }
            }
        }
        return .none
    }

    private static func terminal(_ app: String) -> Bool {
        let app = app.lowercased()
        return ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "wezterm", "hyper", "tabby", "cmux"]
            .contains(where: app.contains)
    }
    private static func messenger(_ app: String) -> Bool {
        let app = app.lowercased()
        return ["mobilesms", "whatsapp", "telegram", "signal", "slack", "discord", "messenger", "teams"]
            .contains(where: app.contains)
    }
    static func effect(typing text: String, in app: String) -> Step.Effect {
        guard text.contains(where: \.isNewline) else { return .none }
        return terminal(app) ? .run : messenger(app) ? .send : .none
    }
    static func effect(pressing text: String, in app: String) -> Step.Effect {
        guard let keys = try? Steps.shortcut(text) else { return .none }
        if ["return", "ctrl+m", "ctrl+j"].contains(keys) { return effect(typing: "\n", in: app) }
        if terminal(app), ["cmd+v", "shift+cmd+v"].contains(keys) { return .run }
        let held = keys.split(separator: "+")
        switch app {
        case "com.apple.finder" where held.contains("cmd") && ["delete", "forwarddelete"].contains(held.last): return .delete
        case "com.apple.mail" where keys == "shift+cmd+d": return .send
        // Gmail, Slack, GitHub and many more send with it.
        case _ where ["cmd+return", "ctrl+return"].contains(keys) && !terminal(app): return .send
        default: return .none
        }
    }
}

// MARK: - Keys

/// Where keys are. A shortcut goes by the letter on the key, and a French
/// keyboard has Q where a US one has A.
enum Keys {
    static let named: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "esc": 53, "forwarddelete": 117,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
    ]
    static let modifiers: [String: CGKeyCode] = ["cmd": 55, "shift": 56, "alt": 58, "ctrl": 59]
    static let flags: [CGKeyCode: CGEventFlags] = [55: .maskCommand, 56: .maskShift, 58: .maskAlternate, 59: .maskControl]

    /// A real keyboard sets these for its arrows and function keys, and some shortcuts check for them.
    static func extra(_ code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 123...126: [.maskSecondaryFn, .maskNumericPad]
        case 64, 79, 80, 90, 96...122: .maskSecondaryFn
        default: []
        }
    }

    private static let us: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]
    private static let shifted = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()+_{}|:\"<>?~", "1234567890=-[]\\;',./`"))

    typealias Place = (code: CGKeyCode, shift: Bool)

    static func usual(_ key: String) -> Place? {
        guard key.count == 1, let character = key.first else { return nil }
        if let code = us[character] { return (code, false) }
        return shifted[character].flatMap { us[$0] }.map { ($0, true) }
    }
    /// `typed` says what a place on the keyboard writes with Shift or Command held.
    static func find(_ key: String, command: Bool, typed: (CGKeyCode, Int) -> String?) -> Place? {
        let usual = usual(key)
        // Apps expect Command with a plain digit, even where digits need Shift.
        if command, key.count == 1, key.first?.isNumber == true { return usual }
        let places = (usual.map { [$0.code] } ?? []) + (0...50).filter { ![36, 48, 49].contains($0) }
        // Some layouts switch to other letters while Command is down.
        for (state, shift) in [(command ? cmdKey : 0, false), (shiftKey, true)] {
            if let code = places.first(where: { typed($0, state)?.lowercased() == key }) { return (code, shift) }
        }
        return usual
    }

    /// macOS only lets the main thread ask for the keyboard layout.
    @MainActor static func find(_ key: String, command: Bool) -> Place? {
        guard let input = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData)
        else { return usual(key) }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return usual(key) }
            return find(key, command: command) { code, state in
                var dead: UInt32 = 0, length = 0
                var text = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDisplay), UInt32(state >> 8), UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, text.count, &length, &text
                )
                return result == noErr && length > 0 ? String(utf16CodeUnits: text, count: length) : nil
            }
        }
    }
}

// MARK: - Takeover

/// Only the person's motion counts. Small deltas can add up to a slow move.
struct Mouse {
    enum Turn { case ready, wait }
    private var typed = -Double.infinity, used = -Double.infinity
    private var last = -Double.infinity
    private var dx = 0.0, dy = 0.0
    private var dragX = 0.0, dragY = 0.0
    private(set) var changes = 0, clicks = 0
    /// Keys, clicks and scrolls, but not moves.
    private(set) var acts = 0
    private(set) var approval: Int?
    private(set) var escape: Int?
    /// All of the way since the start.
    private(set) var x = 0.0, y = 0.0
    private(set) var interrupted = false
    private(set) var answered = -Double.infinity

    mutating func move(_ x: Double, _ y: Double, at time: Double) {
        self.x += x
        self.y += y
        guard time > answered, x != 0 || y != 0 else { return }
        dx += x
        dy += y
        if dx * dx + dy * dy >= 9 {
            changes &+= 1
            last = time
            dx = 0
            dy = 0
        }
        if !interrupted {
            dragX += x
            dragY += y
            interrupted = dragX * dragX + dragY * dragY > 144
        }
    }

    mutating func key(at time: Double, tab: Bool = false, escape: Bool = false) {
        guard time > answered else { return }
        approval = tab ? acts : nil
        self.escape = escape ? acts + 1 : nil
        typed = time
        changes &+= 1
        acts &+= 1
        interrupted = true
    }

    mutating func activity(at time: Double, click: Bool = false, up: Bool = false) {
        guard time > answered else { return }
        if !up { approval = click ? acts : nil }
        used = time
        changes &+= 1
        acts &+= 1
        if click { clicks &+= 1 }
        if !up { interrupted = true }
    }

    mutating func answer(at time: Double) {
        answered = time
        last = -.infinity
        used = -.infinity
        typed = -.infinity
        dx = 0
        dy = 0
    }

    mutating func beginDrag() {
        dragX = 0
        dragY = 0
        interrupted = false
    }

    func mayRestore(since input: Int) -> Bool {
        acts == input || (escape == acts && acts == input + 1)
    }

    func typing(at time: Double) -> Bool { time < typed + 1.5 }

    func turn(at time: Double, held: Bool, pointer: Bool = true) -> Turn {
        if held || typing(at: time) || time < used + 0.6 { return .wait }
        return pointer && time < last + 0.6 ? .wait : .ready
    }
}

/// Only keys and clicks need the session's attention.
final class Takeover: @unchecked Sendable {
    enum Act: Sendable { case key, tab, click, escape }
    var onPerson: (@Sendable (Act) -> Void)?
    var onEscapeTwice: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var state = Mouse()
    var mouse: Mouse { lock.withLock { state } }
    func beginDrag() {
        lock.withLock { state.beginDrag() }
    }
    func answer(since input: Int) -> Int {
        lock.withLock {
            guard state.approval == input else { return input }
            state.answer(at: ProcessInfo.processInfo.systemUptime)
            return state.acts
        }
    }
    private var tap: CFMachPort?
    private var loop: CFRunLoop?
    private var monitor: Any?
    private var running = false
    private var lastEscape = -Double.infinity

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        running = true
        lastEscape = -.infinity
        if !listen() { watch() }
    }
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        running = false
        if let tap { CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop) }
        tap = nil
        loop = nil
        let old = monitor
        monitor = nil
        if let old { DispatchQueue.main.async { NSEvent.removeMonitor(old) } }
    }

    private func listen() -> Bool {
        // Without permission, creating a tap would make macOS ask for it.
        guard AXIsProcessTrusted() || CGPreflightListenEventAccess() else { return false }
        let kinds: [CGEventType] = [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, me in
                if let me { Unmanaged<Takeover>.fromOpaque(me).takeUnretainedValue().heard(type, event) }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        // The thread keeps self alive for as long as the tap can call it.
        let thread = Thread {
            self.lock.lock()
            guard self.tap === port else { self.lock.unlock(); return }
            self.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            self.lock.unlock()
            CFRunLoopRun()
            withExtendedLifetime(self) {}
        }
        thread.name = "Avela takeover"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }
    private func watch() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.running, self.monitor == nil else { return }
            self.monitor = NSEvent.addGlobalMonitorForEvents(matching: [
                .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel,
                .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            ]) { [weak self] event in
                if let event = event.cgEvent { self?.heard(event.type, event) }
            }
        }
    }

    private func heard(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            lock.unlock()
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Hands.mark else { return }
        let time = ProcessInfo.processInfo.systemUptime
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // Warping the cursor posts no event.
            let x = Double(event.getIntegerValueField(.mouseEventDeltaX)), y = Double(event.getIntegerValueField(.mouseEventDeltaY))
            lock.withLock { state.move(x, y, at: time) }
            return
        case .scrollWheel, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            lock.withLock { state.activity(at: time, up: type != .scrollWheel) }
            return
        default: break
        }
        let press = type == .keyDown
        saw(
            key: press ? event.getIntegerValueField(.keyboardEventKeycode) : nil,
            again: press && event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            at: time
        )
    }
    /// `key` is nil for a click. `again` is a key that's still held.
    func saw(key: Int64?, again: Bool = false, mark: Int64 = 0, at time: Double) {
        guard mark != Hands.mark else { return }
        if time <= mouse.answered, key != Int64(kVK_Escape) { return }
        lock.withLock {
            if key == nil { state.activity(at: time, click: true) } else { state.key(at: time, tab: key == Int64(kVK_Tab), escape: key == Int64(kVK_Escape)) }
        }
        if again { return }
        onPerson?(key == nil ? .click : key == Int64(kVK_Escape) ? .escape : key == Int64(kVK_Tab) ? .tab : .key)
        let twice = lock.withLock {
            let escape = key == Int64(kVK_Escape)
            let twice = escape && time >= lastEscape && time - lastEscape <= 1
            lastEscape = escape && !twice ? time : -.infinity
            return twice
        }
        if twice { onEscapeTwice?() }
    }
}
