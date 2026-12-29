import AppKit

// Avela asks a fresh copy of itself what it may do by now. The one that is running
// can learn that only after it was opened again.
if CommandLine.arguments.contains(Fresh.see) { exit(Eyes.allowed ? 0 : 1) }
if CommandLine.arguments.contains(Fresh.click) { exit(Hands.allowed ? 0 : 1) }

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
