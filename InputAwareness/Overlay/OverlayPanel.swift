import AppKit

final class OverlayPanel: NSPanel {
    private let rootView = NSView()
    private let haloView = HaloView(frame: .zero)
    private var resolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .screenSaver
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        rootView.frame = CGRect(origin: .zero, size: screen.frame.size)
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = rootView

        haloView.isHidden = true
        rootView.addSubview(haloView)
        orderFrontRegardless()
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func updateFrame(for screen: NSScreen) {
        setFrame(screen.frame, display: true)
        rootView.frame = CGRect(origin: .zero, size: screen.frame.size)
        orderFrontRegardless()
    }

    func updateResolvedSettings(_ settings: ResolvedIndicatorSettings) {
        resolvedSettings = settings
        haloView.apply(settings: settings)

        if !settings.shouldDisplay {
            haloView.isHidden = true
        }
    }

    func moveHalo(to localPoint: CGPoint?) {
        guard resolvedSettings.shouldDisplay, let localPoint else {
            haloView.isHidden = true
            return
        }

        let haloSize = haloView.preferredSize
        let unclampedOrigin = CGPoint(
            x: localPoint.x - (haloSize.width / 2),
            y: localPoint.y - (haloSize.height / 2)
        )

        let maxX = max(0, rootView.bounds.width - haloSize.width)
        let maxY = max(0, rootView.bounds.height - haloSize.height)

        let clampedOrigin = CGPoint(
            x: min(max(unclampedOrigin.x, 0), maxX),
            y: min(max(unclampedOrigin.y, 0), maxY)
        )

        let pixelAlignedOrigin = CGPoint(
            x: round(clampedOrigin.x),
            y: round(clampedOrigin.y)
        )

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        haloView.frame = CGRect(origin: pixelAlignedOrigin, size: haloSize)
        haloView.layoutSubtreeIfNeeded()
        NSAnimationContext.endGrouping()
        haloView.isHidden = false
    }
}
