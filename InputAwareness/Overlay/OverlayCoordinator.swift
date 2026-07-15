import AppKit
import ApplicationServices

private enum FullScreenSpaceDetector {
    private static let fullScreenAttribute = "AXFullScreen" as CFString
    private static let frameTolerance: CGFloat = 2
    private static let fullScreenPresentationLayer = Int(CGWindowLevelForKey(.statusWindow)) + 1

    static func isFullScreenWindowVisible() -> Bool {
        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let currentProcessID = ProcessInfo.processInfo.processIdentifier
        var visibleFramesByProcess: [pid_t: [CGRect]] = [:]
        var presentationMarkerProcesses: Set<pid_t> = []

        for info in windowInfo {
            guard
                let processID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                processID != currentProcessID,
                let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                let bounds = info[kCGWindowBounds as String] as? [String: Any],
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else {
                continue
            }

            if layer == 0 {
                visibleFramesByProcess[processID, default: []].append(frame)
            } else if
                layer == fullScreenPresentationLayer,
                (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0,
                frame.height <= 100,
                NSScreen.screens.contains(where: { abs($0.frame.width - frame.width) <= frameTolerance })
            {
                // macOS adds this transparent, app-owned menu-bar presentation window
                // only while that app is occupying a native full-screen Space.
                presentationMarkerProcesses.insert(processID)
            }
        }

        if presentationMarkerProcesses.contains(where: { visibleFramesByProcess[$0]?.isEmpty == false }) {
            return true
        }

        for (processID, visibleFrames) in visibleFramesByProcess {
            let application = AXUIElementCreateApplication(processID)
            var windowsValue: CFTypeRef?
            guard
                AXUIElementCopyAttributeValue(
                    application,
                    kAXWindowsAttribute as CFString,
                    &windowsValue
                ) == .success,
                let windows = windowsValue as? [AXUIElement]
            else {
                continue
            }

            for window in windows where isFullScreen(window) {
                guard let accessibilityFrame = frame(of: window) else { continue }
                if visibleFrames.contains(where: { approximatelyEqual($0, accessibilityFrame) }) {
                    return true
                }
            }
        }

        return false
    }

    private static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(window, fullScreenAttribute, &value) == .success,
            let number = value as? NSNumber
        else {
            return false
        }

        return number.boolValue
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?

        guard
            AXUIElementCopyAttributeValue(
                window,
                kAXPositionAttribute as CFString,
                &positionValue
            ) == .success,
            AXUIElementCopyAttributeValue(
                window,
                kAXSizeAttribute as CFString,
                &sizeValue
            ) == .success,
            let positionValue,
            let sizeValue,
            CFGetTypeID(positionValue) == AXValueGetTypeID(),
            CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else {
            return nil
        }

        let positionAXValue = positionValue as! AXValue
        let sizeAXValue = sizeValue as! AXValue
        var position = CGPoint.zero
        var size = CGSize.zero
        guard
            AXValueGetValue(positionAXValue, .cgPoint, &position),
            AXValueGetValue(sizeAXValue, .cgSize, &size)
        else {
            return nil
        }

        return CGRect(origin: position, size: size)
    }

    private static func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= frameTolerance
            && abs(lhs.minY - rhs.minY) <= frameTolerance
            && abs(lhs.width - rhs.width) <= frameTolerance
            && abs(lhs.height - rhs.height) <= frameTolerance
    }
}

final class OverlayCoordinator {
    private struct ScreenEntry {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
    }

    private struct PanelKey: Hashable {
        let displayID: CGDirectDisplayID
        let indicatorID: String
    }

    var onDisplayIndicatorOriginChange: ((String, CGPoint, CGSize) -> Void)?
    var onDisplayIndicatorReferenceScreenSizeInferred: ((CGSize) -> Void)?

    private var appSettings = AppSettings.makeDefaults()
    private var displayPanels: [PanelKey: OverlayPanel] = [:]
    private var currentSnapshot = InputSourceSnapshot.unknown
    private var currentResolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isDockIndicatorVisible = true
    private var isDisplayIndicatorEditingEnabled = false
    private var isFullScreenSuppressed = false
    private var screenEntries: [ScreenEntry] = []

    func start() {
        refreshScreenEntries()
        addObserver(center: NotificationCenter.default, name: NSApplication.didChangeScreenParametersNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.activeSpaceDidChangeNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.didActivateApplicationNotification)
        refreshFullScreenSuppression()
        positionDisplayIndicators()
    }

    func stop() {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()

        teardownPanels()
        screenEntries.removeAll()
    }

    func apply(settings: AppSettings) {
        appSettings = settings
        let previousResolvedSettings = currentResolvedSettings
        refreshResolvedSettings()

        if previousResolvedSettings != currentResolvedSettings {
            for panel in displayPanels.values {
                panel.updateResolvedSettings(currentResolvedSettings)
            }
        }

        syncDisplayPanelIDs()
        positionDisplayIndicators()
    }

    func updateInputSource(_ snapshot: InputSourceSnapshot) {
        currentSnapshot = snapshot
        let previousResolvedSettings = currentResolvedSettings
        refreshResolvedSettings()

        if previousResolvedSettings != currentResolvedSettings {
            for panel in displayPanels.values {
                panel.updateResolvedSettings(currentResolvedSettings)
            }
        }

        positionDisplayIndicators()
    }

    func setDockIndicatorVisible(_ isVisible: Bool) {
        guard isDockIndicatorVisible != isVisible else { return }
        isDockIndicatorVisible = isVisible
        positionDisplayIndicators()
    }

    func setDisplayIndicatorEditingEnabled(_ isEnabled: Bool) {
        isDisplayIndicatorEditingEnabled = isEnabled
        if isEnabled {
            isDockIndicatorVisible = true
        }
        updateDisplayInteraction()
        positionDisplayIndicators()
    }

    private func addObserver(center: NotificationCenter, name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.handleEnvironmentChange()
        }
        observers.append((center, observer))
    }

    private func handleEnvironmentChange() {
        refreshScreenEntries()
        refreshFullScreenSuppression()
        positionDisplayIndicators()

        // Full-screen attributes can settle just after the Space transition notification.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.refreshFullScreenSuppression()
            self.positionDisplayIndicators()
        }
    }

    private func refreshFullScreenSuppression() {
        isFullScreenSuppressed = FullScreenSpaceDetector.isFullScreenWindowVisible()
    }

    private func refreshScreenEntries() {
        screenEntries = NSScreen.screens.compactMap { screen in
            guard let displayID = displayID(for: screen) else { return nil }
            return ScreenEntry(screen: screen, displayID: displayID)
        }
    }

    private func teardownPanels() {
        displayPanels.values.forEach { $0.close() }
        displayPanels.removeAll()
    }

    private func syncDisplayPanelIDs() {
        let activeIndicatorIDs = Set(appSettings.global.displayIndicators.map(\.id))
        let activeDisplayIDs = Set(screenEntries.map(\.displayID))

        for (key, panel) in displayPanels
            where !activeIndicatorIDs.contains(key.indicatorID) || !activeDisplayIDs.contains(key.displayID) {
            panel.close()
            displayPanels.removeValue(forKey: key)
        }
    }

    private func positionDisplayIndicators() {
        if screenEntries.isEmpty {
            refreshScreenEntries()
        }

        syncDisplayPanelIDs()

        guard shouldShowDisplayIndicators else {
            hideDisplayPanels()
            return
        }

        guard let referenceScreen = screenEntries.first?.screen else {
            hideDisplayPanels()
            return
        }

        let interactive = isDisplayIndicatorEditingEnabled
        let renderedSettings = settingsForRendering(on: referenceScreen)
        let indicatorSize = HaloView.visualSize(for: renderedSettings)

        if persistInferredLegacyReferenceSizeIfNeeded(indicatorSize: indicatorSize) {
            return
        }

        for entry in screenEntries {
            let renderedSettings = settingsForRendering(on: entry.screen)

            for indicator in appSettings.global.displayIndicators {
                let key = PanelKey(displayID: entry.displayID, indicatorID: indicator.id)
                let panel = ensureDisplayPanel(key: key)
                panel.updateResolvedSettings(renderedSettings)
                panel.setInteractive(interactive)
                panel.move(
                    to: displayIndicatorCenter(for: indicator, in: entry.screen, settings: renderedSettings),
                    on: entry.screen
                )
            }
        }
    }

    private func persistInferredLegacyReferenceSizeIfNeeded(indicatorSize: CGSize) -> Bool {
        guard
            appSettings.global.displayIndicators.contains(where: { $0.referenceScreenSize == nil }),
            let referenceScreenSize = DisplayIndicatorGeometry.inferredLegacyReferenceScreenSize(
                indicatorSize: indicatorSize,
                candidateScreenSizes: screenEntries.map { $0.screen.frame.size },
                allIndicators: appSettings.global.displayIndicators
            )
        else {
            return false
        }

        onDisplayIndicatorReferenceScreenSizeInferred?(referenceScreenSize)
        return onDisplayIndicatorReferenceScreenSizeInferred != nil
    }

    private func hideDisplayPanels() {
        for panel in displayPanels.values {
            panel.setInteractive(false)
            panel.hide()
        }
    }

    private func updateDisplayInteraction() {
        let interactive = isDisplayIndicatorEditingEnabled && shouldShowDisplayIndicators
        for panel in displayPanels.values {
            panel.setInteractive(interactive)
        }
    }

    private var shouldShowDisplayIndicators: Bool {
        !isFullScreenSuppressed
            && currentResolvedSettings.shouldDisplay
            && (
                appSettings.global.showsDockIndicator
                    || appSettings.global.alwaysShowsDockIndicator
                    || isDisplayIndicatorEditingEnabled
            )
            && (
                appSettings.global.alwaysShowsDockIndicator
                    || isDockIndicatorVisible
                    || isDisplayIndicatorEditingEnabled
            )
    }

    private func activeScreenEntry() -> ScreenEntry? {
        let currentMouseLocation = NSEvent.mouseLocation
        return screenEntries.first(where: { $0.screen.frame.contains(currentMouseLocation) })
            ?? screenEntries.first(where: { $0.screen == NSScreen.main })
            ?? screenEntries.first
    }

    private func refreshResolvedSettings() {
        currentResolvedSettings = appSettings.resolvedIndicatorSettings(for: currentSnapshot.state)
    }

    private func ensureDisplayPanel(key: PanelKey) -> OverlayPanel {
        if let panel = displayPanels[key] {
            return panel
        }

        let panel = OverlayPanel()
        panel.updateResolvedSettings(currentResolvedSettings)
        panel.onHaloDragged = { [weak self] centerPoint in
            self?.handleDisplayHaloDragged(indicatorID: key.indicatorID, centerPoint: centerPoint)
        }
        panel.onHaloDragEnded = { [weak self] centerPoint in
            self?.handleDisplayHaloDragged(indicatorID: key.indicatorID, centerPoint: centerPoint)
        }
        displayPanels[key] = panel
        return panel
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let value = screen.deviceDescription[key] as? NSNumber else { return nil }
        return CGDirectDisplayID(value.uint32Value)
    }

    private func displayIndicatorCenter(
        for indicator: DisplayIndicatorPlacement,
        in screen: NSScreen,
        settings: ResolvedIndicatorSettings
    ) -> CGPoint {
        let indicatorSize = HaloView.visualSize(for: settings)
        let origin = displayIndicatorOrigin(for: indicator, in: screen, indicatorSize: indicatorSize)

        return CGPoint(
            x: screen.frame.minX + origin.x + (indicatorSize.width / 2),
            y: screen.frame.minY + origin.y + (indicatorSize.height / 2)
        )
    }

    private func displayIndicatorOrigin(
        for indicator: DisplayIndicatorPlacement,
        in screen: NSScreen,
        indicatorSize: CGSize
    ) -> CGPoint {
        let referenceScreenSize = DisplayIndicatorGeometry.referenceScreenSize(
            for: indicator,
            indicatorSize: indicatorSize,
            targetScreenSize: screen.frame.size,
            candidateScreenSizes: screenEntries.map { $0.screen.frame.size },
            allIndicators: appSettings.global.displayIndicators
        )

        return DisplayIndicatorGeometry.origin(
            for: indicator,
            targetScreenSize: screen.frame.size,
            indicatorSize: indicatorSize,
            referenceScreenSize: referenceScreenSize
        )
    }

    private func handleDisplayHaloDragged(indicatorID: String, centerPoint: CGPoint) {
        guard let screen = screen(containing: centerPoint) else { return }
        let origin = displayIndicatorOrigin(from: centerPoint, in: screen)
        onDisplayIndicatorOriginChange?(indicatorID, origin, screen.frame.size)
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        screenEntries.first(where: { $0.screen.frame.contains(point) })?.screen
            ?? activeScreenEntry()?.screen
    }

    private func displayIndicatorOrigin(from centerPoint: CGPoint, in screen: NSScreen) -> CGPoint {
        let indicatorSize = HaloView.visualSize(for: settingsForRendering(on: screen))
        let halfWidth = indicatorSize.width / 2
        let halfHeight = indicatorSize.height / 2
        let maxX = max(0, screen.frame.width - indicatorSize.width)
        let maxY = max(0, screen.frame.height - indicatorSize.height)

        let localOrigin = CGPoint(
            x: centerPoint.x - screen.frame.minX - halfWidth,
            y: centerPoint.y - screen.frame.minY - halfHeight
        )

        return CGPoint(
            x: min(max(round(localOrigin.x), 0), maxX),
            y: min(max(round(localOrigin.y), 0), maxY)
        )
    }

    private func settingsForRendering(on screen: NSScreen) -> ResolvedIndicatorSettings {
        HaloView.settings(currentResolvedSettings, fittingIn: screen.frame.size)
    }
}
