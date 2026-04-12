import AppKit

let app = NSApplication.shared

if let rawValue = ProcessInfo.processInfo.environment["STATUS_ITEM_SMOKE_POLICY"]?.lowercased() {
    switch rawValue {
    case "regular":
        app.setActivationPolicy(.regular)
    case "accessory":
        app.setActivationPolicy(.accessory)
    case "prohibited":
        app.setActivationPolicy(.prohibited)
    default:
        break
    }
}

let delegate = StatusItemSmokeAppDelegate()
app.delegate = delegate
app.run()
