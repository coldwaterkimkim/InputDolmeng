import AppKit
import ApplicationServices

final class UserActivityMonitor {
    var onActivity: (() -> Void)?
    var onKeyboardMonitoringAvailabilityChanged: ((Bool) -> Void)?

    var isRunning: Bool {
        globalMonitor != nil || localMonitor != nil || globalKeyboardMonitor != nil || localKeyboardMonitor != nil
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var globalKeyboardMonitor: Any?
    private var localKeyboardMonitor: Any?
    private var hasPromptedForKeyboardAccess = false
    private var canMonitorKeyboardGlobally = false
    private var monitorsKeyboardActivity = false

    func start(monitorsKeyboardActivity: Bool) {
        if isRunning {
            update(monitorsKeyboardActivity: monitorsKeyboardActivity, promptIfNeeded: true)
            return
        }

        self.monitorsKeyboardActivity = monitorsKeyboardActivity

        let pointerMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerMask) { [weak self] _ in
            self?.handleActivity()
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerMask) { [weak self] event in
            self?.handleActivity()
            return event
        }

        installKeyboardMonitors(promptIfNeeded: true)
    }

    func update(monitorsKeyboardActivity: Bool, promptIfNeeded: Bool) {
        self.monitorsKeyboardActivity = monitorsKeyboardActivity

        if !isRunning {
            start(monitorsKeyboardActivity: monitorsKeyboardActivity)
            return
        }

        installKeyboardMonitors(promptIfNeeded: promptIfNeeded)
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }

        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }

        removeKeyboardMonitors()
    }

    func refreshKeyboardMonitoring(promptIfNeeded: Bool) {
        guard isRunning else { return }
        installKeyboardMonitors(promptIfNeeded: promptIfNeeded)
    }

    func requestKeyboardMonitoringAccess() {
        _ = keyboardMonitoringAccess(promptIfNeeded: true)
        if isRunning {
            installKeyboardMonitors(promptIfNeeded: false)
        } else {
            updateKeyboardMonitoringAvailability(AXIsProcessTrusted())
        }
    }

    private func handleActivity() {
        notifyActivity()
    }

    private func installKeyboardMonitors(promptIfNeeded: Bool) {
        removeKeyboardMonitors()

        guard monitorsKeyboardActivity else {
            updateKeyboardMonitoringAvailability(false)
            return
        }

        let keyboardMask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        let hasGlobalKeyboardAccess = keyboardMonitoringAccess(promptIfNeeded: promptIfNeeded)
        updateKeyboardMonitoringAvailability(hasGlobalKeyboardAccess)

        if hasGlobalKeyboardAccess {
            globalKeyboardMonitor = NSEvent.addGlobalMonitorForEvents(matching: keyboardMask) { [weak self] _ in
                self?.handleActivity()
            }
        }

        localKeyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: keyboardMask) { [weak self] event in
            self?.handleActivity()
            return event
        }
    }

    private func removeKeyboardMonitors() {
        if let globalKeyboardMonitor {
            NSEvent.removeMonitor(globalKeyboardMonitor)
            self.globalKeyboardMonitor = nil
        }

        if let localKeyboardMonitor {
            NSEvent.removeMonitor(localKeyboardMonitor)
            self.localKeyboardMonitor = nil
        }
    }

    private func notifyActivity() {
        let deliver = { [weak self] in
            self?.onActivity?()
        }

        if Thread.isMainThread {
            deliver()
        } else {
            DispatchQueue.main.async {
                deliver()
            }
        }
    }

    private func keyboardMonitoringAccess(promptIfNeeded: Bool) -> Bool {
        if promptIfNeeded && !hasPromptedForKeyboardAccess {
            hasPromptedForKeyboardAccess = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }

        return AXIsProcessTrusted()
    }

    private func updateKeyboardMonitoringAvailability(_ isAvailable: Bool) {
        guard canMonitorKeyboardGlobally != isAvailable else { return }
        canMonitorKeyboardGlobally = isAvailable

        let deliver = { [weak self] in
            self?.onKeyboardMonitoringAvailabilityChanged?(isAvailable)
        }

        if Thread.isMainThread {
            deliver()
        } else {
            DispatchQueue.main.async {
                deliver()
            }
        }
    }
}
