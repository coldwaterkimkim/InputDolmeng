import AppKit
import Foundation

struct UploadedPNGAsset: Equatable {
    let displayName: String
    let path: String

    var url: URL {
        URL(fileURLWithPath: path)
    }
}

enum ImageAssetStoreError: LocalizedError {
    case unsupportedType
    case importFailed
    case badgeRenderFailed
    case badgeWriteFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedType:
            return "PNG 파일만 업로드할 수 있어."
        case .importFailed:
            return "PNG를 앱 보관함으로 복사하지 못했어."
        case .badgeRenderFailed:
            return "편집한 indicator 이미지를 만들지 못했어."
        case .badgeWriteFailed:
            return "편집한 indicator 이미지를 앱 보관함에 저장하지 못했어."
        }
    }
}

final class ImageAssetStore {
    private enum BadgeTemplate {
        static let pixelWidth = 71
        static let pixelHeight = 58
        static let badgeFrame = NSRect(x: 0, y: 2, width: 71, height: 55)
        static let textHorizontalInset: CGFloat = 6
        static let textVerticalInset: CGFloat = 7
        static let textBaselineOffset: CGFloat = -3
        static let maximumFontSize: CGFloat = 46
        static let minimumFontSize: CGFloat = 13
    }

    static let shared = ImageAssetStore()

    private let fileManager: FileManager
    private let assetDirectoryURL: URL

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager

        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        self.assetDirectoryURL = appSupport
            .appendingPathComponent("InputAwareness", isDirectory: true)
            .appendingPathComponent("UploadedPNGs", isDirectory: true)
    }

    func listAssets() -> [UploadedPNGAsset] {
        ensureAssetDirectory()

        guard let urls = try? fileManager.contentsOfDirectory(
            at: assetDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let pngURLs = urls.filter {
            $0.pathExtension.lowercased() == "png" && fileManager.fileExists(atPath: $0.path)
        }

        return pngURLs
            .sorted(by: compareAssets(_:_:))
            .map { url in
                UploadedPNGAsset(
                    displayName: url.deletingPathExtension().lastPathComponent,
                    path: url.path
                )
            }
    }

    func importPNG(from sourceURL: URL) throws -> UploadedPNGAsset {
        ensureAssetDirectory()

        guard sourceURL.pathExtension.lowercased() == "png" else {
            throw ImageAssetStoreError.unsupportedType
        }

        let standardizedSource = sourceURL.standardizedFileURL
        if standardizedSource.deletingLastPathComponent() == assetDirectoryURL {
            return UploadedPNGAsset(
                displayName: standardizedSource.deletingPathExtension().lastPathComponent,
                path: standardizedSource.path
            )
        }

        let destinationURL = uniqueDestinationURL(
            baseName: sanitizedBaseName(sourceURL.deletingPathExtension().lastPathComponent)
        )

        do {
            try fileManager.copyItem(at: standardizedSource, to: destinationURL)
            return UploadedPNGAsset(
                displayName: destinationURL.deletingPathExtension().lastPathComponent,
                path: destinationURL.path
            )
        } catch {
            throw ImageAssetStoreError.importFailed
        }
    }

    func makeBadgePreview(_ badge: GeneratedIndicatorBadgeSettings, source: InputSourceState) -> NSImage {
        Self.renderBadgeImage(badge.normalized(for: source))
    }

    func generateBadgePNG(_ badge: GeneratedIndicatorBadgeSettings, source: InputSourceState) throws -> UploadedPNGAsset {
        ensureAssetDirectory()

        let normalizedBadge = badge.normalized(for: source)
        guard let data = Self.pngData(for: normalizedBadge) else {
            throw ImageAssetStoreError.badgeRenderFailed
        }

        let textSlug = sanitizedBaseName(normalizedBadge.text)
        let timestamp = Int(Date().timeIntervalSince1970)
        let destinationURL = uniqueDestinationURL(
            baseName: "editable-badge-\(source.storageKey)-\(timestamp)-\(textSlug)"
        )

        do {
            try data.write(to: destinationURL, options: [.atomic])
            return UploadedPNGAsset(
                displayName: destinationURL.deletingPathExtension().lastPathComponent,
                path: destinationURL.path
            )
        } catch {
            throw ImageAssetStoreError.badgeWriteFailed
        }
    }

    func containsImportedAsset(path: String?) -> Bool {
        guard
            let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
            !path.isEmpty
        else {
            return false
        }

        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardizedPath.hasPrefix(assetDirectoryURL.standardizedFileURL.path + "/")
    }

    private func ensureAssetDirectory() {
        try? fileManager.createDirectory(at: assetDirectoryURL, withIntermediateDirectories: true)
    }

    private func uniqueDestinationURL(baseName: String) -> URL {
        var candidate = assetDirectoryURL.appendingPathComponent(baseName).appendingPathExtension("png")
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path) {
            candidate = assetDirectoryURL
                .appendingPathComponent("\(baseName)-\(suffix)")
                .appendingPathExtension("png")
            suffix += 1
        }

        return candidate
    }

    private func sanitizedBaseName(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        return cleaned.isEmpty ? "image" : cleaned
    }

    private static func renderBadgeImage(_ badge: GeneratedIndicatorBadgeSettings) -> NSImage {
        let canvasSize = NSSize(width: BadgeTemplate.pixelWidth, height: BadgeTemplate.pixelHeight)
        let image = NSImage(size: canvasSize)
        image.lockFocus()
        defer { image.unlockFocus() }

        drawBadge(badge, in: NSRect(origin: .zero, size: canvasSize))

        return image
    }

    private static func drawBadge(_ badge: GeneratedIndicatorBadgeSettings, in canvasRect: NSRect) {
        NSColor.clear.setFill()
        NSBezierPath(rect: canvasRect).fill()

        let strokeWidth = CGFloat(badge.strokeWidth)
        let roundedRect = BadgeTemplate.badgeFrame.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        let cornerRadius = CGFloat(badge.cornerRadius)
        let path = NSBezierPath(roundedRect: roundedRect, xRadius: cornerRadius, yRadius: cornerRadius)
        path.lineWidth = strokeWidth
        badge.backgroundColor.nsColor.setFill()
        path.fill()
        if strokeWidth > 0 {
            badge.textColor.nsColor.setStroke()
            path.stroke()
        }

        let text = badge.text as NSString
        let textRect = BadgeTemplate.badgeFrame.insetBy(
            dx: BadgeTemplate.textHorizontalInset,
            dy: BadgeTemplate.textVerticalInset
        )
        let font = fittedFont(for: badge.text, badge: badge, in: textRect.size)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: badge.textColor.nsColor,
            .paragraphStyle: paragraphStyle,
        ]
        let measuredSize = text.size(withAttributes: attributes)
        let drawRect = NSRect(
            x: textRect.minX,
            y: BadgeTemplate.badgeFrame.midY - (measuredSize.height / 2) + BadgeTemplate.textBaselineOffset,
            width: textRect.width,
            height: measuredSize.height + 3
        )
        text.draw(in: drawRect, withAttributes: attributes)
    }

    private static func pngData(for badge: GeneratedIndicatorBadgeSettings) -> Data? {
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: BadgeTemplate.pixelWidth,
            pixelsHigh: BadgeTemplate.pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        let canvasSize = NSSize(width: BadgeTemplate.pixelWidth, height: BadgeTemplate.pixelHeight)
        representation.size = canvasSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        drawBadge(badge, in: NSRect(origin: .zero, size: canvasSize))
        NSGraphicsContext.restoreGraphicsState()

        return representation.representation(using: .png, properties: [:])
    }

    private static func fittedFont(for text: String, badge: GeneratedIndicatorBadgeSettings, in size: NSSize) -> NSFont {
        let nsText = text as NSString
        let minimumSize = BadgeTemplate.minimumFontSize
        var candidateSize = BadgeTemplate.maximumFontSize

        while candidateSize >= minimumSize {
            let font = badgeFont(for: badge, size: candidateSize)
            let measuredSize = nsText.size(withAttributes: [.font: font])
            if measuredSize.width <= size.width && measuredSize.height <= size.height {
                return font
            }
            candidateSize -= 1
        }

        return badgeFont(for: badge, size: minimumSize)
    }

    private static func badgeFont(for badge: GeneratedIndicatorBadgeSettings, size: CGFloat) -> NSFont {
        let weight = NSFont.Weight(CGFloat(badge.textWeight))

        guard
            let familyName = badge.fontName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !familyName.isEmpty,
            familyName != "System"
        else {
            return NSFont.systemFont(ofSize: size, weight: weight)
        }

        let fontManagerWeight = min(max(Int((5 + (badge.textWeight * 5)).rounded()), 1), 15)
        return NSFontManager.shared.font(
            withFamily: familyName,
            traits: [],
            weight: fontManagerWeight,
            size: size
        ) ?? NSFont(name: familyName, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    private func compareAssets(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast

        if lhsDate == rhsDate {
            return lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
        }

        return lhsDate > rhsDate
    }
}
