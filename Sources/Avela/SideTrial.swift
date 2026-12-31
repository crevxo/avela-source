import AppKit

/// Avela --try side --out FILE. Only the helper creates windows.
@MainActor
enum SideTrial {
    private static var target: SideTarget?

    static func start() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--try"), args.indices.contains(i + 1) else { return false }
        switch args[i + 1] {
        case "side-target":
            let parent = getppid()
            DispatchQueue.global().async {
                for _ in 0..<590 {
                    if getppid() != parent || parent == 1 { _exit(0) }
                    usleep(100_000)
                }
                _exit(0)
            }
            target = SideTarget()
        case "side":
            guard let i = args.firstIndex(of: "--out"), args.indices.contains(i + 1),
                  let report = try? Report(URL(filePath: args[i + 1])) else {
                print("output WRONG supply a writable --out FILE")
                exit(2)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 44) { report.abort("time limit") }
            Task { await run(report) }
        default: return false
        }
        return true
    }

    private final class Report: @unchecked Sendable {
        private let lock = NSLock()
        private let output: FileHandle
        let log: URL
        private var remaining = ["click", "double click", "right click", "scroll", "field", "area",
                                 "covered click", "bubble picture", "bubble click", "stop", "password",
                                 "normal window", "pointer", "front app"]
        private var failed = false
        init(_ url: URL) throws {
            log = url.appendingPathExtension("events")
            try Data().write(to: url, options: .atomic)
            output = try FileHandle(forWritingTo: url)
        }
        private func line(_ name: String, _ reason: String?) {
            if reason != nil { failed = true }
            let result = reason.map { "WRONG " + $0.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? "right"
            let data = Data("\(name) \(result)\n".utf8)
            do { try output.write(contentsOf: data) } catch { _exit(2) }
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
        func check(_ name: String, _ ok: Bool, _ reason: String) {
            lock.withLock {
                remaining.removeAll { $0 == name }
                line(name, ok ? nil : reason)
            }
        }
        func abort(_ reason: String) -> Never {
            lock.withLock { for name in remaining { line(name, reason) } }
            _exit(1)
        }
        static func note(_ words: String) { FileHandle.standardError.write(Data((words + "\n").utf8)) }
        func finish() -> Never { exit(lock.withLock { failed || !remaining.isEmpty } ? 1 : 0) }
    }

    private static func run(_ report: Report) async {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pointer = CGEvent(source: nil)?.location
        // Only a hand on the real mouse counts up here.
        func hand() -> UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved) }
        let hands = hand()
        var moved = false, switched = false
        let monitor = Task {
            while !Task.isCancelled {
                moved = moved || CGEvent(source: nil)?.location != pointer
                switched = switched || NSWorkspace.shared.frontmostApplication?.processIdentifier != front
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
        let child = Process()
        var failure: String?
        do {
            guard Hands.allowed, Eyes.allowed else { throw Trouble("Needs Accessibility and Screen Recording") }
            let log = report.log
            try Data().write(to: log, options: .atomic)
            let file = try FileHandle(forWritingTo: log)
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["--try", "side-target"]
            child.standardOutput = file
            try child.run()
            try file.close()
            try await exercise(child, log, report)
        } catch { failure = error.localizedDescription }
        if child.isRunning { child.terminate() }
        monitor.cancel()
        report.check("pointer", pointer != nil && (hand() != hands || (!moved && CGEvent(source: nil)?.location == pointer)), "cursor position changed or unavailable")
        report.check("front app", front != nil && !switched && NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "front application changed or unavailable")
        if let failure { report.abort(failure) }
        report.finish()
    }

    private static func exercise(_ child: Process, _ log: URL, _ report: Report) async throws {
        let pid = child.processIdentifier
        @Sendable func events() -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func id(_ tag: String) -> CGWindowID? {
            events().last { $0.hasPrefix(tag + " ") }.flatMap { CGWindowID($0.dropFirst(tag.count + 1)) }
        }
        for _ in 0..<100 where id("ready") == nil && child.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        func ready() -> Hands.Window? { Hands.Window.list(everything: true).first { $0.owner == pid && $0.id == id("ready") } }
        // It says so a moment before macOS shows it.
        for _ in 0..<60 where ready() == nil { try await Task.sleep(for: .milliseconds(50)) }
        // It grows a little while it opens.
        var last = ready()
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(150))
            let next = ready()
            if next != nil, next == last { break }
            last = next
        }
        guard let base = ready() else {
            throw Trouble("No target window")
        }
        let verify: Hands.Verify = { window, destination in
            guard child.isRunning, pid > 1, destination == pid, let window, window.owner == pid,
                  window.current == window else {
                report.abort("target changed: running \(child.isRunning), \(pid) for \(destination ?? 0), \(window.map { "\($0) now \(String(describing: $0.current))" } ?? "no window")")
            }
        }
        let hands = Hands(background: true, window: base, verify: verify)
        let area = base.frame
        func send(_ step: Step, stop: @escaping @Sendable () -> Bool = { false }) async throws {
            verify(base, pid)
            let aim = hands.danger(step, on: area)
            if let route = aim.route { verify(route.window, pid) }
            _ = try await hands.perform(step, on: area, aim: aim, stop: stop)
            try await Task.sleep(for: .milliseconds(140))
        }
        // The fixture's content coordinates start at the bottom left.
        func mouse(_ x: Double, _ y: Double, _ action: Step.Action = .click) async throws -> [String] {
            let start = events().count
            try await send(Step(action: action, x: 1000 * x / area.width, y: 1000 * (1 - y / area.height),
                                dy: action == .scroll ? 180 : nil))
            return Array(events().dropFirst(start))
        }
        let click = try await mouse(60, 264)
        report.check("click", click.filter { $0 == "hit" }.count == 1, "expected one button action")
        let twice = try await mouse(60, 264, .doubleClick)
        report.check("double click", twice.filter { $0.hasPrefix("down ") } == ["down 1", "down 2"], "missing click counts 1 and 2")
        let right = try await mouse(60, 264, .rightClick)
        report.check("right click", right.contains("right"), "button received no right click")
        let wheel = try await mouse(150, 40, .scroll)
        report.check("scroll", wheel.contains("scrolled"), "list did not move")

        func value(_ tag: String) -> String? {
            events().last { $0.hasPrefix(tag + "=") }.map { String($0.dropFirst(tag.count + 1)) }
        }
        for (name, y, text) in [("field", 204.0, "A single field entry"), ("area", 115.0, "First line\nSecond line")] {
            _ = try await mouse(110, y)
            do {
                try await send(Step(action: .type, text: text))
                report.check(name, value(name) == text.replacing("\n", with: "|"), "text missing, partial or repeated")
            } catch { report.check(name, false, error.localizedDescription) }
        }
        _ = try await mouse(314, 264)
        let spot = CGPoint(x: area.minX + 60, y: area.maxY - 264)
        func above(_ tag: String) -> Bool {
            guard let number = id(tag) else { return false }
            return Hands.Window.list(everything: true).prefix { $0.id != base.id }.contains {
                $0.id == number && $0.owner == pid && $0.frame.contains(spot)
            }
        }
        let covered = above("cover")
        let behind = try await mouse(60, 264)
        report.check("covered click", covered && behind.contains("hit"), "cover absent or underlying button missed")

        _ = try await mouse(154, 264)
        func magenta() async throws -> Bool {
            verify(base, pid)
            let shot = try await Eyes().look(at: CGMainDisplayID(), window: base)
            let image = NSBitmapImageRep(data: shot.jpeg)
            let color = image.flatMap { bitmap in
                bitmap.colorAt(x: Int(18 * Double(bitmap.pixelsWide) / area.width),
                               y: Int((area.height - 236) * Double(bitmap.pixelsHigh) / area.height))?.usingColorSpace(.sRGB)
            }
            try? shot.jpeg.write(to: log.appendingPathExtension("jpg"), options: .withoutOverwriting)
            Report.note("pops \(base.pops), picture \(image?.pixelsWide ?? 0)x\(image?.pixelsHigh ?? 0), color \(String(describing: color)), area \(area)")
            guard let color else { throw Trouble("Cannot read the picture") }
            return color.redComponent > 0.8 && color.blueComponent > 0.8 && color.greenComponent < 0.4
        }
        do {
            let visible = try await magenta()
            report.check("bubble picture", above("bubble") && visible, "missing magenta patch")
        } catch { report.check("bubble picture", false, error.localizedDescription) }
        let bubble = try await mouse(60, 264)
        report.check("bubble click", bubble.filter { $0 == "bubble hit" }.count == 1 && !bubble.contains("hit") && !bubble.contains { $0.hasPrefix("down ") }, "wrong button received click")

        _ = try await mouse(110, 115)
        let start = events().count
        let clock = StopClock()
        do {
            try await send(Step(action: .type, text: String(repeating: "z", count: 2048))) {
                clock.stop(events().dropFirst(start).contains { $0.hasPrefix("area=") && $0.contains("z") })
            }
            report.check("stop", false, "typing completed")
        } catch is CancellationError {
            let elapsed = clock.elapsed
            let partial = value("area")
            try await Task.sleep(for: .milliseconds(200))
            let keys = events().dropFirst(start).filter { $0 == "key down" || $0 == "key up" }
            let balanced = !keys.isEmpty && keys.count.isMultiple(of: 2) && keys.enumerated().allSatisfy {
                $0.element == ($0.offset.isMultiple(of: 2) ? "key down" : "key up")
            }
            let n = partial?.filter { $0 == "z" }.count ?? 0
            report.check("stop", elapsed < .milliseconds(100) && (1..<2048).contains(n) && partial == value("area") && balanced,
                         "late stop, continued typing, or unbalanced key events")
        } catch { report.check("stop", false, error.localizedDescription) }

        _ = try await mouse(110, 162)
        let before = events().count
        do {
            try await send(Step(action: .type, text: "test"))
            report.check("password", false, "typing allowed")
        } catch {
            let refused = error.localizedDescription.contains("password field")
            try await Task.sleep(for: .milliseconds(100))
            report.check("password", refused && !events().dropFirst(before).contains("key down"), error.localizedDescription)
        }
        _ = try await mouse(234, 264)
        let normal = id("normal")
        let visible = try await magenta()
        let probe = Step(action: .click, x: 60000 / area.width, y: 1000 * (1 - 264 / area.height))
        let aimed = hands.danger(probe, on: area).route?.window
        report.check("normal window", above("normal") && !visible && aimed == base &&
                     !base.pops.contains { $0.id == normal } && Hands.Window.main(pid)?.id == normal,
                     "missing, treated as a bubble, or not the new main window")
    }
}

private final class StopClock: @unchecked Sendable {
    private let lock = NSLock()
    private var when: ContinuousClock.Instant?
    func stop(_ requested: Bool) -> Bool {
        lock.withLock {
            if requested && when == nil { when = .now }
            return when != nil
        }
    }
    var elapsed: Duration { lock.withLock { when?.duration(to: .now) ?? .seconds(60) } }
}

private final class TrialButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if title == "Click" { SideTarget.log("down \(event.clickCount)") }
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) { SideTarget.log("right") }
}

@MainActor
private final class SideTarget: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    private let base = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 300),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let field = NSTextField(frame: CGRect(x: 12, y: 190, width: 336, height: 26))
    private let password = NSSecureTextField(frame: CGRect(x: 12, y: 149, width: 336, height: 26))
    private let area = NSTextView(frame: CGRect(x: 12, y: 84, width: 336, height: 56))
    private let scroll = NSScrollView(frame: CGRect(x: 12, y: 8, width: 336, height: 68))
    private var bubble: NSPanel?
    private var cover, normal: NSWindow?
    private var monitor: Any?

    static func log(_ line: String) {
        try? FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
    }
    override init() {
        super.init()
        guard let screen = NSScreen.main?.visibleFrame, let root = base.contentView else { exit(1) }
        base.title = "Avela side trial"
        base.setFrameOrigin(CGPoint(x: screen.maxX - base.frame.width - 12, y: screen.minY + 12))
        button("Click", 60, in: root)
        button("Bubble", 154, in: root)
        button("Second", 234, in: root)
        button("Cover", 314, in: root)
        field.placeholderString = "Text"
        password.placeholderString = "Password"
        field.delegate = self
        area.delegate = self
        area.isRichText = false
        area.isAutomaticSpellingCorrectionEnabled = false
        for view in [field, password, area, scroll] as [NSView] { root.addSubview(view) }
        let list = NSTextView(frame: CGRect(x: 0, y: 0, width: 310, height: 1400))
        list.isEditable = false
        list.string = (1...80).map { "Row \($0)" }.joined(separator: "\n")
        scroll.hasVerticalScroller = true
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { event in
            switch event.type {
            case .keyDown: Self.log("key down")
            case .keyUp: Self.log("key up")
            default: Self.log("event \(event.type.rawValue) window \(event.windowNumber)")
            }
            return event
        }
        base.orderFrontRegardless()
        base.makeKey()
        base.makeMain()
        Self.log("ready \(base.windowNumber)")
    }
    private func button(_ title: String, _ x: CGFloat, in view: NSView, y: CGFloat = 264) {
        let button = TrialButton(title: title, target: self, action: #selector(pressed(_:)))
        button.frame = CGRect(x: x - 40, y: y - 16, width: 80, height: 32)
        view.addSubview(button)
    }
    func controlTextDidChange(_ obj: Notification) { Self.log("field=" + field.stringValue) }
    func textDidChange(_ notification: Notification) { Self.log("area=" + area.string.replacing("\n", with: "|")) }
    @objc private func scrolled() {
        if scroll.contentView.bounds.minY > 0 { Self.log("scrolled") }
    }
    @objc private func pressed(_ button: NSButton) {
        let rect = base.convertToScreen(CGRect(x: 8, y: 228, width: 106, height: 68))
        switch button.title {
        case "Click":
            Self.log("hit")
            cover?.orderOut(nil)
        case "Bubble":
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.setAccessibilitySubrole(.floatingWindow)
            panel.backgroundColor = .magenta
            self.button("Inside", 52, in: panel.contentView!, y: 36)
            bubble = panel
            base.addChildWindow(panel, ordered: .above)
            panel.orderFrontRegardless()
            Self.log("bubble \(panel.windowNumber)")
        case "Inside":
            Self.log("bubble hit")
            if let bubble { base.removeChildWindow(bubble); bubble.orderOut(nil) }
        default:
            let other = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            other.title = button.title
            other.backgroundColor = .magenta
            other.orderFrontRegardless()
            if button.title == "Cover" {
                cover = other
                Self.log("cover \(other.windowNumber)")
            } else {
                normal = other
                other.makeMain()
                other.makeKey()
                Self.log("normal \(other.windowNumber)")
            }
        }
    }
}
