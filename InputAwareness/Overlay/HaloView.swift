import AppKit

enum HaloStyle: String {
    case softHalo
    case microRing
    case accentDot

    static var selected: HaloStyle {
        let rawValue = ProcessInfo.processInfo.environment["INPUT_AWARENESS_STYLE"]?.lowercased()

        switch rawValue {
        case "soft", "softhalo", "halo":
            return .softHalo
        case "dot", "accent", "accentdot":
            return .accentDot
        default:
            return .microRing
        }
    }
}

final class HaloView: NSView {
    static var preferredSize: CGSize {
        switch HaloStyle.selected {
        case .softHalo:
            return CGSize(width: 24, height: 24)
        case .microRing:
            return CGSize(width: 18, height: 18)
        case .accentDot:
            return CGSize(width: 10, height: 10)
        }
    }

    private let outerGlowLayer = CAShapeLayer()
    private let midGlowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()

    private var currentColor = NSColor.systemGray

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        configureLayers()
        apply(state: .unknown)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        layoutHaloLayers()
    }

    func apply(state: InputSourceState) {
        currentColor = color(for: state)
        updateHaloColors()
    }

    private func configureLayers() {
        guard let rootLayer = layer else { return }

        for sublayer in [outerGlowLayer, midGlowLayer, coreLayer] {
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
            ]
            rootLayer.addSublayer(sublayer)
        }

        outerGlowLayer.shadowOffset = .zero
        midGlowLayer.shadowOffset = .zero
        coreLayer.shadowOffset = .zero
    }

    private func layoutHaloLayers() {
        let bounds = self.bounds

        switch HaloStyle.selected {
        case .softHalo:
            let outerRect = bounds
            let innerRect = bounds.insetBy(dx: 6, dy: 6)
            let coreRect = bounds.insetBy(dx: 10, dy: 10)

            outerGlowLayer.frame = bounds
            outerGlowLayer.path = CGPath(ellipseIn: outerRect, transform: nil)

            midGlowLayer.frame = bounds
            midGlowLayer.path = CGPath(ellipseIn: innerRect, transform: nil)

            coreLayer.frame = bounds
            coreLayer.path = CGPath(ellipseIn: coreRect, transform: nil)

        case .microRing:
            let outerRect = bounds.insetBy(dx: 1, dy: 1)
            let innerRect = bounds.insetBy(dx: 3.5, dy: 3.5)
            let coreRect = bounds.insetBy(dx: 7, dy: 7)

            outerGlowLayer.frame = bounds
            outerGlowLayer.path = CGPath(ellipseIn: outerRect, transform: nil)

            midGlowLayer.frame = bounds
            midGlowLayer.path = CGPath(ellipseIn: innerRect, transform: nil)

            coreLayer.frame = bounds
            coreLayer.path = CGPath(ellipseIn: coreRect, transform: nil)

        case .accentDot:
            let glowRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let coreRect = bounds.insetBy(dx: 2.5, dy: 2.5)

            outerGlowLayer.frame = bounds
            outerGlowLayer.path = CGPath(ellipseIn: glowRect, transform: nil)

            midGlowLayer.frame = bounds
            midGlowLayer.path = CGPath(ellipseIn: coreRect, transform: nil)

            coreLayer.frame = bounds
            coreLayer.path = nil
        }
    }

    private func updateHaloColors() {
        switch HaloStyle.selected {
        case .softHalo:
            outerGlowLayer.fillColor = currentColor.withAlphaComponent(0.08).cgColor
            outerGlowLayer.strokeColor = nil
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = 0.16
            outerGlowLayer.shadowRadius = 6

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.12).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowColor = currentColor.cgColor
            midGlowLayer.shadowOpacity = 0.10
            midGlowLayer.shadowRadius = 3

            coreLayer.fillColor = currentColor.withAlphaComponent(0.30).cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0

        case .microRing:
            outerGlowLayer.fillColor = NSColor.clear.cgColor
            outerGlowLayer.strokeColor = currentColor.withAlphaComponent(0.34).cgColor
            outerGlowLayer.lineWidth = 1.25
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = 0.10
            outerGlowLayer.shadowRadius = 2

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.05).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowOpacity = 0
            midGlowLayer.shadowRadius = 0

            coreLayer.fillColor = currentColor.withAlphaComponent(0.30).cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0

        case .accentDot:
            outerGlowLayer.fillColor = currentColor.withAlphaComponent(0.12).cgColor
            outerGlowLayer.strokeColor = nil
            outerGlowLayer.shadowColor = currentColor.cgColor
            outerGlowLayer.shadowOpacity = 0.08
            outerGlowLayer.shadowRadius = 2

            midGlowLayer.fillColor = currentColor.withAlphaComponent(0.44).cgColor
            midGlowLayer.strokeColor = nil
            midGlowLayer.shadowOpacity = 0
            midGlowLayer.shadowRadius = 0

            coreLayer.fillColor = NSColor.clear.cgColor
            coreLayer.strokeColor = nil
            coreLayer.shadowOpacity = 0
            coreLayer.shadowRadius = 0
        }
    }

    private func color(for state: InputSourceState) -> NSColor {
        switch state {
        case .kor:
            return NSColor(srgbRed: 1.0, green: 0.69, blue: 0.30, alpha: 1.0)
        case .eng:
            return NSColor(srgbRed: 0.24, green: 0.79, blue: 1.0, alpha: 1.0)
        case .unknown:
            return NSColor(srgbRed: 0.68, green: 0.70, blue: 0.74, alpha: 1.0)
        }
    }
}
