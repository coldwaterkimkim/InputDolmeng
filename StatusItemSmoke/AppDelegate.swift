import AppKit

final class StatusItemSmokeAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let logURL: URL = {
        let customPath = ProcessInfo.processInfo.environment["STATUS_ITEM_SMOKE_LOG"]
        return URL(fileURLWithPath: customPath ?? "/tmp/status-item-smoke.log")
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()
        appendLog("launch bundle=\(Bundle.main.bundleIdentifier ?? "nil") lsui=\(bundleLSUIElement) policy=\(NSApp.activationPolicy().rawValue)")
        logSnapshot(label: "immediate")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.logSnapshot(label: "after_0_5s")
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.logSnapshot(label: "after_2_0s")
        }
    }

    private var bundleLSUIElement: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool) ?? false
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "IASMOKE"
        item.button?.font = .monospacedSystemFont(ofSize: 12, weight: .bold)
        item.button?.toolTip = "Status item smoke test"
        item.isVisible = true
        item.menu = buildMenu()
        statusItem = item
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let infoItem = NSMenuItem(title: "Policy: \(policyLabel)", action: nil, keyEquivalent: "")
        infoItem.isEnabled = false
        menu.addItem(infoItem)

        let bundleItem = NSMenuItem(title: "LSUIElement: \(bundleLSUIElement ? "true" : "false")", action: nil, keyEquivalent: "")
        bundleItem.isEnabled = false
        menu.addItem(bundleItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit StatusItemSmoke", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private var policyLabel: String {
        switch NSApp.activationPolicy() {
        case .regular:
            return "regular"
        case .accessory:
            return "accessory"
        case .prohibited:
            return "prohibited"
        @unknown default:
            return "unknown"
        }
    }

    private func logSnapshot(label: String) {
        let buttonExists = statusItem?.button != nil
        let buttonWindowExists = statusItem?.button?.window != nil
        let itemVisible = statusItem?.isVisible ?? false
        let title = statusItem?.button?.title ?? "nil"
        appendLog("\(label) title=\(title) itemVisible=\(itemVisible) buttonExists=\(buttonExists) buttonWindow=\(buttonWindowExists)")
    }

    private func appendLog(_ line: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let payload = "[\(timestamp)] \(line)\n"
        let data = Data(payload.utf8)

        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    @objc
    private func handleQuit() {
        NSApp.terminate(nil)
    }
}
