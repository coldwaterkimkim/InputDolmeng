import AppKit

final class StatusItemController: NSObject {
    private enum AppSurface {
        static let name = "울트라돌멩의 인풋소스인디케이터"
    }

    var onOpenSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var statusOnlyMode = false
    private var isStatusItemVisible = false
    private lazy var menuBarImage = makeMenuBarImage()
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

    func install(statusOnly: Bool = false, isVisible: Bool = true) {
        statusOnlyMode = statusOnly
        setVisible(isVisible, forceRecreate: isVisible)

        // Re-applying the button appearance on the next run loop is cheap and
        // avoids relying on pre-launch status bar state.
        DispatchQueue.main.async { [weak self] in
            self?.setVisible(isVisible, forceRecreate: isVisible)
        }
    }

    private func refreshButtonAppearance() {
        guard let statusItem else { return }

        statusItem.button?.toolTip = statusOnlyMode ? "\(AppSurface.name) (Status Only)" : AppSurface.name
        statusItem.length = NSStatusItem.squareLength
        statusItem.button?.title = ""
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.imageScaling = .scaleProportionallyDown
        statusItem.button?.image = menuBarImage
        statusItem.button?.target = self
        statusItem.button?.action = #selector(handleStatusItemClick(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func setVisible(_ isVisible: Bool) {
        setVisible(isVisible, forceRecreate: false)
    }

    private func setVisible(_ isVisible: Bool, forceRecreate: Bool) {
        if isVisible {
            if forceRecreate || statusItem == nil || isStatusItemVisible == false {
                recreateStatusItem()
            } else {
                refreshButtonAppearance()
            }
        } else if statusItem != nil || isStatusItemVisible {
            removeStatusItem()
        }

        isStatusItemVisible = isVisible
    }

    private func recreateStatusItem() {
        removeStatusItem()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshButtonAppearance()
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    private func makeMenuBarImage() -> NSImage? {
        let size = NSSize(width: 18, height: 14)
        let image = NSImage(size: size)
        image.lockFocus()

        NSColor.black.setStroke()
        NSColor.black.setFill()

        let outline = NSBezierPath(
            roundedRect: NSRect(x: 1, y: 3, width: 16, height: 9),
            xRadius: 2,
            yRadius: 2
        )
        outline.lineWidth = 1.4
        outline.stroke()

        for row in 0..<2 {
            for column in 0..<4 {
                let rect = NSRect(
                    x: 3 + CGFloat(column) * 3.2,
                    y: 7 + CGFloat(row) * -2.1,
                    width: 1.5,
                    height: 1.3
                )
                NSBezierPath(roundedRect: rect, xRadius: 0.4, yRadius: 0.4).fill()
            }
        }

        let spaceBar = NSRect(x: 5.2, y: 4.5, width: 7.6, height: 1.2)
        NSBezierPath(roundedRect: spaceBar, xRadius: 0.5, yRadius: 0.5).fill()

        image.unlockFocus()
        image.isTemplate = true
        image.size = size
        return image
    }

    private func buildMenu() -> NSMenu {
        stateMenuItem.isEnabled = false
        sourceMenuItem.isEnabled = false
        overlayModeItem.isEnabled = false

        let menu = NSMenu()
        let settingsItem = NSMenuItem(title: "Open Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(stateMenuItem)
        menu.addItem(sourceMenuItem)
        menu.addItem(overlayModeItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit \(AppSurface.name)", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc
    private func handleStatusItemClick(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            onOpenSettings?()
            return
        }

        let isSecondaryClick = event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)

        if isSecondaryClick {
            showContextMenu()
        } else {
            onOpenSettings?()
        }
    }

    private func showContextMenu() {
        guard let statusItem else { return }
        statusItem.menu = statusMenu
        statusItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.menu = nil
        }
    }

    @objc
    private func handleOpenSettings() {
        onOpenSettings?()
    }

    @objc
    private func handleQuit() {
        onQuit?()
    }
}
