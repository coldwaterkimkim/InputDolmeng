import AppKit

private final class OverlayRootView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        for subview in subviews.reversed() {
            let localPoint = convert(point, to: subview)
            if let hitView = subview.hitTest(localPoint) {
                return hitView
            }
        }

        return nil
    }
}

final class OverlayPanel: NSPanel {
    private let rootView = OverlayRootView()
    private let haloView = HaloView(frame: .zero)
    private var resolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)
    private var lastCompatibilityMode: OverlayCompatibilityMode?
    private var lastFrameOrigin = CGPoint(x: -.greatestFiniteMagnitude, y: -.greatestFiniteMagnitude)
    private var lastFrameSize = CGSize.zero
    private var currentCenterPoint: CGPoint?
    private var currentScreen: NSScreen?

    var onHaloDragged: ((CGPoint) -> Void)?
    var onHaloDragEnded: ((CGPoint) -> Void)?

    init() {
        let initialSize = HaloView.preferredSize(for: AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown))
        super.init(
            contentRect: CGRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        rootView.frame = CGRect(origin: .zero, size: initialSize)
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = rootView

        haloView.frame = rootView.bounds
        haloView.autoresizingMask = [.width, .height]
        haloView.onDragChanged = { [weak self] localCenterPoint in
            self?.forwardDrag(localCenterPoint, ended: false)
        }
        haloView.onDragEnded = { [weak self] localCenterPoint in
            self?.forwardDrag(localCenterPoint, ended: true)
        }
        rootView.addSubview(haloView)

        updateResolvedSettings(AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown))
        orderOut(nil)
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func updateResolvedSettings(_ settings: ResolvedIndicatorSettings) {
        let previousSize = haloView.preferredSize
        resolvedSettings = settings

        if lastCompatibilityMode != settings.compatibilityMode {
            applyCompatibilityMode(settings.compatibilityMode)
            lastCompatibilityMode = settings.compatibilityMode
        }

        haloView.apply(settings: settings)

        if !settings.shouldDisplay {
            hide()
            return
        }

        if previousSize != haloView.preferredSize {
            relayoutCurrentPosition(force: true)
        }
    }

    func move(to centerPoint: CGPoint?, on screen: NSScreen) {
        currentCenterPoint = centerPoint
        currentScreen = screen

        guard resolvedSettings.shouldDisplay, let centerPoint else {
            hide()
            return
        }

        let targetFrame = frameFor(centerPoint: centerPoint, on: screen)
        if lastFrameOrigin == targetFrame.origin, lastFrameSize == targetFrame.size, isVisible {
            return
        }

        setFrame(targetFrame, display: false)
        if !isVisible {
            orderFrontRegardless()
        }

        lastFrameOrigin = targetFrame.origin
        lastFrameSize = targetFrame.size
    }

    func hide() {
        currentCenterPoint = nil
        if isVisible {
            orderOut(nil)
        }
        lastFrameOrigin = CGPoint(x: -.greatestFiniteMagnitude, y: -.greatestFiniteMagnitude)
        lastFrameSize = .zero
    }

    func setInteractive(_ isEnabled: Bool) {
        haloView.isInteractive = isEnabled
        ignoresMouseEvents = !isEnabled

        if isEnabled, isVisible {
            orderFrontRegardless()
        }
    }

    private func relayoutCurrentPosition(force: Bool) {
        guard let currentCenterPoint, let currentScreen else { return }

        let targetFrame = frameFor(centerPoint: currentCenterPoint, on: currentScreen)
        if !force, lastFrameOrigin == targetFrame.origin, lastFrameSize == targetFrame.size, isVisible {
            return
        }

        setFrame(targetFrame, display: false)
        if isVisible {
            orderFrontRegardless()
        }

        lastFrameOrigin = targetFrame.origin
        lastFrameSize = targetFrame.size
    }

    private func frameFor(centerPoint: CGPoint, on screen: NSScreen) -> CGRect {
        let size = haloView.preferredSize
        let padding = HaloView.renderingPadding(for: resolvedSettings)
        let unclampedOrigin = CGPoint(
            x: centerPoint.x - (size.width / 2),
            y: centerPoint.y - (size.height / 2)
        )

        let minX = screen.frame.minX - padding
        let minY = screen.frame.minY - padding
        let maxX = screen.frame.maxX - size.width + padding
        let maxY = screen.frame.maxY - size.height + padding
        let clampedOrigin = CGPoint(
            x: clamped(unclampedOrigin.x, min: minX, max: maxX),
            y: clamped(unclampedOrigin.y, min: minY, max: maxY)
        )

        return CGRect(
            origin: CGPoint(x: round(clampedOrigin.x), y: round(clampedOrigin.y)),
            size: size
        )
    }

    private func clamped(_ value: CGFloat, min lowerBound: CGFloat, max upperBound: CGFloat) -> CGFloat {
        guard lowerBound <= upperBound else { return value }
        return Swift.min(Swift.max(value, lowerBound), upperBound)
    }

    private func forwardDrag(_ localCenterPoint: CGPoint, ended: Bool) {
        let screenCenterPoint = CGPoint(
            x: frame.minX + localCenterPoint.x,
            y: frame.minY + localCenterPoint.y
        )

        if ended {
            onHaloDragEnded?(screenCenterPoint)
        } else {
            onHaloDragged?(screenCenterPoint)
        }
    }

    private func applyCompatibilityMode(_ mode: OverlayCompatibilityMode) {
        level = mode.windowLevel
        if isVisible {
            orderFrontRegardless()
        }
    }
}
