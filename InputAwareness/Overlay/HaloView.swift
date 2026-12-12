import AppKit

/// Main-thread cache shared by geometry queries, fixed panels and the caret panel.
/// The tiny recency list has hard limits, including for invalid files.
final class IndicatorImageCache {
    static let shared = IndicatorImageCache()

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: time_t
        let modifiedNanoseconds: Int
        let changedSeconds: time_t
        let changedNanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Entry {
        let path: String
        let stamp: Stamp
        let png: IndicatorPNG?
    }

    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [Entry] = []
    private var bytes = 0

    init(byteLimit: Int = 32 * 1024 * 1024, countLimit: Int = 12) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    func image(at path: String) -> CGImage? {
        let stamp = Stamp(path)
        if let index = entries.lastIndex(where: { $0.path == path }) {
            let old = entries.remove(at: index)
            if old.stamp == stamp {
                entries.append(old)
                return old.png?.image
            }
            bytes -= old.png?.byteCount ?? 0
        }
        guard let stamp, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let png = try? IndicatorPNG(data: data)
        let cost = png?.byteCount ?? 0
        if cost <= byteLimit, countLimit > 0 {
            while entries.count >= countLimit || bytes + cost > byteLimit {
                bytes -= entries.removeFirst().png?.byteCount ?? 0
            }
            entries.append(Entry(path: path, stamp: stamp, png: png))
            bytes += cost
        }
        return png?.image
    }
}

final class HaloView: NSView {
    fileprivate struct SizeMetrics {
        let visualSize: CGSize
        let preferredSize: CGSize
        let padding: CGFloat
    }

    fileprivate enum RenderMode {
        case none
        case shape(IndicatorStyle)
        case image(CGImage)
    }

    private enum Constants {
        static let customImageFallbackStyle: IndicatorStyle = .ring
        static let haloPadding: CGFloat = 8
        static let ringPadding: CGFloat = 4
        static let dotPadding: CGFloat = 4
        static let imagePadding: CGFloat = 1
        static let dragHitInset: CGFloat = -8
    }

    private let outerGlowLayer = CAShapeLayer()
    private let midGlowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private let imageLayer = CALayer()

    private var currentStyle: IndicatorStyle = .ring
    private var currentRenderMode: RenderMode = .shape(.ring)
    private var currentColor = NSColor.systemGray
    private var currentOpacity: CGFloat = 1.0
    private var currentSize: CGFloat = 18
    private var currentMetrics = SizeMetrics(visualSize: .zero, preferredSize: .zero, padding: 0)
    private var lastRendering: Rendering?
    private var dragAnchorOffset = CGPoint.zero

    var isInteractive = false
    var onDragChanged: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?

    var preferredSize: CGSize {
        currentMetrics.preferredSize
    }

    var visualSize: CGSize { currentMetrics.visualSize }
    var renderingPadding: CGFloat { currentMetrics.padding }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        configureLayers()
        apply(settings: AppSettings.makeDefaults().resolvedIndicatorSettings(for: .unknown))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        layoutIndicatorLayers()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive, !isHidden else { return nil }
        let interactiveBounds = bounds.insetBy(dx: Constants.dragHitInset, dy: Constants.dragHitInset)
        return interactiveBounds.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard
            isInteractive,
            let superview
        else {
            return
        }

        let location = superview.convert(event.locationInWindow, from: nil)
        dragAnchorOffset = CGPoint(
            x: location.x - frame.midX,
            y: location.y - frame.midY
        )
        onDragChanged?(centerPoint(from: location))
    }

    override func mouseDragged(with event: NSEvent) {
        guard
            isInteractive,
            let superview
        else {
            return
        }

        let location = superview.convert(event.locationInWindow, from: nil)
        onDragChanged?(centerPoint(from: location))
    }

    override func mouseUp(with event: NSEvent) {
        guard
            isInteractive,
            let superview
        else {
            return
        }

        let location = superview.convert(event.locationInWindow, from: nil)
        onDragEnded?(centerPoint(from: location))
    }

    func apply(settings: ResolvedIndicatorSettings) {
        apply(Rendering(settings))
    }

    func apply(_ rendering: Rendering) {
        guard lastRendering != rendering else { return }
        let settings = rendering.settings

        let previousStyle = currentStyle
        let previousSize = preferredSize

        currentColor = settings.color.nsColor
        currentOpacity = max(0, min(CGFloat(settings.opacity), 1))
        currentRenderMode = rendering.mode
        currentStyle = rendering.style
        currentSize = rendering.baseSize
        currentMetrics = rendering.metrics
        let needsRelayout = previousStyle != currentStyle || previousSize != preferredSize

        if frame.size != preferredSize {
            frame.size = preferredSize
        }

        if needsRelayout {
            layoutIndicatorLayers()
        }
        updateIndicatorAppearance()
        lastRendering = rendering
    }

    private func configureLayers() {
        guard let rootLayer = layer else { return }

        for sublayer in [outerGlowLayer, midGlowLayer, coreLayer, imageLayer] {
            sublayer.masksToBounds = false
            sublayer.actions = [
                "bounds": NSNull(),
                "position": NSNull(),
                "path": NSNull(),
                "opacity": NSNull(),
                "shadowOpacity": NSNull(),
                "shadowRadius": NSNull(),
                "lineWidth": NSNull(),
                "fillColor": NSNull(),
                "strokeColor": NSNull(),
                "contents": NSNull(),
            ]
            rootLayer.addSublayer(sublayer)
        }

        outerGlowLayer.shadowOffset = .zero
        midGlowLayer.shadowOffset = .zero
        coreLayer.shadowOffset = .zero
        imageLayer.contentsGravity = .resizeAspect
    }

    private func layoutIndicatorLayers() {
        let indicatorFrame = Self.indicatorContentFrame(
            for: currentRenderMode,
            baseSize: currentSize,
            in: bounds
        )
        let indicatorBounds = CGRect(origin: .zero, size: indicatorFrame.size)

        outerGlowLayer.frame = indicatorFrame
        midGlowLayer.frame = indicatorFrame
        coreLayer.frame = indicatorFrame
        imageLayer.frame = indicatorFrame

        switch currentRenderMode {
        case .none, .image:
            outerGlowLayer.path = nil
            midGlowLayer.path = nil
            coreLayer.path = nil

        case .shape(.halo):
            outerGlowLayer.path = CGPath(ellipseIn: indicatorBounds, transform: nil)
            midGlowLayer.path = CGPath(
                ellipseIn: indicatorBounds.insetBy(dx: indicatorBounds.width * 0.25, dy: indicatorBounds.height * 0.25),
                transform: nil
            )
            coreLayer.path = CGPath(
                ellipseIn: indicatorBounds.insetBy(dx: indicatorBounds.width * 0.42, dy: indicatorBounds.height * 0.42),
                transform: nil
            )

        case .shape(.ring):
            outerGlowLayer.path = CGPath(ellipseIn: indicatorBounds.insetBy(dx: 1, dy: 1), transform: nil)
            midGlowLayer.path = CGPath(
                ellipseIn: indicatorBounds.insetBy(dx: indicatorBounds.width * 0.20, dy: indicatorBounds.height * 0.20),
                transform: nil
            )
            coreLayer.path = CGPath(
                ellipseIn: indicatorBounds.insetBy(dx: indicatorBounds.width * 0.39, dy: indicatorBounds.height * 0.39),
                transform: nil
            )

        case .shape(.dot):
            outerGlowLayer.path = CGPath(ellipseIn: indicatorBounds.insetBy(dx: 0.5, dy: 0.5), transform: nil)
            midGlowLayer.path = CGPath(
                ellipseIn: indicatorBounds.insetBy(dx: indicatorBounds.width * 0.25, dy: indicatorBounds.height * 0.25),
                transform: nil
            )
            coreLayer.path = nil

        case .shape:
            outerGlowLayer.path = nil
            midGlowLayer.path = nil
            coreLayer.path = nil
        }
    }

    private func updateIndicatorAppearance() {
        imageLayer.isHidden = true
        imageLayer.contents = nil

        switch currentRenderMode {
        case .none:
            clearShapeLayers()

        case .shape(.halo):
            outerGlowLayer.fillColor = currentColor.withAlphaComponent(0.08 * currentOpacity).cgColor
            outerGlowLayer.strokeColor = nil
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = Float(0.16 * currentOpacity)
            outerGlowLayer.shadowRadius = 6

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.12 * currentOpacity).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowColor = currentColor.cgColor
            midGlowLayer.shadowOpacity = Float(0.10 * currentOpacity)
            midGlowLayer.shadowRadius = 3

            coreLayer.fillColor = currentColor.withAlphaComponent(0.30 * currentOpacity).cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0

        case .shape(.ring):
            outerGlowLayer.fillColor = NSColor.clear.cgColor
            outerGlowLayer.strokeColor = currentColor.withAlphaComponent(0.34 * currentOpacity).cgColor
            outerGlowLayer.lineWidth = 1.25
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = Float(0.10 * currentOpacity)
            outerGlowLayer.shadowRadius = 2

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.05 * currentOpacity).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowOpacity = 0
            midGlowLayer.shadowRadius = 0

            coreLayer.fillColor = currentColor.withAlphaComponent(0.30 * currentOpacity).cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0

        case .shape(.dot):
            outerGlowLayer.fillColor = currentColor.withAlphaComponent(0.12 * currentOpacity).cgColor
            outerGlowLayer.strokeColor = nil
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = Float(0.08 * currentOpacity)
            outerGlowLayer.shadowRadius = 2

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.44 * currentOpacity).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowOpacity = 0
            midGlowLayer.shadowRadius = 0

            coreLayer.fillColor = NSColor.clear.cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0

        case .image(let cgImage):
            clearShapeLayers()
            imageLayer.isHidden = false
            imageLayer.opacity = Float(currentOpacity)
            imageLayer.contents = cgImage

        case .shape:
            clearShapeLayers()
        }
    }

    private func clearShapeLayers() {
        for layer in [outerGlowLayer, midGlowLayer, coreLayer] {
            layer.fillColor = NSColor.clear.cgColor
            layer.strokeColor = nil
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.lineWidth = 0
        }
    }

    private func centerPoint(from pointerLocation: CGPoint) -> CGPoint {
        CGPoint(
            x: pointerLocation.x - dragAnchorOffset.x,
            y: pointerLocation.y - dragAnchorOffset.y
        )
    }

    private static func sizeMetrics(for renderMode: RenderMode, baseSize: CGFloat) -> SizeMetrics {
        let visualSize = visualSize(for: renderMode, baseSize: baseSize)
        let padding = renderingPadding(for: renderMode)
        let preferredSize = CGSize(
            width: visualSize.width + (padding * 2),
            height: visualSize.height + (padding * 2)
        )

        return SizeMetrics(visualSize: visualSize, preferredSize: preferredSize, padding: padding)
    }

    private static func visualSize(for renderMode: RenderMode, baseSize: CGFloat) -> CGSize {
        switch renderMode {
        case .image(let image):
            guard image.width > 0, image.height > 0 else {
                return CGSize(width: baseSize, height: baseSize)
            }

            let aspectRatio = CGFloat(image.width) / CGFloat(image.height)
            if aspectRatio >= 1 {
                return CGSize(width: baseSize, height: baseSize / aspectRatio)
            }

            return CGSize(width: baseSize * aspectRatio, height: baseSize)

        case .none, .shape:
            return CGSize(width: baseSize, height: baseSize)
        }
    }

    private static func renderingPadding(for renderMode: RenderMode) -> CGFloat {
        switch renderMode {
        case .shape(.halo):
            return Constants.haloPadding
        case .shape(.ring):
            return Constants.ringPadding
        case .shape(.dot):
            return Constants.dotPadding
        case .image:
            return Constants.imagePadding
        case .none, .shape:
            return 0
        }
    }

    private static func indicatorContentFrame(for renderMode: RenderMode, baseSize: CGFloat, in bounds: CGRect) -> CGRect {
        let metrics = sizeMetrics(for: renderMode, baseSize: baseSize)
        return CGRect(
            x: bounds.midX - (metrics.visualSize.width / 2),
            y: bounds.midY - (metrics.visualSize.height / 2),
            width: metrics.visualSize.width,
            height: metrics.visualSize.height
        )
    }


    /// Resolve the file once per layout pass. A fitted copy only changes geometry.
    struct Rendering: Equatable {
        let settings: ResolvedIndicatorSettings
        fileprivate let mode: RenderMode
        fileprivate let style: IndicatorStyle
        fileprivate let baseSize: CGFloat
        fileprivate let metrics: SizeMetrics

        var visualSize: CGSize { metrics.visualSize }

        init(_ settings: ResolvedIndicatorSettings) {
            let mode: RenderMode
            switch settings.style {
            case .none:
                mode = .none
            case .customImage:
                if let path = settings.customImagePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty, let image = IndicatorImageCache.shared.image(at: path) {
                    mode = .image(image)
                } else {
                    mode = .shape(Constants.customImageFallbackStyle)
                }
            default:
                mode = .shape(settings.style)
            }
            self.init(settings, mode: mode)
        }

        private init(_ settings: ResolvedIndicatorSettings, mode: RenderMode) {
            self.settings = settings
            self.mode = mode
            switch mode {
            case .none: style = .none
            case .shape(let shape): style = shape
            case .image: style = .customImage
            }
            baseSize = CGFloat(IndicatorSizePolicy.normalized(settings.size, fallback: style.fallbackSize))
            metrics = HaloView.sizeMetrics(for: mode, baseSize: baseSize)
        }

        static func == (lhs: Rendering, rhs: Rendering) -> Bool {
            guard lhs.settings == rhs.settings, lhs.style == rhs.style else { return false }
            if case .image(let a) = lhs.mode, case .image(let b) = rhs.mode { return a === b }
            return true
        }

        func fitted(in availableSize: CGSize) -> Rendering {
            guard availableSize.width.isFinite, availableSize.height.isFinite,
                  availableSize.width > 0, availableSize.height > 0,
                  settings.size.isFinite, settings.size > 0,
                  visualSize.width > 0, visualSize.height > 0 else { return self }
            let maxWidth = max(CGFloat(IndicatorSizePolicy.minimum), availableSize.width - metrics.padding * 2)
            let maxHeight = max(CGFloat(IndicatorSizePolicy.minimum), availableSize.height - metrics.padding * 2)
            let scale = min(maxWidth / visualSize.width, maxHeight / visualSize.height)
            guard scale.isFinite, scale > 0, scale < 1 else { return self }
            let size = IndicatorSizePolicy.normalized(floor(settings.size * Double(scale)), fallback: style.fallbackSize)
            return Rendering(settings.replacingSize(size), mode: mode)
        }
    }

    static func preferredSize(for settings: ResolvedIndicatorSettings) -> CGSize {
        Rendering(settings).metrics.preferredSize
    }

    static func visualSize(for settings: ResolvedIndicatorSettings) -> CGSize {
        Rendering(settings).visualSize
    }

    static func settings(_ settings: ResolvedIndicatorSettings, fittingIn availableSize: CGSize) -> ResolvedIndicatorSettings {
        Rendering(settings).fitted(in: availableSize).settings
    }
}
