import AppKit

// Entry point. Runs as a background agent (no Dock icon); the LSUIElement key in
// Info.plist does the same when launched from the .app bundle, but we set the
// activation policy in code too so `swift run` behaves identically.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
