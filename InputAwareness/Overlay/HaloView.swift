import AppKit

final class HaloView: NSView {
    private let outerGlowLayer = CAShapeLayer()
    private let midGlowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private let imageLayer = CALayer()

    private var currentStyle: IndicatorStyle = .ring
    private var currentColor = NSColor.systemGray
    private var currentOpacity: CGFloat = 1.0
    private var currentSize: CGFloat = 18
    private var currentImagePath: String?

    var preferredSize: CGSize {
        CGSize(width: currentSize, height: currentSize)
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

    func apply(settings: ResolvedIndicatorSettings) {
        currentStyle = settings.style
        currentColor = settings.color.nsColor
        currentOpacity = CGFloat(settings.opacity)
        currentSize = CGFloat(settings.size)
        currentImagePath = settings.customImagePath
        frame.size = preferredSize

        layoutIndicatorLayers()
        updateIndicatorColors()
        updateImageLayer()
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
        let bounds = self.bounds

        outerGlowLayer.frame = bounds
        midGlowLayer.frame = bounds
        coreLayer.frame = bounds
        imageLayer.frame = bounds

        switch currentStyle {
        case .none, .customImage:
            outerGlowLayer.path = nil
            midGlowLayer.path = nil
            coreLayer.path = nil

        case .halo:
            outerGlowLayer.path = CGPath(ellipseIn: bounds, transform: nil)
            midGlowLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width * 0.25, dy: bounds.height * 0.25), transform: nil)
            coreLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width * 0.42, dy: bounds.height * 0.42), transform: nil)

        case .ring:
            outerGlowLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
            midGlowLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width * 0.20, dy: bounds.height * 0.20), transform: nil)
            coreLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width * 0.39, dy: bounds.height * 0.39), transform: nil)

        case .dot:
            outerGlowLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: 0.5, dy: 0.5), transform: nil)
            midGlowLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width * 0.25, dy: bounds.height * 0.25), transform: nil)
            coreLayer.path = nil
        }
    }

    private func updateIndicatorColors() {
        imageLayer.isHidden = currentStyle != .customImage

        switch currentStyle {
        case .none:
            clearShapeLayers()

        case .halo:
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

        case .ring:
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

        case .dot:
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

        case .customImage:
            clearShapeLayers()
        }
    }

    private func updateImageLayer() {
        guard currentStyle == .customImage else {
            imageLayer.contents = nil
            return
        }

        guard
            let currentImagePath,
            let image = NSImage(contentsOfFile: currentImagePath),
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            imageLayer.contents = nil
            return
        }

        imageLayer.opacity = Float(currentOpacity)
        imageLayer.contents = cgImage
    }

    private func clearShapeLayers() {
        for layer in [outerGlowLayer, midGlowLayer, coreLayer] {
            layer.fillColor = NSColor.clear.cgColor
            layer.strokeColor = nil
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
        }
    }
}
