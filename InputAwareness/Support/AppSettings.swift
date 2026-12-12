import AppKit
import Carbon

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

enum IndicatorSizePolicy {
    static let minimum: Double = 6
    static let sliderMaximum: Double = 360

    // Sizes typed above the slider range are supported. The controls also
    // display rounded points as an Int, which can overflow for finite Doubles.
    static func isRepresentable(_ size: Double) -> Bool {
        Int(exactly: size.rounded()) != nil
    }

    static func normalized(_ requestedSize: Double, fallback: Double) -> Double {
        if isRepresentable(requestedSize), requestedSize > 0 {
            return max(requestedSize, minimum)
        }
        return isRepresentable(fallback) ? max(fallback, minimum) : minimum
    }
}

enum OverlayCompatibilityMode: String, Codable, CaseIterable {
    case safe
    case balanced
    case aggressive

    var displayLabel: String {
        switch self {
        case .safe:
            return "Safe"
        case .balanced:
            return "Balanced"
        case .aggressive:
            return "Aggressive"
        }
    }

    var helperDescription: String {
        switch self {
        case .safe:
            return "Lowest overlay window level. Best chance of not disturbing app hover and redraw."
        case .balanced:
            return "Middle ground. Tries to stay visible without using the highest window layer."
        case .aggressive:
            return "Highest window layer. Use only when visibility matters more than compatibility."
        }
    }

    var windowLevel: NSWindow.Level {
        switch self {
        case .safe:
            return .floating
        case .balanced:
            return .statusBar
        case .aggressive:
            return .screenSaver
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

    func clamped() -> IndicatorColor {
        IndicatorColor(
            red: Double(clamped(red)),
            green: Double(clamped(green)),
            blue: Double(clamped(blue)),
            alpha: Double(clamped(alpha))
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

struct GeneratedIndicatorBadgeSettings: Codable, Equatable {
    var text: String
    var backgroundColor: IndicatorColor
    var textColor: IndicatorColor
    var strokeWidth: Double
    var textWeight: Double
    var cornerRadius: Double
    var fontName: String?

    private enum CodingKeys: String, CodingKey {
        case text
        case backgroundColor
        case textColor
        case strokeWidth
        case textWeight
        case cornerRadius
        case fontName
    }

    init(
        text: String,
        backgroundColor: IndicatorColor = IndicatorColor(red: 1, green: 1, blue: 1, alpha: 1),
        textColor: IndicatorColor = IndicatorColor(red: 0, green: 0, blue: 0, alpha: 1),
        strokeWidth: Double = 4,
        textWeight: Double = 0,
        cornerRadius: Double = 6,
        fontName: String? = nil
    ) {
        self.text = text
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.strokeWidth = strokeWidth
        self.textWeight = textWeight
        self.cornerRadius = cornerRadius
        self.fontName = fontName
    }

    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        self.init(
            text: try fields.read(.text) ?? "",
            backgroundColor: try fields.read(.backgroundColor)
                ?? IndicatorColor(red: 1, green: 1, blue: 1, alpha: 1),
            textColor: try fields.read(.textColor)
                ?? IndicatorColor(red: 0, green: 0, blue: 0, alpha: 1),
            strokeWidth: try fields.read(.strokeWidth) ?? 4,
            textWeight: try fields.read(.textWeight) ?? 0,
            cornerRadius: try fields.read(.cornerRadius) ?? 6,
            fontName: try fields.read(.fontName)
        )
    }

    static func defaultForSource(_ source: InputSourceState) -> GeneratedIndicatorBadgeSettings {
        let text: String
        switch source {
        case .korean:
            text = "한글"
        case .english:
            text = "En"
        case .unknown:
            text = "?"
        }

        return GeneratedIndicatorBadgeSettings(text: text)
    }

    func normalized(for source: InputSourceState) -> GeneratedIndicatorBadgeSettings {
        let fallbackText = Self.defaultForSource(source).text
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return GeneratedIndicatorBadgeSettings(
            text: trimmedText.isEmpty ? fallbackText : String(trimmedText.prefix(12)),
            backgroundColor: backgroundColor.clamped(),
            textColor: textColor.clamped(),
            strokeWidth: min(max(strokeWidth, 0), 10),
            textWeight: min(max(textWeight, -0.8), 0.8),
            cornerRadius: min(max(cornerRadius, 0), 18),
            fontName: normalizedFontName(fontName)
        )
    }

    private func normalizedFontName(_ rawValue: String?) -> String? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}

enum IndicatorPlacementMode: String, Codable {
    case fixed
    case followCaret
}

enum DisplayIndicatorEdgeAnchor: String, Codable, CaseIterable {
    case topLeft
    case topCenter
    case topRight
    case middleRight
    case bottomRight
    case bottomCenter
    case bottomLeft
    case middleLeft

    static let fourCorners: [DisplayIndicatorEdgeAnchor] = [
        .topLeft,
        .topRight,
        .bottomRight,
        .bottomLeft,
    ]

    static let eightEdges: [DisplayIndicatorEdgeAnchor] = [
        .topLeft,
        .topCenter,
        .topRight,
        .middleRight,
        .bottomRight,
        .bottomCenter,
        .bottomLeft,
        .middleLeft,
    ]
}

struct DisplayIndicatorPlacement: Codable, Equatable {
    var id: String
    var originX: Double
    var originY: Double
    var referenceScreenWidth: Double?
    var referenceScreenHeight: Double?
    var edgeAnchor: DisplayIndicatorEdgeAnchor?

    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        id = try fields.read(.id) ?? UUID().uuidString
        originX = try fields.container.decode(Double.self, forKey: .originX)
        originY = try fields.container.decode(Double.self, forKey: .originY)
        referenceScreenWidth = try fields.read(.referenceScreenWidth)
        referenceScreenHeight = try fields.read(.referenceScreenHeight)
        edgeAnchor = try fields.read(.edgeAnchor, String.self)
            .flatMap(DisplayIndicatorEdgeAnchor.init(rawValue:))
    }

    init(
        id: String = UUID().uuidString,
        originX: Double,
        originY: Double,
        referenceScreenWidth: Double? = nil,
        referenceScreenHeight: Double? = nil,
        edgeAnchor: DisplayIndicatorEdgeAnchor? = nil
    ) {
        self.id = id
        self.originX = originX
        self.originY = originY
        self.referenceScreenWidth = referenceScreenWidth
        self.referenceScreenHeight = referenceScreenHeight
        self.edgeAnchor = edgeAnchor
    }

    static func defaultBottomLeft() -> DisplayIndicatorPlacement {
        DisplayIndicatorPlacement(
            id: "default-display-indicator",
            originX: 0,
            originY: 0,
            edgeAnchor: .bottomLeft
        )
    }

    static func centeredDefault() -> DisplayIndicatorPlacement {
        // A sentinel value interpreted by the overlay as screen center on first render.
        DisplayIndicatorPlacement(originX: -1, originY: -1)
    }

    static func preset(
        anchors: [DisplayIndicatorEdgeAnchor],
        referenceScreenSize: CGSize,
        indicatorSize: CGSize
    ) -> [DisplayIndicatorPlacement] {
        anchors.map { anchor in
            let origin = DisplayIndicatorGeometry.anchoredOrigin(
                anchor: anchor,
                targetScreenSize: referenceScreenSize,
                indicatorSize: indicatorSize
            )

            return DisplayIndicatorPlacement(
                originX: Double(origin.x),
                originY: Double(origin.y),
                referenceScreenWidth: Double(referenceScreenSize.width),
                referenceScreenHeight: Double(referenceScreenSize.height),
                edgeAnchor: anchor
            )
        }
    }

    var referenceScreenSize: CGSize? {
        guard
            let referenceScreenWidth,
            let referenceScreenHeight,
            referenceScreenWidth.isFinite,
            referenceScreenHeight.isFinite,
            referenceScreenWidth > 0,
            referenceScreenHeight > 0
        else {
            return nil
        }

        return CGSize(width: CGFloat(referenceScreenWidth), height: CGFloat(referenceScreenHeight))
    }
}

enum DisplayIndicatorGeometry {
    static func origin(
        for indicator: DisplayIndicatorPlacement,
        targetScreenSize: CGSize,
        indicatorSize: CGSize,
        referenceScreenSize: CGSize
    ) -> CGPoint {
        if let edgeAnchor = indicator.edgeAnchor {
            return anchoredOrigin(
                anchor: edgeAnchor,
                targetScreenSize: targetScreenSize,
                indicatorSize: indicatorSize
            )
        }

        let maxX = max(0, targetScreenSize.width - indicatorSize.width)
        let maxY = max(0, targetScreenSize.height - indicatorSize.height)

        if indicator.originX < 0 || indicator.originY < 0 {
            return CGPoint(
                x: round(maxX / 2),
                y: round(maxY / 2)
            )
        }

        let referenceMaxX = max(0, referenceScreenSize.width - indicatorSize.width)
        let referenceMaxY = max(0, referenceScreenSize.height - indicatorSize.height)

        return CGPoint(
            x: scaledAxisOrigin(CGFloat(indicator.originX), referenceMax: referenceMaxX, targetMax: maxX),
            y: scaledAxisOrigin(CGFloat(indicator.originY), referenceMax: referenceMaxY, targetMax: maxY)
        )
    }

    static func anchoredOrigin(
        anchor: DisplayIndicatorEdgeAnchor,
        targetScreenSize: CGSize,
        indicatorSize: CGSize
    ) -> CGPoint {
        let maxX = max(0, targetScreenSize.width - indicatorSize.width)
        let maxY = max(0, targetScreenSize.height - indicatorSize.height)
        let centerX = round(maxX / 2)
        let centerY = round(maxY / 2)

        switch anchor {
        case .topLeft:
            return CGPoint(x: 0, y: maxY)
        case .topCenter:
            return CGPoint(x: centerX, y: maxY)
        case .topRight:
            return CGPoint(x: maxX, y: maxY)
        case .middleRight:
            return CGPoint(x: maxX, y: centerY)
        case .bottomRight:
            return CGPoint(x: maxX, y: 0)
        case .bottomCenter:
            return CGPoint(x: centerX, y: 0)
        case .bottomLeft:
            return CGPoint(x: 0, y: 0)
        case .middleLeft:
            return CGPoint(x: 0, y: centerY)
        }
    }

    static func referenceScreenSize(
        for indicator: DisplayIndicatorPlacement,
        indicatorSize: CGSize,
        targetScreenSize: CGSize,
        candidateScreenSizes: [CGSize],
        allIndicators: [DisplayIndicatorPlacement]
    ) -> CGSize {
        if let referenceScreenSize = indicator.referenceScreenSize {
            return referenceScreenSize
        }

        return inferredLegacyReferenceScreenSize(
            indicatorSize: indicatorSize,
            candidateScreenSizes: candidateScreenSizes,
            allIndicators: allIndicators
        ) ?? targetScreenSize
    }

    private static func scaledAxisOrigin(_ origin: CGFloat, referenceMax: CGFloat, targetMax: CGFloat) -> CGFloat {
        guard referenceMax > 0, targetMax > 0 else {
            return round(min(max(origin, 0), targetMax))
        }

        let ratio = min(max(origin / referenceMax, 0), 1)
        return round(ratio * targetMax)
    }

    static func inferredLegacyReferenceScreenSize(
        indicatorSize: CGSize,
        candidateScreenSizes: [CGSize],
        allIndicators: [DisplayIndicatorPlacement]
    ) -> CGSize? {
        let legacyIndicators = allIndicators.filter {
            $0.referenceScreenSize == nil && $0.originX >= 0 && $0.originY >= 0
        }
        guard !legacyIndicators.isEmpty else { return nil }

        let maxOriginX = CGFloat(legacyIndicators.map(\.originX).max() ?? 0)
        let maxOriginY = CGFloat(legacyIndicators.map(\.originY).max() ?? 0)
        let hasHorizontalSignal = maxOriginX > indicatorSize.width
        let hasVerticalSignal = maxOriginY > indicatorSize.height
        guard hasHorizontalSignal || hasVerticalSignal else { return nil }

        let expectedWidth = maxOriginX + indicatorSize.width
        let expectedHeight = maxOriginY + indicatorSize.height
        let candidates = candidateScreenSizes.filter {
            $0.width >= maxOriginX && $0.height >= maxOriginY
        }
        guard !candidates.isEmpty else { return nil }

        return candidates.min { lhs, rhs in
            legacyReferenceScore(
                candidate: lhs,
                expectedWidth: expectedWidth,
                expectedHeight: expectedHeight,
                hasHorizontalSignal: hasHorizontalSignal,
                hasVerticalSignal: hasVerticalSignal
            ) < legacyReferenceScore(
                candidate: rhs,
                expectedWidth: expectedWidth,
                expectedHeight: expectedHeight,
                hasHorizontalSignal: hasHorizontalSignal,
                hasVerticalSignal: hasVerticalSignal
            )
        }
    }

    private static func legacyReferenceScore(
        candidate: CGSize,
        expectedWidth: CGFloat,
        expectedHeight: CGFloat,
        hasHorizontalSignal: Bool,
        hasVerticalSignal: Bool
    ) -> CGFloat {
        var score: CGFloat = 0
        if hasHorizontalSignal {
            score += abs(candidate.width - expectedWidth) / max(candidate.width, 1)
        }
        if hasVerticalSignal {
            score += abs(candidate.height - expectedHeight) / max(candidate.height, 1)
        }
        return score
    }
}

struct KeyboardShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    static let defaultAlwaysShowToggle = KeyboardShortcut(
        keyCode: UInt32(kVK_ANSI_I),
        modifiers: UInt32(controlKey | optionKey | cmdKey),
        keyLabel: "I"
    )

    var isValid: Bool {
        !keyLabel.isEmpty && modifierCount >= 2
    }

    var displayLabel: String {
        var parts: [String] = []

        if modifiers & UInt32(controlKey) != 0 {
            parts.append("Control")
        }
        if modifiers & UInt32(optionKey) != 0 {
            parts.append("Option")
        }
        if modifiers & UInt32(shiftKey) != 0 {
            parts.append("Shift")
        }
        if modifiers & UInt32(cmdKey) != 0 {
            parts.append("Command")
        }

        parts.append(keyLabel.uppercased())
        return parts.joined(separator: "+")
    }

    func normalized() -> KeyboardShortcut {
        guard isValid else {
            return .defaultAlwaysShowToggle
        }

        return KeyboardShortcut(
            keyCode: keyCode,
            modifiers: modifiers,
            keyLabel: Self.keyLabel(for: keyCode, fallback: keyLabel)
        )
    }

    static func keyLabel(for keyCode: UInt32, fallback: String) -> String {
        let keyMap: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A",
            UInt32(kVK_ANSI_B): "B",
            UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D",
            UInt32(kVK_ANSI_E): "E",
            UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G",
            UInt32(kVK_ANSI_H): "H",
            UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J",
            UInt32(kVK_ANSI_K): "K",
            UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M",
            UInt32(kVK_ANSI_N): "N",
            UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P",
            UInt32(kVK_ANSI_Q): "Q",
            UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S",
            UInt32(kVK_ANSI_T): "T",
            UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V",
            UInt32(kVK_ANSI_W): "W",
            UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y",
            UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0",
            UInt32(kVK_ANSI_1): "1",
            UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3",
            UInt32(kVK_ANSI_4): "4",
            UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6",
            UInt32(kVK_ANSI_7): "7",
            UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
        ]

        return keyMap[keyCode] ?? fallback.uppercased()
    }

    private var modifierCount: Int {
        [
            UInt32(controlKey),
            UInt32(optionKey),
            UInt32(shiftKey),
            UInt32(cmdKey),
        ].filter { modifiers & $0 != 0 }.count
    }
}

// Track damage only while reading persisted settings. A missing optional key is
// a normal upgrade from an earlier version, not a reason to back up a file.
private final class SettingsRecovery {
    static let key = CodingUserInfoKey(rawValue: "InputAwareness.settingsRecovery")!
    var needed = false
}

private struct SettingsFields<Key: CodingKey> {
    let container: KeyedDecodingContainer<Key>
    private let recovery: SettingsRecovery?

    init(_ decoder: Decoder, _ keys: Key.Type) throws {
        container = try decoder.container(keyedBy: keys)
        recovery = decoder.userInfo[SettingsRecovery.key] as? SettingsRecovery
    }

    func read<T: Decodable>(_ key: Key, _ type: T.Type = T.self, required: Bool = false,
                            ifInvalid: T? = nil) throws -> T? {
        do {
            if required { return try container.decode(type, forKey: key) }
            return try container.decodeIfPresent(type, forKey: key)
        } catch {
            guard let recovery else { throw error }
            recovery.needed = true
            return ifInvalid
        }
    }
}

// An invalid coordinate must not replace the other saved positions.
private struct StoredPlacement: Decodable {
    let placement: DisplayIndicatorPlacement?

    init(from decoder: Decoder) throws {
        do {
            placement = try DisplayIndicatorPlacement(from: decoder)
        } catch {
            guard let recovery = decoder.userInfo[SettingsRecovery.key] as? SettingsRecovery else { throw error }
            recovery.needed = true
            placement = nil
        }
    }
}

extension SourceColorPalette {
    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        let defaults = AppSettings.defaultGlobalSettings().colors
        korean = try fields.read(.korean, required: true) ?? defaults.korean
        english = try fields.read(.english, required: true) ?? defaults.english
        unknown = try fields.read(.unknown, required: true) ?? defaults.unknown
    }
}

struct GlobalIndicatorSettings: Codable, Equatable {
    var masterEnabled: Bool
    var showsMenuBarIcon: Bool
    var showsDockIndicator: Bool
    var alwaysShowsDockIndicator: Bool
    var alwaysShowToggleShortcut: KeyboardShortcut
    var dockIndicatorOriginX: Double
    var dockIndicatorOriginY: Double
    var dockIndicatorIdleSeconds: Double
    var placementMode: IndicatorPlacementMode
    var displayIndicators: [DisplayIndicatorPlacement]
    var style: IndicatorStyle
    var customImagePath: String?
    var size: Double
    var opacity: Double
    var colors: SourceColorPalette
    var compatibilityMode: OverlayCompatibilityMode

    private enum CodingKeys: String, CodingKey {
        case masterEnabled
        case showsMenuBarIcon
        case showsDockIndicator
        case alwaysShowsDockIndicator
        case alwaysShowToggleShortcut
        case dockIndicatorOriginX
        case dockIndicatorOriginY
        case dockIndicatorIdleSeconds
        case placementMode
        case displayIndicators
        case style
        case customImagePath
        case size
        case opacity
        case colors
        case compatibilityMode
    }

    init(
        masterEnabled: Bool,
        showsMenuBarIcon: Bool,
        showsDockIndicator: Bool,
        alwaysShowsDockIndicator: Bool,
        alwaysShowToggleShortcut: KeyboardShortcut,
        dockIndicatorOriginX: Double,
        dockIndicatorOriginY: Double,
        dockIndicatorIdleSeconds: Double,
        placementMode: IndicatorPlacementMode,
        displayIndicators: [DisplayIndicatorPlacement],
        style: IndicatorStyle,
        customImagePath: String?,
        size: Double,
        opacity: Double,
        colors: SourceColorPalette,
        compatibilityMode: OverlayCompatibilityMode
    ) {
        self.masterEnabled = masterEnabled
        self.showsMenuBarIcon = showsMenuBarIcon
        self.showsDockIndicator = showsDockIndicator
        self.alwaysShowsDockIndicator = alwaysShowsDockIndicator
        self.alwaysShowToggleShortcut = alwaysShowToggleShortcut
        self.dockIndicatorOriginX = dockIndicatorOriginX
        self.dockIndicatorOriginY = dockIndicatorOriginY
        self.dockIndicatorIdleSeconds = dockIndicatorIdleSeconds
        self.placementMode = placementMode
        self.displayIndicators = displayIndicators
        self.style = style
        self.customImagePath = customImagePath
        self.size = size
        self.opacity = opacity
        self.colors = colors
        self.compatibilityMode = compatibilityMode
    }

    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        let defaults = AppSettings.defaultGlobalSettings()
        masterEnabled = try fields.read(.masterEnabled, required: true) ?? false
        showsMenuBarIcon = try fields.read(.showsMenuBarIcon) ?? defaults.showsMenuBarIcon
        showsDockIndicator = try fields.read(.showsDockIndicator) ?? defaults.showsDockIndicator
        alwaysShowsDockIndicator = try fields.read(.alwaysShowsDockIndicator) ?? defaults.alwaysShowsDockIndicator
        alwaysShowToggleShortcut = try fields.read(.alwaysShowToggleShortcut) ?? defaults.alwaysShowToggleShortcut
        dockIndicatorOriginX = try fields.read(.dockIndicatorOriginX) ?? defaults.dockIndicatorOriginX
        dockIndicatorOriginY = try fields.read(.dockIndicatorOriginY) ?? defaults.dockIndicatorOriginY
        dockIndicatorIdleSeconds = try fields.read(.dockIndicatorIdleSeconds) ?? defaults.dockIndicatorIdleSeconds
        // The retired pointer mode and settings predating this field open in Fixed.
        let savedPlacement = try fields.read(.placementMode, String.self)
        placementMode = savedPlacement.flatMap(IndicatorPlacementMode.init(rawValue:)) ?? .fixed
        displayIndicators = try fields.read(.displayIndicators, [StoredPlacement].self)?.compactMap(\.placement)
            ?? [DisplayIndicatorPlacement(originX: dockIndicatorOriginX, originY: dockIndicatorOriginY)]
        style = try fields.read(.style, String.self)
            .flatMap(IndicatorStyle.init(rawValue:)) ?? .ring
        customImagePath = try fields.read(.customImagePath)
        size = try fields.read(.size, required: true) ?? defaults.size
        opacity = try fields.read(.opacity, required: true) ?? defaults.opacity
        colors = try fields.read(.colors, required: true) ?? defaults.colors
        compatibilityMode = try fields.read(.compatibilityMode, String.self)
            .flatMap(OverlayCompatibilityMode.init(rawValue:)) ?? .safe
    }
}

struct SourceIndicatorOverride: Codable, Equatable {
    var isOverrideEnabled: Bool
    var isEnabled: Bool?
    var style: IndicatorStyle?
    var customImagePath: String?
    var generatedBadge: GeneratedIndicatorBadgeSettings?
    var size: Double?
    var opacity: Double?
    var color: IndicatorColor?

    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        // Older versions kept dormant overrides. They must inherit the global
        // appearance when migrated to the independent per-language model.
        if try fields.read(.isOverrideEnabled, ifInvalid: false) == false {
            self.init()
            return
        }
        self.init(
            isOverrideEnabled: true,
            isEnabled: try fields.read(.isEnabled, ifInvalid: false),
            style: try fields.read(.style, String.self).flatMap(IndicatorStyle.init(rawValue:)),
            customImagePath: try fields.read(.customImagePath),
            generatedBadge: try fields.read(.generatedBadge),
            size: try fields.read(.size),
            opacity: try fields.read(.opacity),
            color: try fields.read(.color)
        )
    }

    init(
        isOverrideEnabled: Bool = false,
        isEnabled: Bool? = nil,
        style: IndicatorStyle? = nil,
        customImagePath: String? = nil,
        generatedBadge: GeneratedIndicatorBadgeSettings? = nil,
        size: Double? = nil,
        opacity: Double? = nil,
        color: IndicatorColor? = nil
    ) {
        self.isOverrideEnabled = isOverrideEnabled
        self.isEnabled = isEnabled
        self.style = style
        self.customImagePath = customImagePath
        self.generatedBadge = generatedBadge
        self.size = size
        self.opacity = opacity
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

extension PerSourceIndicatorOverrides {
    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        korean = try fields.read(.korean, required: true) ?? .init()
        english = try fields.read(.english, required: true) ?? .init()
        unknown = try fields.read(.unknown, required: true) ?? .init()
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
    let color: IndicatorColor
    let compatibilityMode: OverlayCompatibilityMode

    var shouldDisplay: Bool {
        masterEnabled && sourceEnabled && style != .none && opacity > 0
    }

    var debugSummary: String {
        "\(source.storageKey) enabled=\(shouldDisplay) style=\(style.rawValue) size=\(size) opacity=\(opacity)"
    }

    func replacingSize(_ newSize: Double) -> ResolvedIndicatorSettings {
        ResolvedIndicatorSettings(
            source: source,
            masterEnabled: masterEnabled,
            sourceEnabled: sourceEnabled,
            style: style,
            customImagePath: customImagePath,
            size: newSize,
            opacity: opacity,
            color: color,
            compatibilityMode: compatibilityMode
        )
    }
}

extension AppSettings {
    init(from decoder: Decoder) throws {
        let fields = try SettingsFields(decoder, CodingKeys.self)
        global = try fields.read(.global, required: true) ?? Self.defaultGlobalSettings()
        perSource = try fields.read(.perSource, required: true) ?? .init()
    }

    static func readStored(_ data: Data) -> (settings: AppSettings, recovered: Bool) {
        let decoder = JSONDecoder()
        let recovery = SettingsRecovery()
        decoder.userInfo[SettingsRecovery.key] = recovery
        guard let settings = try? decoder.decode(Self.self, from: data) else {
            return (makeDefaults(), true)
        }
        let normalized = settings.normalizedIndependentSources()
        let damaged = !IndicatorSizePolicy.isRepresentable(settings.global.size)
            || settings.global.opacity != normalized.global.opacity
            || InputSourceState.allCases.contains { source in
                let value = settings.perSource[source]
                return !IndicatorSizePolicy.isRepresentable(value.size ?? normalized.global.size)
                    || !(0...1).contains(value.opacity ?? normalized.global.opacity)
            }
        return (normalized, recovery.needed || damaged)
    }
}

struct AppSettings: Codable, Equatable {
    var global: GlobalIndicatorSettings
    var perSource: PerSourceIndicatorOverrides

    static func defaultGlobalSettings() -> GlobalIndicatorSettings {
        GlobalIndicatorSettings(
            masterEnabled: true,
            showsMenuBarIcon: true,
            showsDockIndicator: false,
            alwaysShowsDockIndicator: false,
            alwaysShowToggleShortcut: .defaultAlwaysShowToggle,
            dockIndicatorOriginX: 0,
            dockIndicatorOriginY: 0,
            dockIndicatorIdleSeconds: 5,
            placementMode: .fixed,
            displayIndicators: [DisplayIndicatorPlacement.defaultBottomLeft()],
            style: .ring,
            customImagePath: nil,
            size: 18,
            opacity: 1.0,
            colors: SourceColorPalette(
                korean: IndicatorColor(red: 1.0, green: 0.69, blue: 0.30, alpha: 1.0),
                english: IndicatorColor(red: 0.24, green: 0.79, blue: 1.0, alpha: 1.0),
                unknown: IndicatorColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1.0)
            ),
            compatibilityMode: .safe
        )
    }

    static func defaultSourceSettings(
        for source: InputSourceState,
        global: GlobalIndicatorSettings = AppSettings.defaultGlobalSettings()
    ) -> SourceIndicatorOverride {
        SourceIndicatorOverride(
            isOverrideEnabled: true,
            isEnabled: true,
            style: global.style,
            customImagePath: global.customImagePath,
            generatedBadge: nil,
            size: global.size,
            opacity: global.opacity,
            color: global.colors.color(for: source)
        )
    }

    static func makeDefaults() -> AppSettings {
        AppSettings(global: defaultGlobalSettings(), perSource: PerSourceIndicatorOverrides())
            .normalizedIndependentSources()
    }

    func resolvedIndicatorSettings(for source: InputSourceState) -> ResolvedIndicatorSettings {
        let sourceSettings = perSource[source]
        let seeded = Self.defaultSourceSettings(for: source, global: global)

        let sourceEnabled = sourceSettings.isEnabled ?? seeded.isEnabled ?? true
        let style = sourceSettings.style ?? seeded.style ?? global.style
        let customImagePath = Self.normalizedImagePath(sourceSettings.customImagePath ?? seeded.customImagePath)
        let size = resolvedSize(sourceSettings.size ?? seeded.size, globalValue: global.size, style: style)
        let opacity = resolvedOpacity(sourceSettings.opacity ?? seeded.opacity, globalValue: global.opacity)
        let color = sourceSettings.color ?? seeded.color ?? global.colors.color(for: source)

        return ResolvedIndicatorSettings(
            source: source,
            masterEnabled: global.masterEnabled,
            sourceEnabled: sourceEnabled,
            style: style,
            customImagePath: customImagePath,
            size: size,
            opacity: opacity,
            color: color,
            compatibilityMode: global.compatibilityMode
        )
    }

    func normalizedIndependentSources() -> AppSettings {
        var normalized = self
        normalized.global.compatibilityMode = .safe
        normalized.global.size = IndicatorSizePolicy.normalized(
            normalized.global.size,
            fallback: normalized.global.style.fallbackSize
        )
        normalized.global.opacity = min(max(normalized.global.opacity, 0), 1)
        if !normalized.global.alwaysShowToggleShortcut.isValid {
            normalized.global.alwaysShowToggleShortcut = .defaultAlwaysShowToggle
        } else {
            normalized.global.alwaysShowToggleShortcut = normalized.global.alwaysShowToggleShortcut.normalized()
        }
        normalized.global.dockIndicatorOriginX = normalizedDockIndicatorOrigin(normalized.global.dockIndicatorOriginX)
        normalized.global.dockIndicatorOriginY = normalizedDockIndicatorOrigin(normalized.global.dockIndicatorOriginY)
        normalized.global.dockIndicatorIdleSeconds = normalizedDockIndicatorIdleSeconds(normalized.global.dockIndicatorIdleSeconds)
        normalized.global.displayIndicators = normalizedDisplayIndicators(
            normalized.global.displayIndicators,
            legacyOriginX: normalized.global.dockIndicatorOriginX,
            legacyOriginY: normalized.global.dockIndicatorOriginY
        )

        for source in InputSourceState.allCases {
            let defaults = Self.defaultSourceSettings(for: source, global: normalized.global)
            var sourceSettings = normalized.perSource[source]

            sourceSettings.isOverrideEnabled = true
            sourceSettings.isEnabled = sourceSettings.isEnabled ?? defaults.isEnabled
            sourceSettings.style = sourceSettings.style ?? defaults.style
            sourceSettings.customImagePath = Self.normalizedImagePath(sourceSettings.customImagePath ?? defaults.customImagePath)
            sourceSettings.generatedBadge = sourceSettings.generatedBadge?.normalized(for: source)
            sourceSettings.size = resolvedSize(
                sourceSettings.size, globalValue: normalized.global.size,
                style: sourceSettings.style ?? normalized.global.style
            )
            sourceSettings.opacity = resolvedOpacity(sourceSettings.opacity, globalValue: normalized.global.opacity)
            sourceSettings.color = sourceSettings.color ?? defaults.color

            normalized.perSource[source] = sourceSettings
        }

        return normalized
    }

    private func resolvedSize(_ overrideValue: Double?, globalValue: Double, style: IndicatorStyle) -> Double {
        let candidate = overrideValue ?? globalValue
        return IndicatorSizePolicy.normalized(candidate, fallback: style.fallbackSize)
    }

    private func resolvedOpacity(_ overrideValue: Double?, globalValue: Double) -> Double {
        let candidate = overrideValue ?? globalValue
        return min(max(candidate, 0), 1)
    }

    private func normalizedDockIndicatorOrigin(_ value: Double) -> Double {
        min(max(value, 0), 10_000)
    }

    private func normalizedDockIndicatorIdleSeconds(_ value: Double) -> Double {
        min(max(value, 0), 300)
    }

    private func normalizedDisplayIndicators(
        _ indicators: [DisplayIndicatorPlacement],
        legacyOriginX: Double,
        legacyOriginY: Double
    ) -> [DisplayIndicatorPlacement] {
        let sourceIndicators = indicators.isEmpty
            ? [DisplayIndicatorPlacement(originX: legacyOriginX, originY: legacyOriginY)]
            : indicators

        var seen = Set<String>()
        return sourceIndicators.map { indicator in
            var id = indicator.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty || !seen.insert(id).inserted {
                id = UUID().uuidString
                seen.insert(id)
            }
            return DisplayIndicatorPlacement(
                id: id,
                originX: indicator.originX < 0 ? indicator.originX : normalizedDockIndicatorOrigin(indicator.originX),
                originY: indicator.originY < 0 ? indicator.originY : normalizedDockIndicatorOrigin(indicator.originY),
                referenceScreenWidth: normalizedReferenceScreenLength(indicator.referenceScreenWidth),
                referenceScreenHeight: normalizedReferenceScreenLength(indicator.referenceScreenHeight),
                edgeAnchor: indicator.edgeAnchor
            )
        }
    }

    private func normalizedReferenceScreenLength(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return min(value, 100_000)
    }

    private static func normalizedImagePath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}
