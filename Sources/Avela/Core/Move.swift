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
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move Avela to your Applications folder?"
        alert.informativeText = "It can only update itself from there."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            try put(here, at: there)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Avela couldn’t be moved."
            alert.informativeText = "Drag it into Applications in the Finder."
            alert.runModal()
            return false
        }
        let task = Process()
        task.executableURL = URL(filePath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; open \"$0\"", there.path]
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
