import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let showControlPanelOnLaunch = ProcessInfo.processInfo.environment["INPUT_AWARENESS_SHOW_CONTROL_PANEL"] == "1"
    private let statusOnlyMode = ProcessInfo.processInfo.environment["INPUT_AWARENESS_STATUS_ONLY"] == "1"
    private let inputSourceMonitor = InputSourceMonitor()
    private lazy var pointerActivityMonitor = PointerActivityMonitor()
    private lazy var overlayCoordinator = OverlayCoordinator()
    private let statusItemController = StatusItemController()
    private var controlPanelController: ControlPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItemController.install(statusOnly: statusOnlyMode)
        if showControlPanelOnLaunch {
            makeControlPanelController().showIfNeeded()
        }

        statusItemController.onQuit = {
            NSApp.terminate(nil)
        }

        inputSourceMonitor.onSnapshotChange = { [weak self] snapshot in
            if self?.statusOnlyMode == false {
                self?.overlayCoordinator.updateInputSource(snapshot)
            }
            self?.statusItemController.update(snapshot: snapshot)
            self?.controlPanelController?.update(snapshot: snapshot)
        }

        pointerActivityMonitor.onPointerUpdate = { [weak self] point in
            guard self?.statusOnlyMode == false else { return }
            self?.overlayCoordinator.updatePointerLocation(point)
        }

        statusItemController.update(snapshot: inputSourceMonitor.currentSnapshot)

        // Let the status item attach before spinning up the rest of the app.
        DispatchQueue.main.async { [weak self] in
            self?.startRuntime()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !statusOnlyMode {
            pointerActivityMonitor.stop()
        }
        inputSourceMonitor.stop()
        if !statusOnlyMode {
            overlayCoordinator.stop()
        }
    }

    private func startRuntime() {
        if !statusOnlyMode {
            overlayCoordinator.start()
            pointerActivityMonitor.start()
        }

        inputSourceMonitor.start()

        let initialSnapshot = inputSourceMonitor.currentSnapshot
        if !statusOnlyMode {
            overlayCoordinator.updateInputSource(initialSnapshot)
            overlayCoordinator.updatePointerLocation(pointerActivityMonitor.currentPointerLocation)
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
        controlPanelController = controller
        return controller
    }
}
