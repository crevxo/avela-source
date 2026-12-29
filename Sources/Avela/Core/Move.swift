import AppKit

/// Avela belongs in Applications. Opened from the disk image or from Downloads it can't
/// update itself, and macOS would lose track of its permissions.
@MainActor
enum Move {
    /// Whether it was opened from somewhere it shouldn't stay.
    nonisolated static func isNeeded(_ app: String, home: String = NSHomeDirectory()) -> Bool {
        guard app.hasSuffix(".app") else { return false }
        return app.contains("/AppTranslocation/") || app.hasPrefix("/Volumes/") || app.hasPrefix(home + "/Downloads/") || app.hasPrefix(home + "/Desktop/")
    }
    /// Asks, and copies it over. True when the copy opens and this one can go.
    static func offer() -> Bool {
        let here = Bundle.main.bundleURL, there = URL(filePath: "/Applications/Avela.app")
        guard isNeeded(here.path) else { return false }
        // An old download never takes the place of a newer one.
        if keeps(version(there), over: version(here)) { return open(there) }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move Avela to your Applications folder?"
        alert.informativeText = "It can only update itself from there."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            try quitOthers()
            try put(here, at: there)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Avela couldn’t be moved."
            alert.informativeText = "Drag it into Applications in the Finder."
            alert.runModal()
            return false
        }
        return open(there)
    }
    nonisolated private static func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
    nonisolated static func keeps(_ there: String?, over here: String?) -> Bool {
        guard let there, let here else { return false }
        return !Updater.isNewer(here, than: there)
    }
    /// One that runs from Applications would go on with its files gone.
    private static func quitOthers() throws {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        let end = Date.now.addingTimeInterval(6)
        while others.contains(where: { !$0.isTerminated }) {
            guard Date.now < end else { throw Trouble("The other Avela didn’t quit.") }
            RunLoop.main.run(until: .now + 0.1)
        }
    }
    /// Opens that one once this one is gone.
    private static func open(_ app: URL) -> Bool {
        let task = Process()
        task.executableURL = URL(filePath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; open \"$0\"", app.path]
        return (try? task.run()) != nil
    }
    /// Beside the old one first, so that a copy that fails halfway leaves everything as it was.
    nonisolated static func put(_ app: URL, at place: URL) throws {
        let files = FileManager.default, beside = place.deletingLastPathComponent().appending(path: ".avela-\(UUID().uuidString).app")
        defer { try? files.removeItem(at: beside) }
        try files.copyItem(at: app, to: beside)
        if files.fileExists(atPath: place.path) { _ = try files.replaceItemAt(place, withItemAt: beside) } else { try files.moveItem(at: beside, to: place) }
    }
}
