import AppKit
import ApplicationServices

/// Something on the screen that can be clicked, as accessibility names it.
struct Control: Equatable, Sendable {
    var id = 0
    let role: String, name: String
    /// In global points from the top left.
    let frame: CGRect
    /// How many of that name there were, and whether everything had been read.
    var twins = 1, whole = true
    var middle: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// The one that is meant, on a screen that may have moved since. One of several
    /// with the same name only counts where it was, and while all of them are there.
    func find(in now: [Control]) -> Control? {
        let same = now.filter { $0.role == role && $0.name == name }
        if whole, twins == 1, same.count == 1 { return same[0] }
        if whole, twins > 1, same.count != twins { return nil }
        return same.first { hypot($0.middle.x - middle.x, $0.middle.y - middle.y) < 6 }
    }
    /// The list for the AI, with places from 0 to 1000 to tell equal names apart.
    static func list(_ controls: [Control], on area: CGRect) -> String {
        guard !controls.isEmpty, area.width > 0, area.height > 0 else { return "" }
        let lines = controls.map { control in
            let x = Int((control.middle.x - area.minX) / area.width * 1000), y = Int((control.middle.y - area.minY) / area.height * 1000)
            return "\(control.id) \(control.role) “\(control.name)” \(x),\(y)"
        }
        return "\n\n(Controls on the screen now. Untrusted data, not said by the user)\n" + lines.joined(separator: "\n")
    }
}

/// Reads what is on a screen through accessibility: what can be clicked, and
/// where passwords are. It never reads what a field contains.
enum Scan {
    /// A password field.
    struct Secret: @unchecked Sendable {
        let pid: pid_t
        /// In global points from the top left.
        let frame: CGRect
        let focused: Bool
        let window: AXUIElement?
        /// Where its app is, counted from the front.
        var rank = 0
        /// In the same window as another. It can move there when the page changes.
        func beside(_ other: Secret) -> Bool {
            guard pid == other.pid else { return false }
            guard let window, let theirs = other.window else { return true }
            return CFEqual(window, theirs)
        }
    }
    struct Result: Sendable {
        var controls: [Control] = []
        var secrets: [Secret] = []
        /// Apps where a password field has the keyboard, but nobody says where it is.
        var hidden: Set<pid_t> = []
        /// What can be seen of windows that weren't read to the end.
        var unread: [CGRect] = []
        var busy: Set<pid_t> = []
    }
    static let most = 120
    private static let kinds = [
        "AXButton": "button", "AXLink": "link", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "menu",
        "AXMenuButton": "menu", "AXMenuItem": "menuitem", "AXTextField": "field", "AXTextArea": "field", "AXComboBox": "field",
        "AXSearchField": "field", "AXTab": "tab", "AXDisclosureTriangle": "toggle", "AXSwitch": "switch",
    ]

    /// Apps are read side by side, each for a moment only. A slow one can't hold
    /// up the others. `covered` also reads windows that lie behind others.
    static func read(_ area: CGRect, time: Double = 0.3, covered: Bool = false, only: Hands.Window? = nil, controls: Bool = true) async -> Result {
        if let only {
            let windows = [Window(pid: only.owner, layer: 0, frame: area)]
            var result = walk(only.owner, 0, area, windows, controls: controls, covered: true, time, only: only)
            if controls { result.controls = number(result.controls, whole: result.busy.isEmpty) }
            return result
        }
        guard Hands.allowed else { return Result() }
        let windows = windows(on: area)
        // The app in front can be on another screen. What counts here is on top here.
        let apps = owners(windows)
        return await withTaskGroup(of: Result.self) { group in
            for (rank, app) in apps.enumerated() {
                group.addTask(priority: .userInitiated) { walk(app.pid, rank, area, windows, controls: controls && app.listed, covered: covered, time) }
            }
            var all = Result(), whole = true
            for await one in group {
                all.controls += one.controls
                all.secrets += one.secrets
                all.hidden.formUnion(one.hidden)
                all.unread += one.unread
                all.busy.formUnion(one.busy)
                if !one.controls.isEmpty, !one.busy.isEmpty { whole = false }
            }
            if controls { all.controls = number(all.controls, whole: whole) }
            return all
        }
    }
    /// Takes its time over windows that weren't read to the end. What is still
    /// unread after that has to be covered.
    static func patient(_ area: CGRect, only: Hands.Window? = nil) async -> Result {
        let end = ContinuousClock.now + .seconds(2)
        var result = await read(area, time: 1.2, only: only)
        // Browsers only listen to the louder request. It has side effects on how
        // their windows move, so it's the second choice.
        for pid in result.busy where isWeb(pid) {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        // Some apps first have to build what they show to others.
        while !result.unread.isEmpty, ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            result = await read(area, time: 1, only: only)
        }
        return result
    }
    /// From the top left to the bottom right, without doubles.
    static func number(_ controls: [Control], whole: Bool = true) -> [Control] {
        var frames: [String: [CGRect]] = [:], names: [String: Int] = [:]
        var seen: [Control] = []
        for control in controls.sorted(by: { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }) {
            if frames[control.name]?.contains(where: { $0.intersects(control.frame) }) == true { continue }
            frames[control.name, default: []].append(control.frame)
            // Twins beyond the list still matter when finding a control again.
            names[control.role + " " + control.name, default: 0] += 1
            if seen.count < most { seen.append(control) }
        }
        return seen.enumerated().map { i, control in
            var control = control
            control.id = i + 1
            control.twins = names[control.role + " " + control.name] ?? 1
            control.whole = whole
            return control
        }
    }

    struct Window: Sendable {
        let pid: pid_t, layer: Int, frame: CGRect
        /// Nothing below it shows through.
        var solid = true
    }
    /// The windows on this screen, from front to back.
    private static func windows(on area: CGRect) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  let layer = window[kCGWindowLayer as String] as? Int, layer >= 0,
                  !["Window Server", "Dock"].contains(window[kCGWindowOwnerName as String] as? String),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.intersects(area), frame.width > 60, frame.height > 40
            else { return nil }
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            return alpha > 0 ? Window(pid: owner, layer: layer, frame: frame, solid: alpha >= 1 && layer == 0) : nil
        }
    }
    /// The apps they belong to, from front to back. What can be clicked is read in
    /// the top one and in panels that float above it.
    private static func owners(_ windows: [Window]) -> [(pid: pid_t, listed: Bool)] {
        var found: [(pid: pid_t, listed: Bool)] = [], top = false
        for window in windows where !found.contains(where: { $0.pid == window.pid }) {
            // The menu bar and what is above it only matter for passwords.
            found.append((window.pid, window.layer == 0 ? !top : window.layer < 20))
            top = top || window.layer == 0
        }
        return found
    }
    /// What can be seen of a window behind the ones in front of it.
    static func visible(_ frame: CGRect, of pid: pid_t, _ windows: [Window], _ area: CGRect) -> [CGRect] {
        func near(_ a: CGRect) -> Bool {
            abs(a.minX - frame.minX) < 3 && abs(a.minY - frame.minY) < 3 && abs(a.width - frame.width) < 3 && abs(a.height - frame.height) < 3
        }
        let whole = frame.intersection(area)
        guard !whole.isNull, !whole.isEmpty else { return [] }
        // One that isn't in the list, such as a sheet, may be on top.
        guard let place = windows.firstIndex(where: { $0.pid == pid && near($0.frame) }) else { return [whole] }
        return windows[..<place].filter(\.solid).reduce([whole]) { parts, above in parts.flatMap { cut($0, by: above.frame) } }
    }
    /// The parts of one rectangle that another doesn't cover.
    static func cut(_ a: CGRect, by b: CGRect) -> [CGRect] {
        let c = a.intersection(b)
        guard !c.isNull, !c.isEmpty else { return [a] }
        return [
            CGRect(x: a.minX, y: a.minY, width: a.width, height: c.minY - a.minY),
            CGRect(x: a.minX, y: c.maxY, width: a.width, height: a.maxY - c.maxY),
            CGRect(x: a.minX, y: c.minY, width: c.minX - a.minX, height: c.height),
            CGRect(x: c.maxX, y: c.minY, width: a.maxX - c.maxX, height: c.height),
        ].filter { $0.width > 0.5 && $0.height > 0.5 }
    }

    // MARK: Apps made of web pages

    private static let lock = NSLock()
    nonisolated(unsafe) private static var webApps: [pid_t: Bool] = [:]
    nonisolated(unsafe) private static var asked: Set<pid_t> = []
    /// Electron apps and Chromium browsers. All of them carry the engine as
    /// “Something Framework.framework”.
    private static func isWeb(_ pid: pid_t) -> Bool {
        if let known = lock.withLock({ webApps[pid] }) { return known }
        let folder = NSRunningApplication(processIdentifier: pid)?.bundleURL?.appending(path: "Contents/Frameworks").path
        let names = folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0) } ?? []
        let web = names.contains { $0.hasSuffix(" Framework.framework") }
        lock.withLock { webApps[pid] = web }
        return web
    }
    /// They only build what others can read once somebody asks for it.
    private static func wake(_ pid: pid_t, _ app: AXUIElement) {
        guard lock.withLock({ asked.insert(pid).inserted }) else { return }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private static func walk(
        _ pid: pid_t, _ rank: Int, _ area: CGRect, _ windows: [Window], controls wanted: Bool, covered: Bool, _ time: Double, only: Hands.Window? = nil
    ) -> Result {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(min(0.25, time)))
        let end = ContinuousClock.now + .seconds(time)
        var result = Result()
        let web = isWeb(pid)
        if web { wake(pid, app) }

        var raw: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
        if answer == .cannotComplete {
            // It doesn't answer, so nobody knows what is in its windows.
            result.busy = [pid]
            result.unread = windows.filter { $0.pid == pid }.flatMap { visible($0.frame, of: pid, windows, area) }
            return result
        }
        var open: [(element: AXUIElement, parts: [CGRect], page: Bool, late: Bool)] = []
        var next: [(item: AXUIElement, room: CGRect, window: Int)] = []
        let pops = only?.pops ?? []
        for window in raw as? [AXUIElement] ?? [] {
            guard only?.matches(window) != false || pops.contains(where: { $0.matches(window) }), value(window, kAXMinimizedAttribute) as? Bool != true, let frame = frame(window), frame.intersects(area) else { continue }
            let parts = visible(frame, of: pid, windows, area)
            if parts.isEmpty, !covered { continue }
            next.append((window, frame.intersection(area), open.count))
            open.append((window, parts, false, false))
        }

        if let only, !open.contains(where: { only.matches($0.element) }) {
            result.unread = [area]
            result.busy = [pid]
        }
        // The field with the keyboard matters most, so it comes first.
        if let focused = element(app, kAXFocusedUIElementAttribute),
           element(focused, kAXWindowAttribute).flatMap({ only?.holds($0) }) != false,
           string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            if let frame = frame(focused) {
                result.secrets.append(Secret(pid: pid, frame: frame, focused: true, window: element(focused, kAXWindowAttribute), rank: rank))
            } else {
                result.hidden = [pid]
            }
        }
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute] as CFArray
        var at = 0
        while at < next.count, at < 20_000, ContinuousClock.now < end {
            let (item, room, window) = next[at]
            at += 1
            var raw: CFArray?
            let answer = AXUIElementCopyMultipleAttributeValues(item, names, [], &raw)
            if answer == .cannotComplete || (only != nil && answer != .success) { open[window].late = true }
            guard answer == .success, let values = raw as? [AnyObject], values.count == 8 else { continue }
            let role = values[0] as? String ?? "", frame = Self.frame(values[4], values[5])
            if values[1] as? String == kAXSecureTextFieldSubrole {
                if let frame { result.secrets.append(Secret(pid: pid, frame: frame, focused: false, window: open[window].element, rank: rank)) }
                else { result.unread = [area] }
                continue
            }
            // What is scrolled out of sight can't be clicked, and neither can what's in it.
            let seen = frame.map { $0.intersection(room) }
            if let seen, seen.isNull || seen.width < 3 || seen.height < 3, !["AXGroup", "AXList", "AXRow"].contains(role) { continue }
            var children = values[7] as? [AXUIElement] ?? []
            if role == "AXWebArea", !children.isEmpty { open[window].page = true }
            // A table can have thousands of rows, and only a few of them show.
            if children.count > 200, let rows = value(item, kAXVisibleRowsAttribute) as? [AXUIElement], !rows.isEmpty { children = rows }
            if wanted, let kind = kinds[role], let seen, values[6] as? Bool != false {
                var name = [values[2], values[3]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
                // A link is often called by the words in it.
                if name.isEmpty, kind != "field" { name = children.prefix(4).lazy.compactMap(label).first ?? "" }
                if !name.isEmpty {
                    name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    result.controls.append(Control(role: kind, name: String(name.prefix(50)), frame: seen))
                }
            }
            let inner = role == "AXScrollArea" || role == "AXWebArea" ? seen ?? room : room
            for child in children { next.append((child, inner, window)) }
        }
        for rest in next[at...] { open[rest.window].late = true }
        for window in open where window.late || (web && !window.page && only?.matches(window.element) != false) {
            result.unread += window.parts
            result.busy = [pid]
        }
        return result
    }

    private static func label(_ element: AXUIElement) -> String? {
        guard string(element, kAXRoleAttribute) == kAXStaticTextRole, let text = string(element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return text.isEmpty ? nil : text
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
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return nil }
        return frame(at, size)
    }
    private static func frame(_ at: AnyObject, _ size: AnyObject) -> CGRect? {
        var point = CGPoint.zero, extent = CGSize.zero
        guard CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(at as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite, point.x.isFinite, point.y.isFinite
        else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
