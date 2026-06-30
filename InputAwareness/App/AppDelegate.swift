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
    private let statusItemController = StatusItemController()
    private let alwaysShowHotKeyMonitor = GlobalHotKeyMonitor()
    private var controlPanelController: ControlPanelController?
    private var displayIndicatorLayoutWindowController: DisplayIndicatorLayoutWindowController?
    private var dockIndicatorIdleTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItemController.install(
            statusOnly: statusOnlyMode,
            isVisible: settingsStore.settings.global.showsMenuBarIcon
        )
        if !statusOnlyMode {
            configureAlwaysShowHotKey(settingsStore.settings.global.alwaysShowToggleShortcut)
        }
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
            self?.statusItemController.setVisible(settings.global.showsMenuBarIcon)
            guard self?.statusOnlyMode == false else { return }
            self?.configureAlwaysShowHotKey(settings.global.alwaysShowToggleShortcut)
            self?.overlayCoordinator.apply(settings: settings)
            if settings.global.alwaysShowsDockIndicator || settings.global.showsDockIndicator {
                self?.handleUserActivity()
            } else {
                self?.refreshDockIndicatorVisibility(forceVisible: false)
            }
            self?.refreshPointerMonitoring()
        }

        inputSourceMonitor.onSnapshotChange = { [weak self] snapshot in
            guard let self else { return }
            if !self.statusOnlyMode {
                self.overlayCoordinator.updateInputSource(snapshot)
                self.handleUserActivity()
                self.refreshPointerMonitoring()
            }
            self.statusItemController.update(snapshot: snapshot)
            self.controlPanelController?.update(snapshot: snapshot)
        }

        userActivityMonitor.onActivity = { [weak self] in
            guard let self, !self.statusOnlyMode else { return }
            self.handleUserActivity()
        }
        userActivityMonitor.onKeyboardMonitoringAvailabilityChanged = { _ in
            // No UI sync needed yet; this keeps the hook available when authorization changes.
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
        userActivityMonitor.refreshKeyboardMonitoring(promptIfNeeded: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !statusOnlyMode {
            userActivityMonitor.stop()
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

        inputSourceMonitor.start()

        let initialSnapshot = inputSourceMonitor.currentSnapshot
        if !statusOnlyMode {
            overlayCoordinator.updateInputSource(initialSnapshot)
            handleUserActivity()
            refreshPointerMonitoring()
        }
        statusItemController.update(snapshot: initialSnapshot)
        controlPanelController?.update(snapshot: initialSnapshot)
    }

    private func makeControlPanelController() -> ControlPanelController {
        if let controlPanelController {
            return controlPanelController
        }

        let controller = ControlPanelController()
        controller.onQuit = {
            NSApp.terminate(nil)
        }
        controller.onOpenDisplayIndicatorLayout = { [weak self] in
            self?.openDisplayIndicatorLayoutWindow()
        }
        controller.onRequestKeyboardAccess = { [weak self] in
            self?.userActivityMonitor.requestKeyboardMonitoringAccess()
        }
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

    private func refreshPointerMonitoring() {
        guard !statusOnlyMode else { return }

        let settings = settingsStore.settings
        let shouldDisplay = settings
            .resolvedIndicatorSettings(for: inputSourceMonitor.currentSnapshot.state)
            .shouldDisplay
        let shouldMonitorActivity = shouldDisplay
            && settings.global.showsDockIndicator
            && !settings.global.alwaysShowsDockIndicator

        if shouldMonitorActivity {
            if !userActivityMonitor.isRunning {
                userActivityMonitor.start(monitorsKeyboardActivity: true)
            } else {
                userActivityMonitor.update(monitorsKeyboardActivity: true, promptIfNeeded: false)
            }
        } else if userActivityMonitor.isRunning {
            userActivityMonitor.stop()
        }
    }

    private func handleUserActivity() {
        let global = settingsStore.settings.global

        guard global.showsDockIndicator || global.alwaysShowsDockIndicator else {
            dockIndicatorIdleTimer?.invalidate()
            dockIndicatorIdleTimer = nil
            return
        }

        refreshDockIndicatorVisibility(forceVisible: true)

        dockIndicatorIdleTimer?.invalidate()
        guard !global.alwaysShowsDockIndicator else {
            dockIndicatorIdleTimer = nil
            return
        }

        let idleDelay = global.dockIndicatorIdleSeconds
        guard idleDelay > 0 else {
            dockIndicatorIdleTimer = nil
            return
        }

        dockIndicatorIdleTimer = Timer.scheduledTimer(withTimeInterval: idleDelay, repeats: false) { [weak self] _ in
            self?.refreshDockIndicatorVisibility(forceVisible: false)
        }
    }

    private func refreshDockIndicatorVisibility(forceVisible: Bool? = nil) {
        guard !statusOnlyMode else { return }

        let global = settingsStore.settings.global
        let shouldShow = global.alwaysShowsDockIndicator
            || (forceVisible ?? global.showsDockIndicator)
        overlayCoordinator.setDockIndicatorVisible(shouldShow)
    }

    private func configureAlwaysShowHotKey(_ shortcut: KeyboardShortcut) {
        alwaysShowHotKeyMonitor.onHotKey = { [weak self] in
            self?.toggleAlwaysShowIndicator()
        }
        alwaysShowHotKeyMonitor.start(shortcut: shortcut)
    }

    private func toggleAlwaysShowIndicator() {
        guard !statusOnlyMode else { return }
        settingsStore.updateGlobal { global in
            global.alwaysShowsDockIndicator.toggle()
            if global.alwaysShowsDockIndicator {
                global.showsDockIndicator = true
            }
        }
    }
}

private final class GlobalHotKeyMonitor {
    var onHotKey: (() -> Void)?

    private let signature = OSType(0x49415348) // IASH
    private let hotKeyID = UInt32(1)
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var registeredShortcut: KeyboardShortcut?

    func start(shortcut: KeyboardShortcut) {
        installHandlerIfNeeded()
        register(shortcut: shortcut)
    }

    func stop() {
        unregister()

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

    private func register(shortcut: KeyboardShortcut) {
        guard shortcut.isValid else { return }
        guard registeredShortcut != shortcut else { return }

        unregister()

        let hotKeyID = EventHotKeyID(signature: signature, id: self.hotKeyID)
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if status == noErr {
            registeredShortcut = shortcut
        }
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        registeredShortcut = nil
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
            return noErr
        }

        DispatchQueue.main.async { [weak self] in
            self?.onHotKey?()
        }
        return noErr
    }
}
