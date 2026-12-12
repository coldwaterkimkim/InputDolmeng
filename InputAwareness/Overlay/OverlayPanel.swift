import AppKit

// Placement is edited in the separate layout window. No part of an overlay
// should handle a click, including the transparent margin around the halo.
final class OverlayRootView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class OverlayPanel: NSPanel {
    private struct PanelLayout {
        let frame: CGRect
        let haloFrame: CGRect
    }

    private let rootView = OverlayRootView()
    private let haloView = HaloView(frame: .zero)
    private var resolvedSettings = AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown)
    private var lastCompatibilityMode: OverlayCompatibilityMode?
    private var lastFrameOrigin = CGPoint(x: -.greatestFiniteMagnitude, y: -.greatestFiniteMagnitude)
    private var lastFrameSize = CGSize.zero
    private var lastHaloFrame = CGRect.null
    private var currentCenterPoint: CGPoint?
    private var currentScreen: NSScreen?

    init(joinsFullScreenSpaces: Bool = false) {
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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if joinsFullScreenSpaces {
            collectionBehavior.insert(.fullScreenAuxiliary)
        }

        rootView.frame = CGRect(origin: .zero, size: initialSize)
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = rootView

        haloView.frame = rootView.bounds
        haloView.autoresizingMask = []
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
        updateRendering(HaloView.Rendering(settings))
        if previousSize != haloView.preferredSize, let currentCenterPoint, let currentScreen {
            move(to: currentCenterPoint, on: currentScreen)
        }
    }

    // The coordinator supplies the new center immediately after applying these
    // settings. Don't move the resized window to its old center in between.
    func updateRendering(_ rendering: HaloView.Rendering) {
        let settings = rendering.settings
        resolvedSettings = settings

        if lastCompatibilityMode != settings.compatibilityMode {
            applyCompatibilityMode(settings.compatibilityMode)
            lastCompatibilityMode = settings.compatibilityMode
        }

        haloView.apply(rendering)
        if !settings.shouldDisplay { hide() }
    }

    func move(to centerPoint: CGPoint?, on screen: NSScreen) {
        currentCenterPoint = centerPoint
        currentScreen = screen

        guard resolvedSettings.shouldDisplay, let centerPoint else {
            hide()
            return
        }

        let layout = layoutFor(centerPoint: centerPoint, on: screen)
        if lastFrameOrigin == layout.frame.origin,
           lastFrameSize == layout.frame.size,
           lastHaloFrame == layout.haloFrame,
           isVisible {
            return
        }

        apply(layout: layout)
        if !isVisible {
            orderFrontRegardless()
        }

        lastFrameOrigin = layout.frame.origin
        lastFrameSize = layout.frame.size
        lastHaloFrame = layout.haloFrame
    }

    func followCaret(_ caret: CGRect, on screen: NSScreen) {
        let center = Self.caretCenter(caret, badgeHeight: haloView.visualSize.height, screenFrame: screen.frame)
        move(to: center, on: screen)
    }

    static func caretCenter(_ caret: CGRect, badgeHeight height: CGFloat, screenFrame: CGRect) -> CGPoint {
        let gap: CGFloat = 3
        let below = caret.minY - gap
        // Only flip above when the full badge cannot fit below this line.
        let centerY = below - height >= screenFrame.minY
            ? below - height / 2
            : caret.maxY + gap + height / 2
        return CGPoint(x: caret.midX, y: centerY)
    }

    func hide() {
        currentCenterPoint = nil
        if isVisible {
            orderOut(nil)
        }
    }

    private func layoutFor(centerPoint: CGPoint, on screen: NSScreen) -> PanelLayout {
        let panelSize = haloView.preferredSize
        let visualSize = haloView.visualSize
        let padding = haloView.renderingPadding
        let desiredVisualOrigin = CGPoint(
            x: centerPoint.x - (visualSize.width / 2),
            y: centerPoint.y - (visualSize.height / 2)
        )

        let visualOrigin = CGPoint(
            x: clamped(desiredVisualOrigin.x, min: screen.frame.minX, max: screen.frame.maxX - visualSize.width),
            y: clamped(desiredVisualOrigin.y, min: screen.frame.minY, max: screen.frame.maxY - visualSize.height)
        )
        let preferredPanelOrigin = CGPoint(
            x: visualOrigin.x - padding,
            y: visualOrigin.y - padding
        )
        let panelOrigin = CGPoint(
            x: clamped(preferredPanelOrigin.x, min: screen.frame.minX, max: screen.frame.maxX - panelSize.width),
            y: clamped(preferredPanelOrigin.y, min: screen.frame.minY, max: screen.frame.maxY - panelSize.height)
        )
        let roundedPanelOrigin = CGPoint(
            x: round(panelOrigin.x),
            y: round(panelOrigin.y)
        )
        let haloOrigin = CGPoint(
            x: round(visualOrigin.x - roundedPanelOrigin.x - padding),
            y: round(visualOrigin.y - roundedPanelOrigin.y - padding)
        )

        return PanelLayout(
            frame: CGRect(origin: roundedPanelOrigin, size: panelSize),
            haloFrame: CGRect(origin: haloOrigin, size: panelSize)
        )
    }

    private func clamped(_ value: CGFloat, min lowerBound: CGFloat, max upperBound: CGFloat) -> CGFloat {
        guard lowerBound <= upperBound else { return lowerBound }
        return Swift.min(Swift.max(value, lowerBound), upperBound)
    }

    private func apply(layout: PanelLayout) {
        if lastFrameSize != layout.frame.size {
            setFrame(layout.frame, display: false)
        } else if lastFrameOrigin != layout.frame.origin {
            setFrameOrigin(layout.frame.origin)
        }
        if lastHaloFrame != layout.haloFrame {
            haloView.frame = layout.haloFrame
        }
    }

    private func applyCompatibilityMode(_ mode: OverlayCompatibilityMode) {
        level = mode.windowLevel
        if isVisible {
            orderFrontRegardless()
        }
    }
}
