import AppKit

final class StatusItemController: NSObject {
    var onQuit: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var statusOnlyMode = false
    private let stateMenuItem = NSMenuItem(title: "State: --", action: nil, keyEquivalent: "")
    private let sourceMenuItem = NSMenuItem(title: "Source: --", action: nil, keyEquivalent: "")
    private let overlayModeItem = NSMenuItem(title: "Overlay: A / Display Panels", action: nil, keyEquivalent: "")
    private lazy var statusMenu: NSMenu = buildMenu()

    override init() {
        super.init()
    }

    func update(snapshot: InputSourceSnapshot) {
        stateMenuItem.title = "State: \(snapshot.state.displayLabel)"
        sourceMenuItem.title = "Source: \(snapshot.localizedName)"
        statusItem?.button?.toolTip = snapshot.debugSummary
    }

    func install(statusOnly: Bool = false) {
        statusOnlyMode = statusOnly

        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem?.menu = statusMenu
        }

        refreshButtonAppearance()

        // Re-applying the button appearance on the next run loop is cheap and
        // avoids relying on pre-launch status bar state.
        DispatchQueue.main.async { [weak self] in
            self?.refreshButtonAppearance()
        }
    }

    private func refreshButtonAppearance() {
        guard let statusItem else { return }

        statusItem.isVisible = true
        statusItem.button?.toolTip = statusOnlyMode ? "InputAwareness (Status Only)" : "InputAwareness"
        statusItem.button?.image = nil
        statusItem.button?.font = .monospacedSystemFont(ofSize: 12, weight: .bold)
        statusItem.length = NSStatusItem.variableLength
        statusItem.button?.title = "IA"
    }

    private func buildMenu() -> NSMenu {
        stateMenuItem.isEnabled = false
        sourceMenuItem.isEnabled = false
        overlayModeItem.isEnabled = false

        let menu = NSMenu()
        menu.addItem(stateMenuItem)
        menu.addItem(sourceMenuItem)
        menu.addItem(overlayModeItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit InputAwareness", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc
    private func handleQuit() {
        onQuit?()
    }
}
