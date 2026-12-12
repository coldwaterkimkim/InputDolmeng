import AppKit
import ApplicationServices

enum FullScreenSpaceDetector {
    private static let fullScreenAttribute = "AXFullScreen" as CFString
    private static let frameTolerance: CGFloat = 2
    private static let fullScreenPresentationLayer = Int(CGWindowLevelForKey(.statusWindow)) + 1

    static func isFullScreenWindowVisible(screenWidths: [CGFloat], isCancelled: () -> Bool) -> Bool {
        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        guard !isCancelled() else { return false }
        return hasFullScreenWindow(in: windowInfo, screenWidths: screenWidths,
                                   isCancelled: isCancelled, matchesAccessibilityWindow: hasMatchingWindow)
    }

    static func hasFullScreenWindow(
        in windowInfo: [[String: Any]],
        screenWidths: [CGFloat],
        isCancelled: () -> Bool = { false },
        matchesAccessibilityWindow: @escaping (pid_t, [CGRect], () -> Bool) -> Bool
    ) -> Bool {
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
                screenWidths.contains(where: { abs($0 - frame.width) <= frameTolerance })
            {
                // macOS adds this transparent, app-owned menu-bar presentation window
                // only while that app is occupying a native full-screen Space.
                presentationMarkerProcesses.insert(processID)
            }
        }

        if presentationMarkerProcesses.contains(where: { visibleFramesByProcess[$0]?.isEmpty == false }) {
            return true
        }
        guard !visibleFramesByProcess.isEmpty, !isCancelled() else { return false }

        // AX requests to a single client stay serial. A few slow clients on
        // different connections should not each add a full timeout to a reveal.
        let lock = NSLock()
        var found = false
        func shouldStop() -> Bool { isCancelled() || lock.withLock { found } }
        DispatchQueue.concurrentPerform(iterations: min(3, visibleFramesByProcess.count)) { _ in
            while !shouldStop(), let client = lock.withLock({ visibleFramesByProcess.popFirst() }) {
                if matchesAccessibilityWindow(client.key, client.value, shouldStop) {
                    lock.withLock { found = true }
                    break
                }
            }
        }
        return found
    }

    private static func hasMatchingWindow(processID: pid_t, visibleFrames: [CGRect], isCancelled: () -> Bool) -> Bool {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement] else { return false }

        for window in windows {
            guard !isCancelled() else { return false }
            AXUIElementSetMessagingTimeout(window, 0.2)
            guard
                isFullScreen(window), !isCancelled(),
                let accessibilityFrame = frame(of: window, isCancelled: isCancelled)
            else { continue }
            if visibleFrames.contains(where: { approximatelyEqual($0, accessibilityFrame) }) {
                return true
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

    private static func frame(of window: AXUIElement, isCancelled: () -> Bool) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?

        guard
            AXUIElementCopyAttributeValue(
                window,
                kAXPositionAttribute as CFString,
                &positionValue
            ) == .success,
            !isCancelled(),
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

/// The main queue owns the lifecycle. One scan may be in flight and only the
/// latest pending screen snapshot is retained. A slow AX client never blocks UI.
final class FullScreenMonitor {
    typealias Probe = ([CGFloat], () -> Bool) -> Bool
    static let settlingInterval: TimeInterval = 0.35

    private final class Scan {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        func isCancelled() -> Bool { lock.withLock { cancelled } }
    }

    private let worker = DispatchQueue(label: "InputDolmeng.FullScreen", qos: .userInitiated)
    private let probe: Probe
    private var running: Scan?
    private var pending: [CGFloat]?
    private var settledCheck: Timer?
    private var latestWidths: [CGFloat] = []
    private(set) var isActive = false
    private(set) var isFullScreen: Bool?
    var onChange: (() -> Void)?

    init(probe: @escaping Probe = FullScreenSpaceDetector.isFullScreenWindowVisible) {
        self.probe = probe
    }

    func update(screenWidths: [CGFloat], afterTransition: Bool) {
        guard !isActive || afterTransition else { return }
        isActive = true
        request(screenWidths)
        guard afterTransition else { return }
        // Move one deadline rather than enqueueing a delayed job for every event.
        latestWidths = screenWidths
        let deadline = Date(timeIntervalSinceNow: Self.settlingInterval)
        if let settledCheck {
            settledCheck.fireDate = deadline
            return
        }
        let check = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.settledCheck = nil
            self.request(self.latestWidths)
        }
        settledCheck = check
        RunLoop.main.add(check, forMode: .common)
    }

    func stop() {
        isActive = false
        settledCheck?.invalidate()
        settledCheck = nil
        latestWidths = []
        pending = nil
        running?.cancel()
        isFullScreen = nil
    }

    private func request(_ screenWidths: [CGFloat]) {
        if let running {
            running.cancel()
            pending = screenWidths
            return
        }

        let scan = Scan()
        running = scan
        worker.async { [weak self, probe] in
            let result = autoreleasepool {
                !scan.isCancelled() && probe(screenWidths, scan.isCancelled)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = nil
                if let latest = self.pending {
                    self.pending = nil
                    self.request(latest)
                } else if self.isActive, !scan.isCancelled(), self.isFullScreen != result {
                    self.isFullScreen = result
                    self.onChange?()
                }
            }
        }
    }

    deinit { stop() }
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
    private let fullScreenMonitor = FullScreenMonitor()
    private var settlingUntil: TimeInterval = 0
    private var isDockIndicatorVisible = true
    private var screenEntries: [ScreenEntry] = []

    func start() {
        guard observers.isEmpty else { return }
        refreshScreenEntries()
        addObserver(center: NotificationCenter.default, name: NSApplication.didChangeScreenParametersNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.activeSpaceDidChangeNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.didActivateApplicationNotification)
        updateImageMonitors()
        fullScreenMonitor.onChange = { [weak self] in self?.positionDisplayIndicators() }
        positionDisplayIndicators()
    }

    func stop() {
        fullScreenMonitor.stop()
        settlingUntil = 0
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
            fullScreenMonitor.stop()
            teardownPanels()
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
        guard !observers.isEmpty, appSettings.global.placementMode == .followCaret,
              quartzCaretRect != quartzRect else { return }
        quartzCaretRect = quartzRect
        positionCaretIndicator()
    }

    func setDockIndicatorVisible(_ isVisible: Bool) {
        guard isDockIndicatorVisible != isVisible else { return }
        isDockIndicatorVisible = isVisible
        guard appSettings.global.placementMode == .fixed else { return }
        positionDisplayIndicators()
    }

    private func addObserver(center: NotificationCenter, name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.observers.isEmpty else { return }
            // An idle reveal or mode change can land inside the Space animation.
            // Remember that transition without starting any hidden scans.
            self.settlingUntil = ProcessInfo.processInfo.systemUptime + FullScreenMonitor.settlingInterval
            if name == NSApplication.didChangeScreenParametersNotification {
                self.refreshScreenEntries()
                self.positionDisplayIndicators(afterTransition: true)
            } else if self.fullScreenMonitor.isActive {
                // App and Space switches do not alter saved display geometry.
                // Reposition only if the asynchronous decision changes.
                self.fullScreenMonitor.update(screenWidths: self.screenEntries.map { $0.screen.frame.width },
                                              afterTransition: true)
            }
        }
        observers.append((center, observer))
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

    private func positionDisplayIndicators(afterTransition: Bool = false) {
        guard !observers.isEmpty else { return }
        if screenEntries.isEmpty {
            refreshScreenEntries()
        }

        if appSettings.global.placementMode == .followCaret {
            caretDisplayID = nil
            positionCaretIndicator()
            return
        }

        syncDisplayPanelIDs()

        // A window can enter or leave full screen while idle without an app or
        // Space change. Don't flash the previous decision on the next reveal.
        let global = appSettings.global
        guard currentResolvedSettings.shouldDisplay,
              global.alwaysShowsDockIndicator || (global.showsDockIndicator && isDockIndicatorVisible),
              let referenceScreen = screenEntries.first?.screen else {
            fullScreenMonitor.stop()
            hideDisplayPanels()
            return
        }

        if afterTransition || !fullScreenMonitor.isActive {
            fullScreenMonitor.update(screenWidths: screenEntries.map { $0.screen.frame.width },
                                     afterTransition: afterTransition || ProcessInfo.processInfo.systemUptime < settlingUntil)
        }
        // During startup or a return from Follow Caret, never flash fixed panels
        // in a full-screen Space before the first result is available.
        guard fullScreenMonitor.isFullScreen == false else {
            hideDisplayPanels()
            return
        }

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
        guard let entry = Self.caretScreen(at: midpoint, in: screenEntries, frame: { $0.screen.frame }) else {
            caretPanel?.hide()
            return
        }

        let panel = caretPanel ?? OverlayPanel(joinsFullScreenSpaces: true)
        if caretDisplayID != entry.displayID {
            panel.updateRendering(HaloView.Rendering(currentResolvedSettings).fitted(in: entry.screen.frame.size))
            caretPanel = panel
            caretDisplayID = entry.displayID
        }
        panel.followCaret(caret, on: entry.screen)
    }

    static func caretScreen<Screen>(at point: CGPoint, in screens: [Screen], frame: (Screen) -> CGRect) -> Screen? {
        // Keep AppKit's tie-break at a shared edge. A zero-width insertion point
        // can also land exactly on an outer edge that NSMouseInRect excludes.
        if let match = screens.first(where: { NSMouseInRect(point, frame($0), false) }) { return match }
        return screens.first {
            let bounds = frame($0)
            return point.x >= bounds.minX && point.x <= bounds.maxX &&
                point.y >= bounds.minY && point.y <= bounds.maxY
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
            panel.hide()
        }
    }

    private func refreshResolvedSettings() {
        currentResolvedSettings = appSettings.resolvedIndicatorSettings(for: currentSnapshot.state)
    }

    private func ensureDisplayPanel(key: PanelKey) -> OverlayPanel {
        if let panel = displayPanels[key] {
            return panel
        }

        let panel = OverlayPanel()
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
}
