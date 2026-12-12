import AppKit
import ApplicationServices

// Activity wakes the fixed-position indicators until their idle deadline.
final class UserActivityMonitor {
    var onActivity: (() -> Void)?

    private var globalPointerMonitor: Any?
    private var localMonitor: Any?
    private var globalKeyboardMonitor: Any?
    private var hasOfferedAccessibilityAccess = false

    deinit { stop() }

    func start() {
        guard localMonitor == nil else { return }
        let pointerEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerEvents) { [weak self] _ in
            self?.onActivity?()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerEvents.union([.keyDown, .flagsChanged])) { [weak self] event in
            self?.onActivity?()
            return event
        }
        refreshKeyboardMonitoring()
    }

    func stop() {
        for monitor in [globalPointerMonitor, localMonitor, globalKeyboardMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        globalPointerMonitor = nil
        localMonitor = nil
        globalKeyboardMonitor = nil
    }

    func refreshKeyboardMonitoring() {
        guard localMonitor != nil else { return }
        if AXIsProcessTrusted() {
            guard globalKeyboardMonitor == nil else { return }
            globalKeyboardMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] _ in
                self?.onActivity?()
            }
        } else if let globalKeyboardMonitor {
            NSEvent.removeMonitor(globalKeyboardMonitor)
            self.globalKeyboardMonitor = nil
        }
    }

    func offerAccessibilityAccessOnce() {
        guard !hasOfferedAccessibilityAccess else { return }
        hasOfferedAccessibilityAccess = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func requestAccessibilityAccess() {
        guard !AXIsProcessTrusted() else {
            refreshKeyboardMonitoring()
            return
        }
        offerAccessibilityAccessOnce()
        if let paneURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(paneURL)
        }
    }
}
