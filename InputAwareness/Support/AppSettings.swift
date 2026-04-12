import AppKit

enum IndicatorStyle: String, Codable, CaseIterable {
    case none
    case halo
    case ring
    case dot
    case customImage

    var displayLabel: String {
        switch self {
        case .none:
            return "None"
        case .halo:
            return "Halo"
        case .ring:
            return "Ring"
        case .dot:
            return "Dot"
        case .customImage:
            return "Custom Image"
        }
    }

    var fallbackSize: Double {
        switch self {
        case .none:
            return 0
        case .halo:
            return 24
        case .ring:
            return 18
        case .dot:
            return 10
        case .customImage:
            return 18
        }
    }
}

enum OverlayTransportMode: String, Codable, CaseIterable {
    case displayPanelsA
    case floatingPanelB

    var displayLabel: String {
        switch self {
        case .displayPanelsA:
            return "A / Display Panels"
        case .floatingPanelB:
            return "B / Floating Panel"
        }
    }
}

struct IndicatorColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.init(
            red: Double(converted.redComponent),
            green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent),
            alpha: Double(converted.alphaComponent)
        )
    }

    var nsColor: NSColor {
        NSColor(
            srgbRed: clamped(red),
            green: clamped(green),
            blue: clamped(blue),
            alpha: clamped(alpha)
        )
    }

    private func clamped(_ value: Double) -> CGFloat {
        CGFloat(min(max(value, 0), 1))
    }
}

struct SourceColorPalette: Codable, Equatable {
    var korean: IndicatorColor
    var english: IndicatorColor
    var unknown: IndicatorColor

    func color(for source: InputSourceState) -> IndicatorColor {
        switch source {
        case .korean:
            return korean
        case .english:
            return english
        case .unknown:
            return unknown
        }
    }

    mutating func setColor(_ color: IndicatorColor, for source: InputSourceState) {
        switch source {
        case .korean:
            korean = color
        case .english:
            english = color
        case .unknown:
            unknown = color
        }
    }
}

struct GlobalIndicatorSettings: Codable, Equatable {
    var masterEnabled: Bool
    var style: IndicatorStyle
    var customImagePath: String?
    var size: Double
    var opacity: Double
    var offsetX: Double
    var offsetY: Double
    var colors: SourceColorPalette
    var transportMode: OverlayTransportMode
}

struct SourceIndicatorOverride: Codable, Equatable {
    var isOverrideEnabled: Bool
    var isEnabled: Bool?
    var style: IndicatorStyle?
    var customImagePath: String?
    var size: Double?
    var opacity: Double?
    var offsetX: Double?
    var offsetY: Double?
    var color: IndicatorColor?

    init(
        isOverrideEnabled: Bool = false,
        isEnabled: Bool? = nil,
        style: IndicatorStyle? = nil,
        customImagePath: String? = nil,
        size: Double? = nil,
        opacity: Double? = nil,
        offsetX: Double? = nil,
        offsetY: Double? = nil,
        color: IndicatorColor? = nil
    ) {
        self.isOverrideEnabled = isOverrideEnabled
        self.isEnabled = isEnabled
        self.style = style
        self.customImagePath = customImagePath
        self.size = size
        self.opacity = opacity
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.color = color
    }
}

struct PerSourceIndicatorOverrides: Codable, Equatable {
    var korean: SourceIndicatorOverride
    var english: SourceIndicatorOverride
    var unknown: SourceIndicatorOverride

    init(
        korean: SourceIndicatorOverride = SourceIndicatorOverride(),
        english: SourceIndicatorOverride = SourceIndicatorOverride(),
        unknown: SourceIndicatorOverride = SourceIndicatorOverride()
    ) {
        self.korean = korean
        self.english = english
        self.unknown = unknown
    }

    subscript(source: InputSourceState) -> SourceIndicatorOverride {
        get {
            switch source {
            case .korean:
                return korean
            case .english:
                return english
            case .unknown:
                return unknown
            }
        }
        set {
            switch source {
            case .korean:
                korean = newValue
            case .english:
                english = newValue
            case .unknown:
                unknown = newValue
            }
        }
    }
}

struct ResolvedIndicatorSettings: Equatable {
    let source: InputSourceState
    let masterEnabled: Bool
    let sourceEnabled: Bool
    let style: IndicatorStyle
    let customImagePath: String?
    let size: Double
    let opacity: Double
    let offsetX: Double
    let offsetY: Double
    let color: IndicatorColor
    let transportMode: OverlayTransportMode

    var shouldDisplay: Bool {
        masterEnabled && sourceEnabled && style != .none
    }

    var debugSummary: String {
        "\(source.storageKey) enabled=\(shouldDisplay) style=\(style.rawValue) size=\(size) opacity=\(opacity) offset=(\(offsetX), \(offsetY))"
    }
}

struct AppSettings: Codable, Equatable {
    var global: GlobalIndicatorSettings
    var perSource: PerSourceIndicatorOverrides

    static func makeDefaults() -> AppSettings {
        AppSettings(
            global: GlobalIndicatorSettings(
                masterEnabled: true,
                style: .ring,
                customImagePath: nil,
                size: 18,
                opacity: 1.0,
                offsetX: 10,
                offsetY: -10,
                colors: SourceColorPalette(
                    korean: IndicatorColor(red: 1.0, green: 0.69, blue: 0.30, alpha: 1.0),
                    english: IndicatorColor(red: 0.24, green: 0.79, blue: 1.0, alpha: 1.0),
                    unknown: IndicatorColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1.0)
                ),
                transportMode: .displayPanelsA
            ),
            perSource: PerSourceIndicatorOverrides()
        )
    }

    func resolvedIndicatorSettings(for source: InputSourceState) -> ResolvedIndicatorSettings {
        let override = perSource[source]

        let sourceEnabled = override.isOverrideEnabled ? (override.isEnabled ?? true) : true
        let style = override.isOverrideEnabled ? (override.style ?? global.style) : global.style
        let customImagePath = normalizedImagePath(
            override.isOverrideEnabled ? (override.customImagePath ?? global.customImagePath) : global.customImagePath
        )
        let size = resolvedSize(
            override.isOverrideEnabled ? override.size : nil,
            globalValue: global.size,
            style: style
        )
        let opacity = resolvedOpacity(override.isOverrideEnabled ? override.opacity : nil, globalValue: global.opacity)
        let offsetX = override.isOverrideEnabled ? (override.offsetX ?? global.offsetX) : global.offsetX
        let offsetY = override.isOverrideEnabled ? (override.offsetY ?? global.offsetY) : global.offsetY
        let color = override.isOverrideEnabled ? (override.color ?? global.colors.color(for: source)) : global.colors.color(for: source)

        return ResolvedIndicatorSettings(
            source: source,
            masterEnabled: global.masterEnabled,
            sourceEnabled: sourceEnabled,
            style: style,
            customImagePath: customImagePath,
            size: size,
            opacity: opacity,
            offsetX: offsetX,
            offsetY: offsetY,
            color: color,
            transportMode: global.transportMode
        )
    }

    private func resolvedSize(_ overrideValue: Double?, globalValue: Double, style: IndicatorStyle) -> Double {
        let candidate = overrideValue ?? globalValue
        return candidate > 0 ? candidate : style.fallbackSize
    }

    private func resolvedOpacity(_ overrideValue: Double?, globalValue: Double) -> Double {
        let candidate = overrideValue ?? globalValue
        return min(max(candidate, 0), 1)
    }

    private func normalizedImagePath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}
