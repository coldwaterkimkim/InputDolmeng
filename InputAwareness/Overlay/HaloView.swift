import AppKit

final class HaloView: NSView {
    private struct CachedImage {
        let path: String
        let image: CGImage?
    }

    private struct SizeMetrics {
        let visualSize: CGSize
        let preferredSize: CGSize
        let padding: CGFloat
    }

    private struct PreferredSizeCacheEntry {
        let key: String
        let metrics: SizeMetrics
    }

    private enum RenderMode {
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
    private var currentPreferredSize: CGSize = CGSize(width: 18, height: 18)
    private var lastAppliedSettings: ResolvedIndicatorSettings?
    private var cachedImage: CachedImage?
    private var dragAnchorOffset = CGPoint.zero

    private static var preferredSizeCache: PreferredSizeCacheEntry?

    var isInteractive = false
    var onDragChanged: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?

    var preferredSize: CGSize {
        currentPreferredSize
    }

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
        if lastAppliedSettings == settings {
            return
        }

        let previousStyle = currentStyle
        let previousSize = currentPreferredSize

        currentColor = settings.color.nsColor
        currentOpacity = max(0, min(CGFloat(settings.opacity), 1))
        currentRenderMode = makeRenderMode(for: settings)
        currentStyle = resolvedStyle(for: currentRenderMode)
        currentSize = clampedSize(for: settings.size, style: currentStyle)
        currentPreferredSize = Self.sizeMetrics(for: currentRenderMode, baseSize: currentSize).preferredSize
        let needsRelayout = previousStyle != currentStyle || previousSize != currentPreferredSize

        if frame.size != preferredSize {
            frame.size = preferredSize
        }

        if needsRelayout {
            layoutIndicatorLayers()
        }
        updateIndicatorAppearance()
        lastAppliedSettings = settings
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

    private func makeRenderMode(for settings: ResolvedIndicatorSettings) -> RenderMode {
        switch settings.style {
        case .none:
            return .none
        case .halo, .ring, .dot:
            return .shape(settings.style)
        case .customImage:
            guard let image = loadCustomImage(from: settings.customImagePath) else {
                return .shape(Constants.customImageFallbackStyle)
            }
            return .image(image)
        }
    }

    private func loadCustomImage(from path: String?) -> CGImage? {
        guard
            let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
            !path.isEmpty
        else {
            cachedImage = nil
            return nil
        }

        if let cachedImage, cachedImage.path == path {
            return cachedImage.image
        }

        let trimmedImage = Self.loadTrimmedImage(at: path)
        cachedImage = CachedImage(path: path, image: trimmedImage)
        return trimmedImage
    }

    private func clampedSize(for requestedSize: Double, style: IndicatorStyle) -> CGFloat {
        CGFloat(IndicatorSizePolicy.normalized(requestedSize, fallback: style.fallbackSize))
    }

    private func resolvedStyle(for renderMode: RenderMode) -> IndicatorStyle {
        switch renderMode {
        case .none:
            return .none
        case .shape(let style):
            return style
        case .image:
            return .customImage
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

    static func preferredSize(for settings: ResolvedIndicatorSettings) -> CGSize {
        sizeMetrics(for: settings).preferredSize
    }

    static func visualSize(for settings: ResolvedIndicatorSettings) -> CGSize {
        sizeMetrics(for: settings).visualSize
    }

    static func renderingPadding(for settings: ResolvedIndicatorSettings) -> CGFloat {
        sizeMetrics(for: settings).padding
    }

    static func settings(_ settings: ResolvedIndicatorSettings, fittingIn availableSize: CGSize) -> ResolvedIndicatorSettings {
        guard
            availableSize.width.isFinite,
            availableSize.height.isFinite,
            availableSize.width > 0,
            availableSize.height > 0,
            settings.size.isFinite,
            settings.size > 0
        else {
            return settings
        }

        let metrics = sizeMetrics(for: settings)
        guard metrics.visualSize.width > 0, metrics.visualSize.height > 0 else {
            return settings
        }

        let maxVisualWidth = max(CGFloat(IndicatorSizePolicy.minimum), availableSize.width - (metrics.padding * 2))
        let maxVisualHeight = max(CGFloat(IndicatorSizePolicy.minimum), availableSize.height - (metrics.padding * 2))

        guard metrics.visualSize.width > maxVisualWidth || metrics.visualSize.height > maxVisualHeight else {
            return settings
        }

        let scale = min(maxVisualWidth / metrics.visualSize.width, maxVisualHeight / metrics.visualSize.height)
        guard scale.isFinite, scale > 0 else {
            return settings
        }

        let fittedSize = IndicatorSizePolicy.normalized(
            floor(settings.size * Double(scale)),
            fallback: settings.style.fallbackSize
        )
        return settings.replacingSize(fittedSize)
    }

    private static func sizeMetrics(for settings: ResolvedIndicatorSettings) -> SizeMetrics {
        let normalizedPath = settings.customImagePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cacheKey = "\(settings.style.rawValue)|\(normalizedPath)|\(settings.size)"
        if let cache = preferredSizeCache, cache.key == cacheKey {
            return cache.metrics
        }

        let baseSize = clampedSizeValue(for: settings.size, style: settings.style)
        let renderMode: RenderMode

        switch settings.style {
        case .none:
            renderMode = .none
        case .halo, .ring, .dot:
            renderMode = .shape(settings.style)
        case .customImage:
            if let image = loadTrimmedImage(at: normalizedPath) {
                renderMode = .image(image)
            } else {
                renderMode = .shape(Constants.customImageFallbackStyle)
            }
        }

        let metrics = Self.sizeMetrics(for: renderMode, baseSize: baseSize)
        preferredSizeCache = PreferredSizeCacheEntry(key: cacheKey, metrics: metrics)
        return metrics
    }

    private static func loadTrimmedImage(at path: String) -> CGImage? {
        guard !path.isEmpty else { return nil }
        let image = NSImage(contentsOfFile: path)
        let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        return cgImage.flatMap(trimTransparentPadding(from:))
    }

    private static func clampedSizeValue(for requestedSize: Double, style: IndicatorStyle) -> CGFloat {
        CGFloat(IndicatorSizePolicy.normalized(requestedSize, fallback: style.fallbackSize))
    }

    private static func trimTransparentPadding(from image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height

        guard width > 0, height > 0 else { return image }

        let bytesPerPixel = 4
        let bitsPerComponent = 8
        let bytesPerRow = width * bytesPerPixel
        var pixelBuffer = [UInt8](repeating: 0, count: height * bytesPerRow)

        guard let context = CGContext(
            data: &pixelBuffer,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            for x in 0..<width {
                let alphaIndex = y * bytesPerRow + x * bytesPerPixel + 3
                if pixelBuffer[alphaIndex] > 0 {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }

        guard maxX >= minX, maxY >= minY else {
            return image
        }

        let cropRect = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )

        return image.cropping(to: cropRect) ?? image
    }
}
