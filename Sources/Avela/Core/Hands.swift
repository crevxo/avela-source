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

    let takeover = Takeover()
    private let source: CGEventSource?
    /// An app that was opened and wasn't in front yet. Steps run one at a time.
    private var slow: (pid: pid_t, at: ContinuousClock.Instant)?

    init() {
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
                 aim: Aim? = nil, control: Control? = nil, clicks: Int? = nil,
                 stop: @escaping @Sendable () -> Bool) async throws -> String? {
        if step.action.draws { return nil }
        try check(stop)
        if step.action == .open { return try await open(step.text ?? "", quick, stop) }
        if step.action == .wait {
            try await pause(1, stop)
            return nil
        }
        guard Self.allowed else {
            throw Trouble("Avela can't use the mouse and keyboard yet. Allow it in System Settings under Accessibility.")
        }
        let place = Self.point(step.x, step.y, on: area)
        switch step.action {
        case .scroll where place == nil:
            let start = now
            while true {
                let mouse = try await waitForMouse(stop, since: start, quick: quick).mouse
                do {
                    // They said it themselves, so a mouse that moves is no reason to stop.
                    try await scroll(step.dy ?? 0, stop, changes: quick ? nil : mouse.changes)
                    break
                } catch is Yield {}
            }
        case .move, .click, .doubleClick, .rightClick, .drag, .scroll:
            let spot = try needed(place)
            let before = step.action == .click ? Self.menu(at: spot) : nil
            let target = aim ?? danger(step, on: area)
            try await pointer(step, spot, area, quick, target, control, stop)
            return await Self.menuNote(before, stop) { Self.menu(at: spot) }
        case .press:
            try await press(step.text ?? "", stop)
        case .type:
            try await type(step.text ?? "", sure, clicks ?? takeover.mouse.clicks, stop)
        case .window:
            let front = Self.front?.processIdentifier
            try await waitForMouse(stop, quick: quick)
            // An app that was just opened may come to the front meanwhile.
            let after = Self.front?.processIdentifier
            if after != front, after != slow?.pid {
                throw Shared("The person went to another app while Avela waited for the mouse, so no window was moved. Look again.")
            }
            // Or it would move the window of the app before.
            if let slow, slow.at.duration(to: .now) < .seconds(10), Self.front?.processIdentifier != slow.pid {
                throw Trouble("The app that was opened isn't in front yet, so no window was moved. Look again first.")
            }
            slow = nil
            return try await Windows.arrange(Windows.Place(rawValue: step.text ?? "") ?? .full)
        case .open, .wait, .password, .screen, .include, .later, .remember, .forget, .chats, .chat, .copy, .reply, .picture, .openChat, .note, .sketch, .arrow, .clear:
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
    private func post(_ event: CGEvent, _ flags: CGEventFlags) {
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.mark)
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
    private struct Yield: Error {}
    /// The person's mouse came first. The AI goes on from a new picture.
    struct Shared: LocalizedError {
        let errorDescription: String?
        /// Part of the step was done already.
        let began: Bool
        init(_ words: String, began: Bool = false) { (errorDescription, self.began) = (words, began) }
    }
    /// Until the person's mouse rests, or for as long as a step would wait.
    func rest(stop: @escaping @Sendable () -> Bool) async { _ = try? await waitForMouse(stop) }

    @discardableResult
    private func waitForMouse(_ stop: () -> Bool, since start: Double? = nil, quick: Bool = false) async throws -> (waited: Bool, mouse: Mouse) {
        let start = start ?? now
        var waited = false
        while true {
            try check(stop)
            let mouse = takeover.mouse
            switch mouse.turn(at: now, since: start, held: held, quick: quick && !waited) {
            case .ready: return (waited, mouse)
            case .expired: throw Shared("The person is using the mouse, so nothing was done. Look again and try later.")
            case .wait:
                waited = true
                try await pause(0.02, stop)
            }
        }
    }

    private func pointer(_ step: Step, _ point: CGPoint, _ area: CGRect, _ quick: Bool,
                         _ aim: Aim, _ control: Control?, _ stop: () -> Bool) async throws {
        let start = now, acts = takeover.mouse.acts
        var retry = false
        while true {
            let (waited, borrowed) = try await waitForMouse(stop, since: start, quick: quick && !retry)
            func checkPointer() throws {
                try check(stop)
                if takeover.mouse.changes != borrowed.changes || held || Mouse.expired(at: now, since: start) { throw Yield() }
            }
            do {
                if waited || retry, !aim.places.isEmpty {
                    let stale = Shared("The target moved or changed while waiting for the mouse. Nothing was clicked. Look again.")
                    // Rows that look the same can have changed places.
                    if takeover.mouse.acts != acts { throw stale }
                    if let control, control.find(in: await Scan.read(area).controls)?.frame != control.frame { throw stale }
                    try checkPointer()
                    guard aim.places.allSatisfy({ $0.window != nil && ($0.role != nil || $0.frame != nil) }),
                          danger(step, on: area) == aim else { throw stale }
                }
                try checkPointer()
                if step.action == .move {
                    try await glide(to: point, stop, watching: checkPointer)
                    return
                }
                if step.action != .scroll {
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
                if step.action == .drag {
                    let end = try needed(Self.point(step.tx, step.ty, on: area))
                    try await glide(to: point, stop, watching: checkPointer)
                    try await pause(0.03, stop, watching: checkPointer)
                    try await drag(from: point, to: end, stop, watching: checkPointer)
                } else {
                    mouse(.mouseMoved, point)
                    // Some controls only take a click after they noticed the pointer.
                    try await pause(0.008, stop)
                    try checkPointer()
                    if step.action == .scroll {
                        try await scroll(step.dy ?? 0, stop, changes: borrowed.changes)
                    } else {
                        let button: CGMouseButton = step.action == .rightClick ? .right : .left
                        try await click(point, button, count: 1, stop)
                        if step.action == .doubleClick {
                            try await pause(0.03, stop)
                            guard takeover.mouse.changes == borrowed.changes, !held else {
                                throw Shared("The person used the mouse after the first click. Only one click was done. Look again.", began: true)
                            }
                            try await click(point, button, count: 2, stop)
                        }
                    }
                }
                return
            } catch is Yield {
                retry = true
            }
        }
    }

    private func click(_ point: CGPoint, _ button: CGMouseButton, count: Int64, _ stop: () -> Bool) async throws {
        let left = button == .left
        mouse(left ? .leftMouseDown : .rightMouseDown, point, button, count: count)
        defer { mouse(left ? .leftMouseUp : .rightMouseUp, point, button, count: count) }
        try await pause(0.014, stop)
    }

    private func giveBack(_ home: CGPoint) {
        CGWarpMouseCursorPosition(home)
        // Without this the real mouse would be stuck for a moment.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
    /// The first click in a window that isn't in use only brings it forward, and
    /// the app never hears of it. So bring it forward first.
    private func bringForward(at point: CGPoint, _ stop: () -> Bool, watching: () throws -> Void) async throws {
        guard let owner = Self.windows(at: point).first?.owner, let front = Self.front, owner != front.processIdentifier,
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

    private func drag(from start: CGPoint, to end: CGPoint, _ stop: () -> Bool, watching: () throws -> Void) async throws {
        func watch() throws {
            if takeover.mouse.interrupted {
                throw Shared("The person took the mouse, so the drag was released at its start. Look again.")
            }
        }
        takeover.beginDrag()
        try watching()
        mouse(.leftMouseDown, start, count: 1)
        do {
            try await pause(0.12, stop, watching: watch)
            try await glide(to: end, as: .leftMouseDragged, from: start, stop, watching: watch)
            // Give the target time to notice before letting go.
            try await pause(0.12, stop, watching: watch)
        } catch {
            // Letting go halfway would drop it there. Back at the start, it stays where it was.
            mouse(.leftMouseDragged, start)
            mouse(.leftMouseUp, start, count: 1)
            throw error
        }
        mouse(.leftMouseUp, end, count: 1)
    }

    private func scroll(_ distance: Int, _ stop: () -> Bool, changes: Int? = nil) async throws {
        var left = distance
        while left != 0 {
            try check(stop)
            if let changes, changes != takeover.mouse.changes {
                if left == distance { throw Yield() }
                throw Shared("The person used the mouse, so scrolling stopped partway. Look again.", began: true)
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

    private func key(_ code: CGKeyCode, down: Bool, _ flags: CGEventFlags = []) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        post(event, flags.union(Keys.extra(code)))
    }

    private func press(_ text: String, _ stop: () -> Bool) async throws {
        var parts = try Steps.shortcut(text).components(separatedBy: "+")
        // "cmd++" splits into cmd and two empty parts.
        if parts.last == "" { parts = parts.dropLast(2) + ["+"] }
        let name = parts.removeLast()
        let command = parts.contains("cmd")
        let writes = Keys.named[name] == nil || name == "space"
        // One letter at a time is still typing, and so is pasting.
        if (writes && !command && !parts.contains("ctrl")) || (command && name == "v") { try refuseSecrets() }

        let code: CGKeyCode
        if let named = Keys.named[name] {
            code = named
        } else {
            let found = await MainActor.run { Keys.find(name, command: command) }
            guard let found else { throw Trouble("This keyboard has no key for \(name).") }
            code = found.code
            if found.shift, !parts.contains("shift") { parts.append("shift") }
        }
        try check(stop)
        var flags = CGEventFlags()
        var held: [CGKeyCode] = []
        defer {
            for modifier in held.reversed() {
                flags.remove(Keys.flags[modifier] ?? [])
                key(modifier, down: false, flags)
            }
        }
        for part in parts {
            guard let modifier = Keys.modifiers[part] else { continue }
            flags.formUnion(Keys.flags[modifier] ?? [])
            held.append(modifier)
            key(modifier, down: true, flags)
        }
        if !held.isEmpty { try await pause(0.01, stop) }
        key(code, down: true, flags)
        defer { key(code, down: false, flags) }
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

    private func type(_ text: String, _ sure: Bool, _ clicks: Int, _ stop: () -> Bool) async throws {
        var sent = 0
        func checkTyping() throws {
            try check(stop)
            if takeover.mouse.clicks != clicks {
                throw Shared("The person clicked. Stopped after sending \(sent) of \(text.count) characters. Look again before continuing.")
            }
        }
        try checkTyping()
        try refuseSecrets()
        var front = Self.front?.processIdentifier
        for piece in Self.pieces(text) {
            try checkTyping()
            guard Self.front?.processIdentifier == front else {
                throw Trouble("Another app came to the front, so the typing stopped partway. Look before going on.")
            }
            if IsSecureEventInputEnabled() { try refuseSecrets() }
            switch piece {
            case .text(let run):
                let units = Array(run.utf16)
                try checkTyping()
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    post(event, [])
                }
                sent += run.count
                try await pause(0.008, stop)
            case .key(let code):
                if code == CGKeyCode(kVK_Return), !sure, Self.landing(on: "return") != .none {
                    throw Trouble("The typing stopped before a Return that would send or confirm something. Press return as a step of its own, so the person is asked first.")
                }
                try checkTyping()
                key(code, down: true)
                key(code, down: false)
                sent += 1
                // These can move on to a password field or another app.
                try await pause(0.035, stop)
                try checkTyping()
                try refuseSecrets()
                front = Self.front?.processIdentifier
            }
        }
    }

    private func refuseSecrets() throws {
        if let app = Self.front, app.processIdentifier != getpid() {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.25)
            if let focused = Self.element(element, kAXFocusedUIElementAttribute),
               Self.string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
                throw Trouble("That's a password field. The person has to fill it in themselves.")
            }
        }
        if IsSecureEventInputEnabled() {
            throw Trouble("An app is protecting the keyboard, as password fields do. The person has to type this themselves.")
        }
    }

    // MARK: Apps

    private static var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    /// Opens a link in the app it belongs to and waits for that app. False without one.
    func show(_ url: URL, stop: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return false }
        let setup = NSWorkspace.OpenConfiguration()
        setup.activates = true
        try await waitForMouse(stop)
        try await front(NSWorkspace.shared.open(url, configuration: setup), stop)
        return true
    }
    /// Waits until it is in front, but not forever.
    private func front(_ app: NSRunningApplication, _ stop: () -> Bool) async throws {
        slow = (app.processIdentifier, .now)
        for _ in 0..<100 where Self.front?.processIdentifier != app.processIdentifier { try await pause(0.03, stop) }
        slow = Self.front?.processIdentifier == app.processIdentifier ? nil : (app.processIdentifier, .now)
    }
    /// `quick` is one that the person has just said themselves. That doesn't wait for the mouse.
    private func open(_ text: String, _ quick: Bool, _ stop: () -> Bool) async throws -> String? {
        let setup = NSWorkspace.OpenConfiguration()
        setup.activates = true
        if text.contains("/") || text.contains(":") {
            guard let url = Steps.web(text) else { throw Trouble("Only apps and https addresses can be opened.") }
            try await waitForMouse(stop, quick: quick)
            try await front(NSWorkspace.shared.open(url, configuration: setup), stop)
            return "Opened \(url.host() ?? "the page") in the browser."
        }
        let apps = Self.apps()
        let name = Self.clean(text)
        let url: URL
        if ["browser", "web browser", "default browser"].contains(name), let web = URL(string: "https://example.com"),
           let browser = NSWorkspace.shared.urlForApplication(toOpen: web) {
            url = browser
        } else {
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
        try await waitForMouse(stop, quick: quick)
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: setup)
        // Keys sent before it's in front would go to the app that was there.
        try await front(app, stop)
        let title = url.deletingPathExtension().lastPathComponent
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

    // MARK: Looking at controls

    /// The app under a point doesn't answer, so nobody knows what a click would do.
    func silent(at point: CGPoint) -> Bool {
        guard Self.allowed, let owner = Self.windows(at: point).first?.owner else { return false }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var hit: AXUIElement?
        return AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .cannotComplete
    }
    fileprivate struct Window: Equatable, Sendable {
        let owner: pid_t, id: CGWindowID, frame: CGRect
    }
    fileprivate struct Place: Equatable, Sendable {
        let window: Window?
        let role: String?, name: String?, frame: CGRect?
    }
    private func place(at point: CGPoint) -> Place {
        let windows = Self.windows(at: point)
        var frame: CGRect?
        let hit = target(at: point, windows: windows) { frame = Scan.frame($0) }
        return Place(window: windows.first, role: hit?.role, name: hit?.name, frame: frame)
    }

    /// The control under a point. The role is the accessibility one, such as
    /// AXButton. Values are never read, because they can be private.
    func target(at point: CGPoint) -> (role: String, name: String)? {
        target(at: point, windows: Self.windows(at: point)) { _ in }
    }
    private func target(at point: CGPoint, windows: [Window], found: (AXUIElement) -> Void) -> (role: String, name: String)? {
        guard Self.allowed else { return nil }
        for window in windows.prefix(4) {
            let owner = window.owner
            let app = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var hit: AXUIElement?
            switch AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) {
            case .success:
                guard let hit else { continue }
                // Some apps keep an empty window over everything, like the Dock.
                let role = Self.string(hit, kAXRoleAttribute)
                if role == kAXApplicationRole || role == kAXWindowRole, Self.name(hit).isEmpty { continue }
                found(hit)
                return Self.control(hit)
            case .cannotComplete:
                // The app on top is busy. What's below it isn't what a click would reach.
                return nil
            default:
                continue
            }
        }
        return nil
    }

    /// Something that opens a menu, and whether that is open. A second click closes it, and
    /// on many pages its name stays highlighted all the same.
    static let isOpen = "is open now"
    struct Menu: Equatable, Sendable { let name: String, open: Bool }
    static func menu(at point: CGPoint) -> Menu? {
        guard allowed else { return nil }
        for window in windows(at: point).prefix(4) {
            let owner = window.owner
            let app = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(app, 0.1)
            var hit: AXUIElement?
            let answer = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            // The app on top is busy. What's below it isn't what the click reaches.
            if answer == .cannotComplete { return nil }
            guard answer == .success, let first = hit else { continue }
            // Some apps keep an empty window over everything.
            if [kAXApplicationRole, kAXWindowRole].contains(string(first, kAXRoleAttribute)), name(first).isEmpty { continue }
            for _ in 0..<3 {
                guard let here = hit else { return nil }
                if value(here, "AXHasPopup") as? Bool == true, let open = value(here, kAXExpandedAttribute) as? Bool { return Menu(name: name(here), open: open) }
                hit = element(here, kAXParentAttribute)
            }
            return nil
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

    /// Apps with a window at a point, from front to back. Asking the whole system
    /// instead would run AppKit on this thread when one of our own windows is there.
    private static func windows(at point: CGPoint) -> [Window] {
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        var found: [Window] = []
        for window in list {
            guard var owner = window[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point)
            else { continue }
            // The menu bar's window belongs to the system, but its items to the app in front.
            if window[kCGWindowOwnerName as String] as? String == "Window Server" {
                guard let front, front.processIdentifier != getpid() else { continue }
                owner = front.processIdentifier
            }
            if !found.contains(where: { $0.owner == owner }) { found.append(Window(owner: owner, id: id, frame: frame)) }
        }
        return found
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
    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }
    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    // MARK: Danger

    struct Aim: Equatable, Sendable {
        let effect: Step.Effect
        fileprivate let places: [Place]
        var unknown: Bool { places.first?.role == nil }
    }

    /// Keep the same hit for the safety check and for comparison after a wait.
    func danger(_ step: Step, on area: CGRect) -> Aim {
        let app = Self.front?.bundleIdentifier ?? ""
        var found = Step.Effect.none
        var places: [Place] = []
        switch step.action {
        case .click, .doubleClick, .rightClick, .drag:
            if let point = Self.point(step.x, step.y, on: area) {
                let hit = place(at: point)
                places.append(hit)
                if [.click, .doubleClick].contains(step.action), let role = hit.role, let name = hit.name,
                   !Self.writable.contains(role) {
                    found = Self.effect(named: name)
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
            found = Self.effect(pressing: step.text ?? "", in: app)
            if found == .none, let keys = try? Steps.shortcut(step.text ?? "") { found = Self.landing(on: keys) }
        case .type:
            found = Self.effect(typing: step.text ?? "", in: app)
        default:
            break
        }
        // Taking out text while writing isn't deleting anything, and cmd+z brings it back.
        if found == .none, step.effect == .delete, Self.erases(step), let role = Self.focused()?.role, Self.writable.contains(role) {
            return Aim(effect: .none, places: places)
        }
        return Aim(effect: Self.stronger(step.effect, found), places: places)
    }
    /// Keys that take out text where the cursor is.
    static func erases(_ step: Step) -> Bool {
        if step.action == .type { return true }
        guard step.action == .press, let keys = try? Steps.shortcut(step.text ?? "") else { return false }
        return keys == "cmd+x" || ["delete", "forwarddelete"].contains(keys.split(separator: "+").last.map(String.init) ?? "")
    }
    /// Whether what a click or key reaches is in a dialog, such as “Delete this link?”.
    static func inDialog(_ point: CGPoint?) -> Bool {
        guard allowed else { return false }
        var here: AXUIElement?
        if let point {
            for window in windows(at: point).prefix(4) {
                let owner = window.owner
                let app = AXUIElementCreateApplication(owner)
                AXUIElementSetMessagingTimeout(app, 0.1)
                var hit: AXUIElement?
                let answer = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
                if answer == .cannotComplete { return false }
                guard answer == .success, let hit else { continue }
                // Some apps keep an empty window over everything.
                if [kAXApplicationRole, kAXWindowRole].contains(string(hit, kAXRoleAttribute)), name(hit).isEmpty { continue }
                here = hit
                break
            }
        } else { here = focus() }
        for _ in 0..<25 {
            guard let now = here else { return false }
            if string(now, kAXRoleAttribute) == kAXSheetRole || ["AXDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(string(now, kAXSubroleAttribute)) { return true }
            here = element(now, kAXParentAttribute)
        }
        return false
    }

    /// The control with the keyboard, which is what a key is about to reach.
    static func focused() -> (role: String, name: String)? {
        focus().map { (string($0, kAXRoleAttribute) ?? "", name($0)) }
    }
    private static func focus() -> AXUIElement? {
        guard allowed, let pid = front?.processIdentifier, pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return element(app, kAXFocusedUIElementAttribute)
    }
    /// What Return or Space does where the keyboard is now: it presses the button
    /// that has it, or the one that a form or a dialog is sent with.
    private static func landing(on keys: String) -> Step.Effect {
        guard ["return", "space"].contains(keys), let focus = focus() else { return .none }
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
        if pressable.contains(role) { return effect(named: control(focus)?.name ?? "") }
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
        if name.count > 60 || name.contains("cookies") { return .none }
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
        if keys == "return" { return effect(typing: "\n", in: app) }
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
        "f11": 103, "f12": 111,
    ]
    static let modifiers: [String: CGKeyCode] = ["cmd": 55, "shift": 56, "alt": 58, "ctrl": 59]
    static let flags: [CGKeyCode: CGEventFlags] = [55: .maskCommand, 56: .maskShift, 58: .maskAlternate, 59: .maskControl]

    /// A real keyboard sets these for its arrows and function keys, and some shortcuts check for them.
    static func extra(_ code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 123...126: [.maskSecondaryFn, .maskNumericPad]
        case 96...122: .maskSecondaryFn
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
    enum Turn { case ready, wait, expired }
    private var last = -Double.infinity
    private var dx = 0.0, dy = 0.0
    private var dragX = 0.0, dragY = 0.0
    private(set) var changes = 0, clicks = 0
    /// Clicks and scrolls, but not moves.
    private(set) var acts = 0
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

    mutating func activity(at time: Double, click: Bool = false) {
        guard time > answered else { return }
        last = time
        changes &+= 1
        acts &+= 1
        if click {
            clicks &+= 1
            interrupted = true
        }
    }

    mutating func answer(at time: Double) {
        answered = time
        last = -.infinity
        dx = 0
        dy = 0
    }

    mutating func beginDrag() {
        dragX = 0
        dragY = 0
        interrupted = false
    }

    static func expired(at time: Double, since start: Double) -> Bool { time >= start + 8 }

    func turn(at time: Double, since start: Double, held: Bool, quick: Bool = false) -> Turn {
        if Self.expired(at: time, since: start) { return .expired }
        return held || (!quick && time < last + 0.6) ? .wait : .ready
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
    func answer() {
        lock.withLock { state.answer(at: ProcessInfo.processInfo.systemUptime) }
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
        let ready = DispatchSemaphore(value: 0)
        // The thread keeps self alive for as long as the tap can call it.
        let thread = Thread {
            self.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            ready.signal()
            CFRunLoopRun()
            withExtendedLifetime(self) {}
        }
        thread.name = "Avela takeover"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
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
            lock.withLock { state.activity(at: time) }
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
        guard mark != Hands.mark, !again else { return }
        if time <= mouse.answered, key != Int64(kVK_Escape) { return }
        if key == nil { lock.withLock { state.activity(at: time, click: true) } }
        onPerson?(key == nil ? .click : key == Int64(kVK_Escape) ? .escape : key == Int64(kVK_Tab) ? .tab : .key)
        guard key == Int64(kVK_Escape) else { return lastEscape = -.infinity }
        let twice = time - lastEscape <= 1
        lastEscape = twice ? -.infinity : time
        if twice { onEscapeTwice?() }
    }
}
