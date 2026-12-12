import AppKit

// Bind only the coordinator's external dependencies in the test target. Use
// its real start/stop, notification handlers, screen selection and scan queue.
extension OverlayCoordinator {
    typealias NSScreen = TestDisplay
    typealias NSWorkspace = TestDesktop
    typealias NSApplication = TestDesktop
    typealias OverlayPanel = TestPanel
}

extension FullScreenMonitor {
    typealias FullScreenSpaceDetector = TestDesktop
}

final class TestDisplay {
    static let primary = TestDisplay(1, CGRect(x: 0, y: 0, width: 1440, height: 900))
    static let left = TestDisplay(2, CGRect(x: -1280, y: -350, width: 1280, height: 720))
    static var screens = [primary]

    let frame: CGRect
    let deviceDescription: [NSDeviceDescriptionKey: Any]

    init(_ id: Int, _ frame: CGRect) {
        self.frame = frame
        deviceDescription = [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: id)]
    }
}

final class TestDesktop {
    static let shared = TestDesktop()
    static let didChangeScreenParametersNotification = Notification.Name("TestScreen")
    static let activeSpaceDidChangeNotification = Notification.Name("TestSpace")
    static let didActivateApplicationNotification = Notification.Name("TestApp")
    let notificationCenter = NotificationCenter()
    private let lock = NSLock()
    private var fullScreen = false
    private var probes = 0
    var calls: Int { lock.withLock { probes } }

    func setFullScreen(_ value: Bool) { lock.withLock { fullScreen = value } }

    static func isFullScreenWindowVisible(screenWidths: [CGFloat], isCancelled: () -> Bool) -> Bool {
        check(!Thread.isMainThread, "probe is off the UI thread")
        return shared.lock.withLock {
            shared.probes += 1
            return shared.fullScreen
        }
    }
}

final class TestPanel {
    static var visible: [ObjectIdentifier: CGPoint] = [:]
    static var placements = 0
    static var shows = 0
    static var live = 0
    init(joinsFullScreenSpaces: Bool = false) { Self.live += 1 }
    deinit { Self.live -= 1 }

    func updateRendering(_ rendering: HaloView.Rendering) {}
    func move(to center: CGPoint?, on screen: TestDisplay) {
        check(Thread.isMainThread, "position panels on main")
        Self.placements += 1
        if Self.visible[ObjectIdentifier(self)] == nil { Self.shows += 1 }
        Self.visible[ObjectIdentifier(self)] = center
    }
    func followCaret(_ caret: CGRect, on screen: TestDisplay) { move(to: caret.origin, on: screen) }
    func hide() { Self.visible.removeValue(forKey: ObjectIdentifier(self)) }
    func close() { hide() }
}

func verifyOverlayLifecycle() {
    let desktop = TestDesktop.shared
    let overlay = OverlayCoordinator()
    var fixed = AppSettings.makeDefaults()
    fixed.global.showsDockIndicator = true
    fixed.global.displayIndicators = DisplayIndicatorPlacement.preset(
        anchors: DisplayIndicatorEdgeAnchor.eightEdges, referenceScreenSize: TestDisplay.primary.frame.size,
        indicatorSize: CGSize(width: 29, height: 29)
    )
    var follow = fixed
    follow.global.placementMode = .followCaret

    overlay.apply(settings: fixed)
    overlay.start()
    overlay.start()
    waitFor("eight fixed panels") { TestPanel.visible.count == 8 }
    let initial = TestPanel.visible
    let placements = TestPanel.placements
    let calls = desktop.calls
    for _ in 0..<500 {
        desktop.notificationCenter.post(name: TestDesktop.didActivateApplicationNotification, object: nil)
    }
    waitFor("activation burst scanned") { desktop.calls > calls }
    check(TestPanel.visible == initial && TestPanel.placements == placements, "no moves for unchanged displays")

    overlay.setDockIndicatorVisible(false)
    check(TestPanel.visible.isEmpty, "idle hide")
    desktop.setFullScreen(true) // no Space or application notification
    let shows = TestPanel.shows
    let before = desktop.calls
    overlay.setDockIndicatorVisible(true)
    waitFor("refresh before reveal") { desktop.calls > before }
    check(TestPanel.shows == shows, "no flash from pre-idle state")

    overlay.setDockIndicatorVisible(false)
    let beforeSpace = desktop.calls
    desktop.notificationCenter.post(name: TestDesktop.activeSpaceDidChangeNotification, object: nil)
    overlay.setDockIndicatorVisible(true)
    waitFor("reveal during Space transition") { desktop.calls > beforeSpace }
    desktop.setFullScreen(false) // AX value settles without a second notification
    waitFor("settled window state beats the early sample") { TestPanel.visible == initial }
    desktop.setFullScreen(true)
    desktop.notificationCenter.post(name: TestDesktop.activeSpaceDidChangeNotification, object: nil)
    waitFor("suppress all eight panels") { TestPanel.visible.isEmpty }

    let caret = CGRect(x: -40, y: 610, width: 0, height: 18)
    TestDisplay.screens.append(.left)
    NotificationCenter.default.post(name: TestDesktop.didChangeScreenParametersNotification, object: nil)
    overlay.apply(settings: follow)
    overlay.updateCaret(caret)
    check(Array(TestPanel.visible.values) == [CGPoint(x: -40, y: 272)], "secondary caret in full screen")
    let beforeReturn = desktop.calls
    overlay.apply(settings: fixed)
    waitFor("check full screen again after mode change") { desktop.calls > beforeReturn }
    check(TestPanel.visible.isEmpty, "no flash when returning to fixed")

    desktop.setFullScreen(false)
    desktop.notificationCenter.post(name: TestDesktop.activeSpaceDidChangeNotification, object: nil)
    waitFor("eight panels on each screen") { TestPanel.visible.count == 16 }
    let centers = Array(TestPanel.visible.values)
    check(centers.filter { $0.x < 0 }.count == 8 && initial.values.allSatisfy(centers.contains),
          "restore original centers and add the left display")
    TestDisplay.screens.removeLast()
    NotificationCenter.default.post(name: TestDesktop.didChangeScreenParametersNotification, object: nil)
    check(TestPanel.live == 8 && TestPanel.visible.count == 8, "remove detached display's panels")

    overlay.apply(settings: follow)
    overlay.stop()
    overlay.updateCaret(CGRect(x: 50, y: 50, width: 0, height: 18))
    overlay.apply(settings: follow)
    check(TestPanel.live == 0, "late caret cannot recreate a stopped panel")
    overlay.start()
    check(TestPanel.visible.isEmpty, "restart waits for a new caret")
    overlay.updateCaret(CGRect(x: 50, y: 50, width: 0, height: 18))
    check(TestPanel.visible.count == 1, "fresh sample shown")
    overlay.stop()
    check(TestPanel.live == 0 && TestPanel.visible.isEmpty, "release all panels")
}
