import AppKit
import ApplicationServices

/// Puts windows into halves of the screen, or two of them side by side.
enum Windows {
    enum Place: String, CaseIterable, Sendable { case left, right, top, bottom, full, middle, split, next, back }

    /// Where it goes, in global points from the top left.
    static func frame(_ place: Place, in area: CGRect) -> CGRect? {
        let w = (area.width / 2).rounded(.down), h = (area.height / 2).rounded(.down)
        return switch place {
        case .left: CGRect(x: area.minX, y: area.minY, width: w, height: area.height)
        case .right: CGRect(x: area.minX + w, y: area.minY, width: area.width - w, height: area.height)
        case .top: CGRect(x: area.minX, y: area.minY, width: area.width, height: h)
        case .bottom: CGRect(x: area.minX, y: area.minY + h, width: area.width, height: area.height - h)
        case .full: area
        case .middle: area.insetBy(dx: (area.width * 0.18).rounded(), dy: (area.height * 0.09).rounded())
        case .split, .next, .back: nil
        }
    }

    private static let lock = NSLock()
    /// Where windows were before, for “put it back”.
    nonisolated(unsafe) private static var before: [(window: AXUIElement, frame: CGRect, put: CGRect)] = []
    nonisolated(unsafe) private static var moved: ContinuousClock.Instant?
    /// A window moved a moment ago, and nothing else was done since.
    static var justMoved: Bool {
        get { lock.withLock { moved.map { $0.duration(to: .now) < .seconds(90) } ?? false } }
        set { lock.withLock { moved = newValue ? .now : nil } }
    }
    /// Moved a few times in a row, it still goes back to where it was at first. Once
    /// the person has moved it themselves, that place is the one that counts.
    private static func origin(_ window: AXUIElement, _ now: CGRect) -> CGRect {
        lock.withLock { before.first { CFEqual($0.window, window) && near($0.put, now) }?.frame } ?? now
    }

    /// Moves the window in use, or that of `pid`. Returns a note when there is
    /// something to say.
    static func arrange(_ place: Place, of pid: pid_t? = nil, target: Hands.Window? = nil) async throws -> String? {
        guard let owner = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, owner != getpid() else {
            throw Trouble("There's no window in front to move.")
        }
        if place == .back {
            let last = lock.withLock { let last = before; (before, moved) = ([], nil); return last }
            guard !last.isEmpty else { throw Trouble("No window was moved before that.") }
            last.forEach { move($0.window, to: $0.frame) }
            return nil
        }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first,
              target?.matches(window) != false, let old = frame(window)
        else { throw Trouble("That app has no window that can be moved.") }
        guard value(window, "AXFullScreen") as? Bool != true else { throw Trouble("That window is in full screen. Leave full screen first.") }
        let area = await area(around: old)

        if place == .next {
            guard let there = await other(than: area) else { throw Trouble("There's only one screen.") }
            let first = origin(window, old), fits = move(window, to: carried(old, from: area, to: there))
            // It could be behind others over there.
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            lock.withLock { before = [(window, first, frame(window) ?? first)] }
            justMoved = true
            return fits ? nil : "The window is on the other screen now, but couldn't keep its size."
        }
        if place == .split {
            guard let other = next(after: window, old, owner, in: area), let its = frame(other) else {
                throw Trouble("There's no second window on this screen to put beside it.")
            }
            let first = [(window, origin(window, old)), (other, origin(other, its))]
            AXUIElementPerformAction(other, kAXRaiseAction as CFString)
            let fits = [move(other, to: frame(.right, in: area)!), move(window, to: frame(.left, in: area)!)]
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            lock.withLock { before = first.map { ($0.0, $0.1, frame($0.0) ?? $0.1) } }
            justMoved = true
            return fits.contains(false) ? "One of the windows can't get that small, so they overlap." : nil
        }
        let first = origin(window, old), fits = move(window, to: frame(place, in: area)!)
        lock.withLock { before = [(window, first, frame(window) ?? first)] }
        justMoved = true
        return fits ? nil : "That window can't take exactly that size."
    }

    /// The same spot on another screen: as far across and down as before, and never
    /// larger than what is free there.
    static func carried(_ old: CGRect, from: CGRect, to: CGRect) -> CGRect {
        let filled = old.width >= from.width - 8 && old.height >= from.height - 8
        let w = filled ? to.width : min(old.width, to.width), h = filled ? to.height : min(old.height, to.height)
        func part(_ at: CGFloat, _ start: CGFloat, _ room: CGFloat) -> CGFloat { room > 1 ? max(0, min(1, (at - start) / room)) : 0.5 }
        return CGRect(
            x: (to.minX + part(old.minX, from.minX, from.width - old.width) * (to.width - w)).rounded(),
            y: (to.minY + part(old.minY, from.minY, from.height - old.height) * (to.height - h)).rounded(), width: w, height: h
        )
    }
    /// The next screen after this one, or nil if there is no other.
    @MainActor private static func other(than area: CGRect) -> CGRect? {
        let all = NSScreen.screens.map(free)
        guard all.count > 1, let i = all.firstIndex(of: area) else { return nil }
        return all[(i + 1) % all.count]
    }
    @MainActor private static func free(_ screen: NSScreen) -> CGRect {
        let r = screen.visibleFrame
        return CGRect(x: r.minX, y: NSScreen.screens[0].frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    /// The window in use, in global points from the top left. Nil if it's ours.
    static func inUse() -> CGRect? {
        guard Hands.allowed, let owner = NSWorkspace.shared.frontmostApplication?.processIdentifier, owner != getpid() else { return nil }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return nil }
        return frame(window)
    }
    /// The apps with a window on each of the other screens, from front to back.
    static func elsewhere(_ areas: [CGRect]) -> [[String]] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return areas.map { area in
            var names: [String] = []
            for entry in list where entry[kCGWindowLayer as String] as? Int == 0 && entry[kCGWindowOwnerPID as String] as? pid_t != getpid() {
                guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let its = CGRect(dictionaryRepresentation: bounds), its.width > 120, its.height > 80,
                      area.contains(CGPoint(x: its.midX, y: its.midY)), let name = entry[kCGWindowOwnerName as String] as? String, !names.contains(name)
                else { continue }
                names.append(name)
            }
            return names
        }
    }

    /// The part of its screen that the menu bar and the Dock leave free.
    @MainActor private static func area(around frame: CGRect) -> CGRect {
        let top = NSScreen.screens[0].frame.maxY
        func turned(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
        let screen = NSScreen.screens.max { a, b in
            let (p, q) = (turned(a.frame).intersection(frame), turned(b.frame).intersection(frame))
            return p.width * p.height < q.width * q.height
        } ?? NSScreen.screens[0]
        return turned(screen.visibleFrame)
    }
    /// The window right behind it on the same screen, of any app.
    private static func next(after window: AXUIElement, _ old: CGRect, _ owner: pid_t, in area: CGRect) -> AXUIElement? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in list {
            guard entry[kCGWindowLayer as String] as? Int == 0, let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let its = CGRect(dictionaryRepresentation: bounds),
                  its.width > 200, its.height > 150, area.contains(CGPoint(x: its.midX, y: its.midY)), !(pid == owner && near(its, old))
            else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            let found = (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { candidate in
                !CFEqual(candidate, window) && string(candidate, kAXSubroleAttribute) == kAXStandardWindowSubrole && frame(candidate).map { near($0, its) } == true
            }
            if let found { return found }
        }
        return nil
    }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 4 && abs(a.minY - b.minY) < 4 && abs(a.width - b.width) < 4 && abs(a.height - b.height) < 4
    }

    /// Size, place and size again: a window is held back by the edge it is at.
    @discardableResult
    private static func move(_ window: AXUIElement, to frame: CGRect) -> Bool {
        AXUIElementSetMessagingTimeout(window, 0.5)
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let app = AXUIElementCreateApplication(pid), slow = "AXEnhancedUserInterface" as CFString
        // With this on, some apps slide into place and stop halfway.
        let was = value(app, slow as String) as? Bool == true
        if was { AXUIElementSetAttributeValue(app, slow, kCFBooleanFalse) }
        defer { if was { AXUIElementSetAttributeValue(app, slow, kCFBooleanTrue) } }
        var point = frame.origin, size = frame.size
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
        if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
        // Some only come in steps of a line, such as terminals.
        return self.frame(window).map { abs($0.width - frame.width) < 30 && abs($0.height - frame.height) < 30 && abs($0.minX - frame.minX) < 30 && abs($0.minY - frame.minY) < 30 } == true
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ name: String) -> String? { value(element, name) as? String }
    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = value(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private static func frame(_ window: AXUIElement) -> CGRect? {
        guard let at = value(window, kAXPositionAttribute), let size = value(window, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(at as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: point, size: extent)
    }
}

extension Hands.Window {
    // AX windows can have identical frames.
    private typealias Number = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let number: Number? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: Number.self)
    }()
    func matches(_ element: AXUIElement) -> Bool {
        var number: CGWindowID = 0
        return Self.number?(element, &number) == .success && number == id
    }
    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: owner) }
    var name: String { app?.bundleIdentifier ?? "pid-\(owner)" }
    var current: Self? { Self.list(.optionIncludingWindow, id, everything: true).first { $0.owner == owner && $0.id == id } }
    /// What its app has open over it, such as a menu or a bubble, from front to back.
    var pops: [Self] {
        let stack = Self.list(everything: true)
        guard let index = stack.firstIndex(of: self) else { return [] }
        let above = stack[..<index].filter {
            $0.owner == owner && $0.frame.intersects(frame) && ($0.menu || $0.frame.width * $0.frame.height < frame.width * frame.height * 0.9)
        }
        if above.isEmpty { return [] }
        // Another normal window of that app may be the one the person is in.
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let windows = Hands.value(app, kAXWindowsAttribute) as? [AXUIElement],
              windows.contains(where: matches) else { return above.filter(\.menu) }
        return above.filter { pop in
            guard let candidate = windows.first(where: pop.matches) else { return true }
            return Hands.value(candidate, kAXSubroleAttribute) as? String != kAXStandardWindowSubrole
        }
    }
    var inFront: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == owner && isActive
    }
    /// The one its app is in, also while a menu or bubble of it has the focus.
    var isActive: Bool {
        guard let active = Self.active(owner) else { return false }
        return active.id == id || pops.contains { $0.id == active.id }
    }
    func holds(_ element: AXUIElement) -> Bool { matches(element) || pops.contains { $0.matches(element) } }
    static func list(_ options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements],
                     _ id: CGWindowID = 0, everything: Bool = false) -> [Self] {
        let list = CGWindowListCopyWindowInfo(options, id) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard let owner = entry[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  everything || entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  entry[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty else { return nil }
            return Self(owner: owner, id: id, frame: frame,
                        menu: entry[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)))
        }
    }
    static func active(_ pid: pid_t) -> Self? {
        guard pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let windows = list(everything: true).filter { $0.owner == pid }
        if let focused = Hands.element(app, kAXFocusedWindowAttribute) ?? Hands.element(app, kAXMainWindowAttribute) {
            return windows.first { $0.matches(focused) }
        }
        let normal = list().filter { $0.owner == pid }
        return normal.count == 1 ? normal.first : nil
    }
    /// The window to work in, and not a menu or bubble that is open over it.
    static func main(_ pid: pid_t) -> Self? {
        guard let active = active(pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let main = Hands.element(app, kAXMainWindowAttribute), !active.matches(main),
              let window = list().first(where: { $0.owner == pid && $0.matches(main) }), window.pops.contains(where: { $0.id == active.id })
        else { return active }
        return window
    }
    var ax: AXUIElement? {
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return (Hands.value(app, kAXWindowsAttribute) as? [AXUIElement])?.first(where: matches)
    }
    func raise() throws {
        guard let window = ax, current == self else { throw Hands.Shared("The window changed.") }
        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 0.25)
        AXUIElementSetMessagingTimeout(window, 0.25)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
}
