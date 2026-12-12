import AppKit
import Carbon

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let requestedOpenSettingsOnLaunch: Bool? = {
        let environment = ProcessInfo.processInfo.environment
        if let legacyValue = environment["INPUT_AWARENESS_SHOW_CONTROL_PANEL"] {
            return legacyValue == "1"
        }
        if let explicitValue = environment["INPUT_AWARENESS_OPEN_SETTINGS_ON_LAUNCH"] {
            return explicitValue == "1"
        }
        return nil
    }()
    private let statusOnlyMode = ProcessInfo.processInfo.environment["INPUT_AWARENESS_STATUS_ONLY"] == "1"
    private let inputSourceMonitor = InputSourceMonitor()
    private let settingsStore = SettingsStore.shared
    private lazy var userActivityMonitor = UserActivityMonitor()
    private lazy var overlayCoordinator = OverlayCoordinator()
    private lazy var caretMonitor = CaretMonitor()
    private let caretHelper = CaretHelperBridge()
    private let statusItemController = StatusItemController()
    private let alwaysShowHotKeyMonitor = GlobalHotKeyMonitor()
    private var controlPanelController: ControlPanelController?
    private var displayIndicatorLayoutWindowController: DisplayIndicatorLayoutWindowController?
    private var dockIndicatorIdleTimer: Timer?
    private var caretIsVisible = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItemController.install(
            statusOnly: statusOnlyMode,
            isVisible: settingsStore.settings.global.showsMenuBarIcon
        )
        alwaysShowHotKeyMonitor.onHotKey = { [weak self] in
            self?.toggleAlwaysShowIndicator()
        }
        if !statusOnlyMode { configureAlwaysShowHotKey(settingsStore.settings.global) }
        if shouldOpenSettingsOnLaunch {
            showSettings()
        }

        statusItemController.onQuit = {
            NSApp.terminate(nil)
        }
        statusItemController.onOpenSettings = { [weak self] in
            self?.showSettings()
        }

        settingsStore.onChange = { [weak self] settings in
            guard let self else { return }
            self.statusItemController.setVisible(settings.global.showsMenuBarIcon)
            guard !self.statusOnlyMode else { return }
            if settings.global.placementMode == .followCaret {
                self.displayIndicatorLayoutWindowController?.close()
            }
            self.configureAlwaysShowHotKey(settings.global)
            self.overlayCoordinator.apply(settings: settings)
            self.handleUserActivity()
            self.refreshMonitoring()
        }

        inputSourceMonitor.onSnapshotChange = { [weak self] snapshot in
            guard let self else { return }
            if !self.statusOnlyMode {
                self.overlayCoordinator.updateInputSource(snapshot)
                self.handleUserActivity()
                self.refreshMonitoring()
            }
            self.statusItemController.update(snapshot: snapshot)
            self.controlPanelController?.update(snapshot: snapshot)
            self.displayIndicatorLayoutWindowController?.inputSourceDidChange()
        }

        caretMonitor.onCaretChange = { [weak self] rect in
            guard let self else { return }
            let entering = !self.caretIsVisible && rect != nil
            self.caretIsVisible = rect != nil
            if entering {
                // A per-document input source can switch after app activation.
                // Refresh once when the badge becomes visible.
                self.inputSourceMonitor.refreshForCaretEntry()
                // A hidden language can stop the monitor in the callback above.
                guard self.caretIsVisible else { return }
            }
            self.overlayCoordinator.updateCaret(rect)
        }
        caretHelper.onCaretChange = { [weak self] bundleID, frame, sampleTime in
            let quartz = frame.flatMap { frame in
                NSScreen.screens.first.map { screen in
                    CGRect(x: frame.minX, y: screen.frame.maxY - frame.maxY,
                           width: frame.width, height: frame.height)
                }
            }
            self?.caretMonitor.updateSupplementalCaret(bundleID: bundleID, quartzRect: quartz,
                                                       sampledAtUptime: sampleTime)
        }
        caretHelper.onStateChange = { [weak self] state in
            self?.controlPanelController?.updateCaretHelper(state)
        }
        userActivityMonitor.onActivity = { [weak self] in
            self?.handleUserActivity()
        }
        overlayCoordinator.onDisplayIndicatorOriginChange = { [weak self] indicatorID, origin, screenSize in
            self?.settingsStore.updateGlobal { global in
                guard let index = global.displayIndicators.firstIndex(where: { $0.id == indicatorID }) else { return }
                global.displayIndicators[index].originX = origin.x
                global.displayIndicators[index].originY = origin.y
                global.displayIndicators[index].referenceScreenWidth = Double(screenSize.width)
                global.displayIndicators[index].referenceScreenHeight = Double(screenSize.height)
                global.displayIndicators[index].edgeAnchor = nil
            }
        }
        overlayCoordinator.onDisplayIndicatorReferenceScreenSizeInferred = { [weak self] screenSize in
            self?.settingsStore.updateGlobal { global in
                for index in global.displayIndicators.indices where global.displayIndicators[index].referenceScreenSize == nil {
                    global.displayIndicators[index].referenceScreenWidth = Double(screenSize.width)
                    global.displayIndicators[index].referenceScreenHeight = Double(screenSize.height)
                }
            }
        }

        statusItemController.update(snapshot: inputSourceMonitor.currentSnapshot)

        DispatchQueue.main.async { [weak self] in
            self?.startRuntime()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !statusOnlyMode else { return }
        userActivityMonitor.refreshKeyboardMonitoring()
        refreshMonitoring()
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsStore.flushPendingChanges()
        if !statusOnlyMode {
            userActivityMonitor.stop()
            caretHelper.stop()
            caretMonitor.stop()
            dockIndicatorIdleTimer?.invalidate()
            dockIndicatorIdleTimer = nil
            displayIndicatorLayoutWindowController?.close()
        }
        alwaysShowHotKeyMonitor.stop()
        inputSourceMonitor.stop()
        if !statusOnlyMode {
            overlayCoordinator.stop()
        }
    }

    private var shouldOpenSettingsOnLaunch: Bool {
        if let requestedOpenSettingsOnLaunch {
            return requestedOpenSettingsOnLaunch
        }
        return !settingsStore.settings.global.showsMenuBarIcon
    }

    private func startRuntime() {
        if !statusOnlyMode {
            overlayCoordinator.apply(settings: settingsStore.settings)
            overlayCoordinator.start()
        }

        // start delivers an initial snapshot through the same path as later switches.
        inputSourceMonitor.start()
    }

    private func makeControlPanelController() -> ControlPanelController {
        if let controlPanelController {
            return controlPanelController
        }

        let controller = ControlPanelController()
        controller.update(snapshot: inputSourceMonitor.currentSnapshot)
        controller.onRegisterShortcut = { [weak self] shortcut in
            guard let self, !self.statusOnlyMode,
                  self.settingsStore.settings.global.placementMode == .fixed else { return false }
            let registered = self.alwaysShowHotKeyMonitor.start(shortcut: shortcut)
            if registered { self.controlPanelController?.updateShortcutAvailability(true) }
            return registered
        }
        controller.updateShortcutAvailability(statusOnlyMode || alwaysShowHotKeyMonitor.isAvailable)
        controller.onQuit = {
            NSApp.terminate(nil)
        }
        controller.onOpenDisplayIndicatorLayout = { [weak self] in
            self?.openDisplayIndicatorLayoutWindow()
        }
        controller.onRequestAccessibilityAccess = { [weak self] in
            self?.userActivityMonitor.requestAccessibilityAccess()
        }
        controller.onSelectFollowCaret = { [weak self] in
            self?.userActivityMonitor.offerAccessibilityAccessOnce()
        }
        controller.onInstallCaretHelper = { [weak self] in
            guard let self, self.settingsStore.settings.global.placementMode == .followCaret else { return }
            self.caretHelper.installAndStart()
        }
        controller.updateCaretHelper(caretHelper.state)
        controller.onWindowWillClose = { [weak self, weak controller] in
            guard let self else { return }
            if self.controlPanelController === controller {
                self.controlPanelController = nil
            }
        }
        controlPanelController = controller
        return controller
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func showSettings() {
        makeControlPanelController().showIfNeeded()
    }

    private func openDisplayIndicatorLayoutWindow() {
        guard settingsStore.settings.global.placementMode == .fixed else { return }
        let location = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(location) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let targetScreen else { return }

        displayIndicatorLayoutWindowController?.close()
        let controller = DisplayIndicatorLayoutWindowController(
            targetScreen: targetScreen,
            currentSnapshotProvider: { [weak self] in
                self?.inputSourceMonitor.currentSnapshot ?? .unknown
            }
        )
        controller.onWindowWillClose = { [weak self, weak controller] in
            guard let self else { return }
            if self.displayIndicatorLayoutWindowController === controller {
                self.displayIndicatorLayoutWindowController = nil
            }
        }
        displayIndicatorLayoutWindowController = controller
        controller.showWindowAndActivate()
    }

    private func refreshMonitoring() {
        guard !statusOnlyMode else { return }

        let settings = settingsStore.settings
        let shouldDisplay = settings
            .resolvedIndicatorSettings(for: inputSourceMonitor.currentSnapshot.state)
            .shouldDisplay
        if settings.global.placementMode == .followCaret, shouldDisplay, settings.global.showsDockIndicator {
            caretMonitor.start()
            if AXIsProcessTrusted() { caretHelper.start() } else { caretHelper.stop() }
        } else {
            caretHelper.stop()
            caretMonitor.stop()
            overlayCoordinator.updateCaret(nil)
        }

        if settings.global.placementMode == .fixed, shouldDisplay,
           settings.global.showsDockIndicator, !settings.global.alwaysShowsDockIndicator,
           settings.global.dockIndicatorIdleSeconds > 0 {
            userActivityMonitor.start()
        } else {
            userActivityMonitor.stop()
        }
    }

    private func handleUserActivity() {
        let global = settingsStore.settings.global

        guard global.placementMode == .fixed, global.showsDockIndicator,
              global.masterEnabled else {
            dockIndicatorIdleTimer?.invalidate()
            dockIndicatorIdleTimer = nil
            refreshDockIndicatorVisibility(forceVisible: false)
            return
        }

        refreshDockIndicatorVisibility(forceVisible: true)

        let idleDelay = global.dockIndicatorIdleSeconds
        guard !global.alwaysShowsDockIndicator, idleDelay > 0 else {
            dockIndicatorIdleTimer?.invalidate()
            dockIndicatorIdleTimer = nil
            return
        }

        if let timer = dockIndicatorIdleTimer {
            timer.fireDate = Date(timeIntervalSinceNow: idleDelay)
            return
        }
        let timer = Timer(timeInterval: idleDelay, repeats: false) { [weak self] _ in
            self?.dockIndicatorIdleTimer = nil
            self?.refreshDockIndicatorVisibility(forceVisible: false)
        }
        dockIndicatorIdleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshDockIndicatorVisibility(forceVisible: Bool? = nil) {
        guard !statusOnlyMode else { return }

        let global = settingsStore.settings.global
        let shouldShow = global.alwaysShowsDockIndicator
            || (forceVisible ?? global.showsDockIndicator)
        overlayCoordinator.setDockIndicatorVisible(shouldShow)
    }

    private func configureAlwaysShowHotKey(_ global: GlobalIndicatorSettings) {
        guard global.placementMode == .fixed else {
            alwaysShowHotKeyMonitor.stop()
            return
        }
        guard alwaysShowHotKeyMonitor.lastRequested != global.alwaysShowToggleShortcut else { return }
        let available = alwaysShowHotKeyMonitor.start(shortcut: global.alwaysShowToggleShortcut)
        controlPanelController?.updateShortcutAvailability(available)
    }

    private func toggleAlwaysShowIndicator() {
        guard !statusOnlyMode, settingsStore.settings.global.placementMode == .fixed else { return }
        settingsStore.updateGlobal { global in
            global.alwaysShowsDockIndicator.toggle()
            if global.alwaysShowsDockIndicator {
                global.showsDockIndicator = true
            }
        }
    }
}

final class GlobalHotKeyMonitor {
    var onHotKey: (() -> Void)?

    private let signature = OSType(0x49415348) // IASH
    private var hotKeyID: UInt32 = 0
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private(set) var registeredShortcut: KeyboardShortcut?
    private(set) var lastRequested: KeyboardShortcut?
    var isAvailable: Bool { lastRequested == registeredShortcut }

    @discardableResult
    func start(shortcut: KeyboardShortcut) -> Bool {
        guard shortcut.isValid else { return false }
        let candidate = shortcut.normalized()
        if registeredShortcut == nil { lastRequested = candidate }
        if registeredShortcut == candidate { return true }
        installHandlerIfNeeded()
        guard eventHandler != nil else { return false }

        // Keep the working binding until Carbon has accepted the replacement.
        let newID = hotKeyID &+ 1
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(
            candidate.keyCode, candidate.modifiers,
            EventHotKeyID(signature: signature, id: newID),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &replacement
        )
        guard status == noErr, let replacement else { return false }
        if let hotKeyRef, UnregisterEventHotKey(hotKeyRef) != noErr {
            UnregisterEventHotKey(replacement)
            return false
        }
        hotKeyRef = replacement
        hotKeyID = newID
        registeredShortcut = candidate
        lastRequested = candidate
        return true
    }

    func stop() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registeredShortcut = nil
        lastRequested = nil

        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return noErr }

                let monitor = Unmanaged<GlobalHotKeyMonitor>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                return monitor.handleHotKeyEvent(event)
            },
            1,
            &eventSpec,
            selfPointer,
            &eventHandler
        )
    }

    private func handleHotKeyEvent(_ event: EventRef) -> OSStatus {
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard
            status == noErr,
            hotKeyID.signature == signature,
            hotKeyID.id == self.hotKeyID
        else {
            return OSStatus(eventNotHandledErr)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.hotKeyRef != nil, self.hotKeyID == hotKeyID.id else { return }
            self.onHotKey?()
        }
        return noErr
    }
}
