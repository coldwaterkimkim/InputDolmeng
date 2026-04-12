import AppKit

final class OverlayCoordinator {
    private var appSettings = AppSettings.makeDefaults()
    private var panels: [CGDirectDisplayID: OverlayPanel] = [:]
    private var currentSnapshot = InputSourceSnapshot.unknown
    private var currentResolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)
    private var latestPointerLocation = NSEvent.mouseLocation
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var activeDisplayID: CGDirectDisplayID?

    func start() {
        rebuildOverlayWindows()
        addObserver(center: NotificationCenter.default, name: NSApplication.didChangeScreenParametersNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.activeSpaceDidChangeNotification)
    }

    func stop() {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()

        teardownPanels()
    }

    func apply(settings: AppSettings) {
        appSettings = settings
        refreshResolvedSettings()

        for panel in panels.values {
            panel.updateResolvedSettings(currentResolvedSettings)
        }

        positionHalo()
    }

    func updateInputSource(_ snapshot: InputSourceSnapshot) {
        currentSnapshot = snapshot
        refreshResolvedSettings()

        for panel in panels.values {
            panel.updateResolvedSettings(currentResolvedSettings)
        }

        positionHalo()
    }

    func updatePointerLocation(_ point: CGPoint) {
        latestPointerLocation = point
        positionHalo()
    }

    private func addObserver(center: NotificationCenter, name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.handleEnvironmentChange()
        }
        observers.append((center, observer))
    }

    private func handleEnvironmentChange() {
        rebuildOverlayWindows()
        positionHalo()
    }

    private func rebuildOverlayWindows() {
        rebuildPanels()
    }

    private func rebuildPanels() {
        let screens = NSScreen.screens
        let activeDisplayIDs = Set(screens.compactMap(displayID(for:)))

        for (displayID, panel) in panels where !activeDisplayIDs.contains(displayID) {
            panel.close()
            panels.removeValue(forKey: displayID)
        }

        for screen in screens {
            guard let displayID = displayID(for: screen) else { continue }

            if let panel = panels[displayID] {
                panel.updateFrame(for: screen)
                panel.updateResolvedSettings(currentResolvedSettings)
            } else {
                let panel = OverlayPanel(screen: screen)
                panel.updateResolvedSettings(currentResolvedSettings)
                panels[displayID] = panel
            }
        }
    }

    private func teardownPanels() {
        panels.values.forEach { $0.close() }
        panels.removeAll()
    }

    private func positionHalo() {
        let screens = NSScreen.screens
        let activeScreen = screens.first(where: { $0.frame.contains(latestPointerLocation) }) ?? NSScreen.main

        guard
            let activeScreen,
            let displayID = displayID(for: activeScreen),
            let panel = panels[displayID]
        else {
            return
        }

        if activeDisplayID != displayID {
            if let activeDisplayID, let previousPanel = panels[activeDisplayID] {
                previousPanel.moveHalo(to: nil)
            }
            activeDisplayID = displayID
        }

        let localPoint = CGPoint(
            x: latestPointerLocation.x - activeScreen.frame.minX + CGFloat(currentResolvedSettings.offsetX),
            y: latestPointerLocation.y - activeScreen.frame.minY + CGFloat(currentResolvedSettings.offsetY)
        )

        panel.moveHalo(to: localPoint)
    }

    private func refreshResolvedSettings() {
        currentResolvedSettings = appSettings.resolvedIndicatorSettings(for: currentSnapshot.state)
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let value = screen.deviceDescription[key] as? NSNumber else { return nil }
        return CGDirectDisplayID(value.uint32Value)
    }
}
