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

/// Follow atomic file replacement as well as in-place edits. When the selected
/// file disappears, watch its directory until the same name becomes available.
final class IndicatorFileMonitor {
    private let path: String
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?

    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        self.onChange = onChange
        observe()
    }

    deinit { source?.cancel() }

    private func observe() {
        source?.cancel()
        let file = open(path, O_EVTONLY | O_CLOEXEC)
        let missing = file < 0
        let fd = missing ? open((path as NSString).deletingLastPathComponent, O_EVTONLY | O_CLOEXEC) : file
        guard fd >= 0 else { source = nil; return }

        let next = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .attrib, .revoke], queue: .main
        )
        next.setCancelHandler { close(fd) }
        next.setEventHandler { [weak self] in
            guard let self else { return }
            if missing && !FileManager.default.fileExists(atPath: self.path) { return }
            self.observe()
            self.onChange()
        }
        source = next
        next.resume()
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
    private var caretPanel: OverlayPanel?
    private var caretDisplayID: CGDirectDisplayID?
    private var quartzCaretRect: CGRect?
    private var currentSnapshot = InputSourceSnapshot.unknown
    private var currentResolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var imageMonitors: [String: IndicatorFileMonitor] = [:]
    private var settledEnvironmentCheck: DispatchWorkItem?
    private var isDockIndicatorVisible = true
    private var isDisplayIndicatorEditingEnabled = false
    private var isFullScreenSuppressed = false
    private var screenEntries: [ScreenEntry] = []

    func start() {
        guard observers.isEmpty else { return }
        refreshScreenEntries()
        addObserver(center: NotificationCenter.default, name: NSApplication.didChangeScreenParametersNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.activeSpaceDidChangeNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.didActivateApplicationNotification)
        updateImageMonitors()
        refreshFullScreenSuppression()
        positionDisplayIndicators()
    }

    func stop() {
        settledEnvironmentCheck?.cancel()
        settledEnvironmentCheck = nil
        imageMonitors.removeAll()
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()

        teardownPanels()
        screenEntries.removeAll()
    }

    func apply(settings: AppSettings) {
        let placementChanged = appSettings.global.placementMode != settings.global.placementMode
        appSettings = settings
        if placementChanged {
            settledEnvironmentCheck?.cancel()
            settledEnvironmentCheck = nil
            teardownPanels()
            refreshFullScreenSuppression()
        }
        updateImageMonitors()
        refreshResolvedSettings()
        positionDisplayIndicators()
    }

    func updateInputSource(_ snapshot: InputSourceSnapshot) {
        currentSnapshot = snapshot
        refreshResolvedSettings()
        positionDisplayIndicators()
    }

    func updateCaret(_ quartzRect: CGRect?) {
        guard appSettings.global.placementMode == .followCaret, quartzCaretRect != quartzRect else { return }
        quartzCaretRect = quartzRect
        positionCaretIndicator()
    }

    func setDockIndicatorVisible(_ isVisible: Bool) {
        guard isDockIndicatorVisible != isVisible else { return }
        isDockIndicatorVisible = isVisible
        guard appSettings.global.placementMode == .fixed else { return }
        positionDisplayIndicators()
    }

    func setDisplayIndicatorEditingEnabled(_ isEnabled: Bool) {
        isDisplayIndicatorEditingEnabled = isEnabled
        if isEnabled {
            isDockIndicatorVisible = true
        }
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

        // Only the latest transition needs the delayed full-screen check.
        settledEnvironmentCheck?.cancel()
        guard appSettings.global.placementMode == .fixed else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self, !self.observers.isEmpty else { return }
            self.settledEnvironmentCheck = nil
            let wasSuppressed = self.isFullScreenSuppressed
            self.refreshFullScreenSuppression()
            if self.isFullScreenSuppressed != wasSuppressed { self.positionDisplayIndicators() }
        }
        settledEnvironmentCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: check)
    }

    private func updateImageMonitors() {
        guard !observers.isEmpty else { return }
        let global = appSettings.global
        guard global.showsDockIndicator || (global.placementMode == .fixed && global.alwaysShowsDockIndicator) else {
            imageMonitors.removeAll()
            return
        }
        // Keep at most one subscription per configured source, independent of
        // panel count. Input-source changes and caret motion do not reopen files.
        let paths = Set(InputSourceState.allCases.compactMap { source -> String? in
            let settings = appSettings.resolvedIndicatorSettings(for: source)
            return settings.shouldDisplay && settings.style == .customImage ? settings.customImagePath : nil
        })
        imageMonitors = imageMonitors.filter { paths.contains($0.key) }
        for path in paths where imageMonitors[path] == nil {
            imageMonitors[path] = IndicatorFileMonitor(path: path) { [weak self] in
                guard let self, self.currentResolvedSettings.customImagePath == path,
                      self.currentResolvedSettings.style == .customImage else { return }
                self.positionDisplayIndicators()
            }
        }
    }

    private func refreshFullScreenSuppression() {
        isFullScreenSuppressed = appSettings.global.placementMode == .fixed && FullScreenSpaceDetector.isFullScreenWindowVisible()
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
        caretPanel?.close()
        caretPanel = nil
        caretDisplayID = nil
        quartzCaretRect = nil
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

        if appSettings.global.placementMode == .followCaret {
            caretDisplayID = nil
            positionCaretIndicator()
            return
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
        let rendering = HaloView.Rendering(currentResolvedSettings)
        let indicatorSize = rendering.fitted(in: referenceScreen.frame.size).visualSize

        if persistInferredLegacyReferenceSizeIfNeeded(indicatorSize: indicatorSize) {
            return
        }

        for entry in screenEntries {
            let fitted = rendering.fitted(in: entry.screen.frame.size)

            for indicator in appSettings.global.displayIndicators {
                let key = PanelKey(displayID: entry.displayID, indicatorID: indicator.id)
                let panel = ensureDisplayPanel(key: key)
                panel.updateRendering(fitted)
                panel.setInteractive(interactive)
                panel.move(
                    to: displayIndicatorCenter(for: indicator, in: entry.screen, indicatorSize: fitted.visualSize),
                    on: entry.screen
                )
            }
        }
    }

    private func positionCaretIndicator() {
        guard currentResolvedSettings.shouldDisplay, appSettings.global.showsDockIndicator,
              let rect = quartzCaretRect, let primaryScreen = screenEntries.first?.screen else {
            caretPanel?.hide()
            return
        }

        // Accessibility coordinates grow down from the primary display's top-left;
        // AppKit points grow up from its bottom-left, including on secondary displays.
        let caret = CGRect(x: rect.minX, y: primaryScreen.frame.maxY - rect.maxY,
                           width: rect.width, height: rect.height)
        let midpoint = CGPoint(x: caret.midX, y: caret.midY)
        guard let entry = screenEntries.first(where: { NSMouseInRect(midpoint, $0.screen.frame, false) }) else {
            caretPanel?.hide()
            return
        }

        let panel = caretPanel ?? OverlayPanel(joinsFullScreenSpaces: true)
        if caretDisplayID != entry.displayID {
            panel.updateRendering(rendering(on: entry.screen))
            caretPanel = panel
            caretDisplayID = entry.displayID
        }
        panel.followCaret(caret, on: entry.screen)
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
        indicatorSize: CGSize
    ) -> CGPoint {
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
        let indicatorSize = rendering(on: screen).visualSize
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

    private func rendering(on screen: NSScreen) -> HaloView.Rendering {
        HaloView.Rendering(currentResolvedSettings).fitted(in: screen.frame.size)
    }
}
