import AppKit

final class PointerActivityMonitor {
    var onPointerUpdate: ((CGPoint) -> Void)?

    var currentPointerLocation: CGPoint {
        NSEvent.mouseLocation
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var resyncTimer: Timer?
    private var lastActivityAt = CACurrentMediaTime()
    private var lastDeliveredLocation = CGPoint(x: -.greatestFiniteMagnitude, y: -.greatestFiniteMagnitude)

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.handlePointerActivity()
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handlePointerActivity()
            return event
        }

        addObserver(center: NotificationCenter.default, name: NSApplication.didChangeScreenParametersNotification)
        addObserver(center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.activeSpaceDidChangeNotification)

        emitPointerUpdate(force: true)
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

        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()

        resyncTimer?.invalidate()
        resyncTimer = nil
    }

    private func addObserver(center: NotificationCenter, name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.emitPointerUpdate(force: true)
        }
        observers.append((center, observer))
    }

    private func handlePointerActivity() {
        lastActivityAt = CACurrentMediaTime()
        emitPointerUpdate(force: true)
        ensureResyncTimer()
    }

    private func ensureResyncTimer() {
        guard resyncTimer == nil else { return }

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            let now = CACurrentMediaTime()
            if now - self.lastActivityAt > 0.10 {
                timer.invalidate()
                self.resyncTimer = nil
                return
            }

            self.emitPointerUpdate(force: false)
        }

        resyncTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func emitPointerUpdate(force: Bool) {
        let location = NSEvent.mouseLocation

        if !force {
            let distance = hypot(location.x - lastDeliveredLocation.x, location.y - lastDeliveredLocation.y)
            if distance < 0.25 {
                return
            }
        }

        lastDeliveredLocation = location

        let deliver = { [weak self] in
            self?.onPointerUpdate?(location)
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
