import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

if ProcessInfo.processInfo.environment["INPUT_AWARENESS_FORCE_REGULAR"] == "1" {
    app.setActivationPolicy(.regular)
}

app.run()
