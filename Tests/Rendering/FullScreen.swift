import AppKit

func verifyFullScreenPolicy() {
    func item(_ pid: pid_t, _ layer: Int, _ frame: CGRect, alpha: Double) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowLayer as String: NSNumber(value: layer),
            kCGWindowAlpha as String: NSNumber(value: alpha),
            kCGWindowBounds as String: frame.dictionaryRepresentation
        ]
    }
    let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let layer = Int(CGWindowLevelForKey(.statusWindow)) + 1
    let strip = CGRect(x: -1440, y: 0, width: 1440, height: 24)
    let pid: pid_t = 2100000000
    let window = item(pid, 0, screen, alpha: 1)
    let marker = item(pid, layer, strip, alpha: 0)
    var probes = 0
    func detected(_ items: [[String: Any]], ax: Bool = false) -> Bool {
        FullScreenSpaceDetector.hasFullScreenWindow(in: items, screenWidths: [1280, 1440]) { owner, frames, _ in
            probes += 1
            return ax && owner == pid && frames == [screen]
        }
    }
    check(detected([window, marker]) && probes == 0, "native marker skips AX")
    check(!detected([marker]), "a marker without a visible client is insufficient")
    check(!detected([window, item(pid + 1, layer, strip, alpha: 0)]), "marker must belong to visible client")
    check(!detected([window, item(pid, layer, strip, alpha: 1)]), "ordinary status window")
    check(!detected([window]), "a maximized window alone is not full screen")
    check(detected([window], ax: true), "AX fallback receives the correct owner and visible frame")
    let own = ProcessInfo.processInfo.processIdentifier
    check(!detected([item(own, 0, screen, alpha: 1), item(own, layer, strip, alpha: 0)]), "ignore own windows")

    let windows = (1...8).map { item(pid + pid_t($0), 0, screen, alpha: 1) }
    let lock = NSLock()
    var visited = Set<pid_t>()
    var live = 0
    let normal = FullScreenSpaceDetector.hasFullScreenWindow(in: windows + windows, screenWidths: [1440]) {
        owner, frames, cancelled in
        lock.withLock {
            check(visited.insert(owner).inserted && frames.count == 2, "one AX client per process")
            live += 1
            check(live <= 3, "bound the number of simultaneous AX clients")
        }
        Thread.sleep(forTimeInterval: 0.003)
        check(!cancelled(), "ordinary scan is not interrupted")
        lock.withLock { live -= 1 }
        return false
    }
    check(!normal && visited.count == windows.count && live == 0, "all clients checked before showing")
    let cancelled = FullScreenSpaceDetector.hasFullScreenWindow(in: windows, screenWidths: [1440],
                                                                isCancelled: { true }) { _, _, _ in
        fatalError("no new AX work for a cancelled scan")
    }
    check(!cancelled, "cancelled scan")
}

private final class SlowProbe {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var history: [CGFloat] = []
    private var active = 0
    private var peak = 0
    private var observedCancellation = false
    var calls: [CGFloat] { lock.withLock { history } }
    var serialized: Bool { lock.withLock { peak == 1 } }
    var cancelled: Bool { lock.withLock { observedCancellation } }

    func run(_ widths: [CGFloat], cancelled: () -> Bool) -> Bool {
        check(!Thread.isMainThread, "AX probe must not block the main thread")
        let width = widths[0]
        lock.withLock {
            history.append(width)
            active += 1
            peak = max(peak, active)
        }
        defer { lock.withLock { active -= 1 } }
        if width == 100 {
            // Simulate an in-flight IPC call returning a stale positive result.
            check(release.wait(timeout: .now() + 3) == .success, "blocked probe timed out")
            lock.withLock { observedCancellation = cancelled() }
            return true
        }
        return width == 400
    }
}

func verifyFullScreenLifecycle() {
    let slow = SlowProbe()
    let monitor = FullScreenMonitor(probe: slow.run)
    var states: [Bool] = []
    monitor.onChange = { [weak monitor] in
        check(Thread.isMainThread, "UI changes on main thread")
        if let state = monitor?.isFullScreen { states.append(state) }
    }
    monitor.update(screenWidths: [100], afterTransition: false)
    waitFor("slow scan started") { slow.calls == [100] }
    for _ in 0..<500 { monitor.update(screenWidths: [200], afterTransition: true) }
    monitor.update(screenWidths: [300], afterTransition: true)
    check(monitor.isFullScreen == nil && states.isEmpty, "initial state is unknown while waiting")
    slow.release.signal()
    waitFor("latest result published") { states == [false] }
    waitFor("one settled transition check") { slow.calls.count >= 3 }
    check(slow.cancelled && slow.serialized, "superseded probe cancelled without parallel requests")
    check(slow.calls == [100, 300, 300] && states == [false], "burst reduced to latest, no stale flash")

    monitor.update(screenWidths: [100], afterTransition: true)
    waitFor("second slow scan started") { slow.calls.count == 4 }
    check(monitor.isFullScreen == false, "switching between apps preserves the last known state")
    monitor.stop()
    check(!monitor.isActive && monitor.isFullScreen == nil, "mode change resets the decision")
    monitor.update(screenWidths: [300], afterTransition: false)
    slow.release.signal()
    waitFor("restart resolves its own snapshot") { states == [false, false] }
    monitor.update(screenWidths: [400], afterTransition: true)
    waitFor("enter full screen") { monitor.isFullScreen == true }
    monitor.update(screenWidths: [300], afterTransition: true)
    waitFor("exit full screen") { monitor.isFullScreen == false }
    monitor.stop()
    let count = slow.calls.count
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.45))
    check(slow.calls.count == count && states == [false, false, true, false], "stop cancels all delayed scans")
}

func verifyCaretBoundaries() {
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let secondary = CGRect(x: 1440, y: -180, width: 1600, height: 900)
    func screen(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
        OverlayCoordinator.caretScreen(at: CGPoint(x: x, y: y), in: [primary, secondary], frame: { $0 })
    }
    check(screen(1440, 100) == secondary, "normal shared-edge ownership")
    check(screen(1440, 800) == primary && screen(3040, -180) == secondary, "outer right edge and corner")
    check(screen(20, 0) == primary && screen(20, -0.01) == nil, "exact bottom, no offscreen tolerance")
    check(screen(3040.1, -100) == nil && screen(1600, 800) == nil, "outside displays and in gaps")
    let fits = CGRect(x: 1500, y: -148, width: 0, height: 18)
    let below = OverlayPanel.caretCenter(fits, badgeHeight: 29, screenFrame: secondary)
    check(below == CGPoint(x: 1500, y: -165.5), "exact fit below caret")
    let above = OverlayPanel.caretCenter(fits.offsetBy(dx: 0, dy: -1), badgeHeight: 29, screenFrame: secondary)
    check(above == CGPoint(x: 1500, y: -113.5), "flip only when below no longer fits")
    let root = OverlayRootView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    let view = HaloView(frame: .zero)
    root.addSubview(view)
    for style in [IndicatorStyle.ring, .dot, .halo, .customImage] {
        var settings = AppSettings.makeDefaults()
        settings.perSource[.english].style = style
        view.apply(settings: settings.resolvedIndicatorSettings(for: .english))
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        for point in [CGPoint.zero, center, CGPoint(x: view.bounds.maxX, y: view.bounds.maxY)] {
            check(view.hitTest(point) == nil && root.hitTest(point) == nil, "halo and margin pass clicks through")
        }
    }
    root.addSubview(NSView(frame: root.bounds))
    check(root.hitTest(CGPoint(x: 10, y: 10)) == nil, "the root never routes clicks to a subview")
}
