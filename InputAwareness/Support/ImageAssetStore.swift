import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

struct UploadedPNGAsset: Equatable {
    let displayName: String
    let path: String

    var url: URL {
        URL(fileURLWithPath: path)
    }
}

enum ImageAssetStoreError: LocalizedError {
    case unsupportedType
    case invalidPNG
    case transparentPNG
    case importFailed
    case badgeRenderFailed
    case badgeWriteFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedType:
            return "PNG 파일만 업로드할 수 있어."
        case .invalidPNG:
            return "PNG 파일을 읽을 수 없어. 파일이 손상되지 않았는지 확인해 줘."
        case .transparentPNG:
            return "이미지가 완전히 투명해. 보이는 부분이 있는 이미지를 선택해 줘."
        case .importFailed:
            return "PNG를 앱 보관함으로 복사하지 못했어."
        case .badgeRenderFailed:
            return "편집한 indicator 이미지를 만들지 못했어."
        case .badgeWriteFailed:
            return "편집한 indicator 이미지를 앱 보관함에 저장하지 못했어."
        }
    }
}

/// The crop can retain its entire backing bitmap. Charge the original bitmap to the cache.
struct IndicatorPNG {
    let image: CGImage
    let byteCount: Int

    init(data: Data) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard Self.hasIntactChunks(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw ImageAssetStoreError.invalidPNG
        }

        let width = decoded.width, height = decoded.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw ImageAssetStoreError.invalidPNG
        }
        context.setBlendMode(.copy)
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            let row = pixels.advanced(by: y * context.bytesPerRow)
            var first = 0
            while first < width && row[first * 4 + 3] == 0 { first += 1 }
            guard first < width else { continue }
            var last = width - 1
            while last > first && row[last * 4 + 3] == 0 { last -= 1 }
            left = min(left, first)
            right = max(right, last)
            top = min(top, y)
            bottom = y
        }
        guard right >= left else { throw ImageAssetStoreError.transparentPNG }
        let crop = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        guard let image = context.makeImage()?.cropping(to: crop) else { throw ImageAssetStoreError.invalidPNG }
        self.image = image
        byteCount = context.bytesPerRow * height
    }

    // ImageIO can still produce a thumbnail for a truncated or checksum-damaged PNG.
    private static func hasIntactChunks(_ data: Data) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return false }
            func word(_ index: Int) -> UInt32 {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }
            var offset = 8
            while bytes.count - offset >= 12 {
                let length = Int(word(offset))
                guard length <= 0x7fff_ffff, length <= bytes.count - offset - 12 else { return false }
                let chunk = bytes.baseAddress!.advanced(by: offset + 4).assumingMemoryBound(to: UInt8.self)
                guard crc32(0, chunk, UInt32(length + 4)) == word(offset + 8 + length) else { return false }
                if word(offset + 4) == 0x49454e44 { return length == 0 } // IEND
                offset += length + 12
            }
            return false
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

    init(fileManager: FileManager = .default, assetDirectoryURL: URL? = nil) {
        self.fileManager = fileManager
        if let assetDirectoryURL {
            self.assetDirectoryURL = assetDirectoryURL.standardizedFileURL
            return
        }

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
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls
            .compactMap { url -> (url: URL, modified: Date)? in
                guard url.pathExtension.lowercased() == "png",
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true else { return nil }
                return (url, values.contentModificationDate ?? .distantPast)
            }
            .sorted { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                return lhs.url.lastPathComponent.localizedCaseInsensitiveCompare(rhs.url.lastPathComponent) == .orderedAscending
            }
            .map { entry in
                UploadedPNGAsset(displayName: entry.url.deletingPathExtension().lastPathComponent, path: entry.url.path)
            }
    }

    func importPNG(from sourceURL: URL) throws -> UploadedPNGAsset {
        ensureAssetDirectory()

        guard sourceURL.pathExtension.lowercased() == "png" else {
            throw ImageAssetStoreError.unsupportedType
        }

        let standardizedSource = sourceURL.standardizedFileURL
        guard let data = try? Data(contentsOf: standardizedSource) else { throw ImageAssetStoreError.importFailed }
        _ = try IndicatorPNG(data: data)
        if standardizedSource.deletingLastPathComponent().path == assetDirectoryURL.standardizedFileURL.path {
            return UploadedPNGAsset(
                displayName: standardizedSource.deletingPathExtension().lastPathComponent,
                path: assetDirectoryURL.appendingPathComponent(standardizedSource.lastPathComponent).path
            )
        }

        let destinationURL = uniqueDestinationURL(
            baseName: sanitizedBaseName(sourceURL.deletingPathExtension().lastPathComponent)
        )

        do {
            try data.write(to: destinationURL, options: .withoutOverwriting)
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
        _ = try IndicatorPNG(data: data)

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

        let text = badge.text.components(separatedBy: .newlines).joined(separator: " ") as NSString
        let textRect = BadgeTemplate.badgeFrame.insetBy(
            dx: BadgeTemplate.textHorizontalInset,
            dy: BadgeTemplate.textVerticalInset
        )
        let font = fittedFont(for: text as String, badge: badge, in: textRect.size)
        if text.size(withAttributes: [.font: font]).width > textRect.width {
            drawLongLabel(text as String, badge: badge, font: font, in: textRect)
            return
        }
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

    private static func drawLongLabel(_ text: String, badge: GeneratedIndicatorBadgeSettings, font: NSFont, in rect: CGRect) {
        // Keep the 71 × 58 badge. Split only at a grapheme boundary and draw each
        // line at its natural width so AppKit cannot truncate or wrap its last glyph.
        let split = text.index(text.startIndex, offsetBy: (text.count + 1) / 2)
        let lines = [String(text[..<split]), String(text[split...])].filter { !$0.isEmpty }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: badge.textColor.nsColor]
        let sizes = lines.map { ($0 as NSString).size(withAttributes: attributes) }
        let width = max(1, sizes.map(\.width).max() ?? 0)
        let height = max(1, sizes.map(\.height).max() ?? 0)
        let totalHeight = height * CGFloat(lines.count)
        let scale = min(1, rect.width / width, rect.height / totalHeight)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: rect.midX, yBy: rect.midY)
        transform.scale(by: scale)
        transform.concat()
        for (index, line) in lines.enumerated() {
            let y = totalHeight / 2 - CGFloat(index + 1) * height
            (line as NSString).draw(at: CGPoint(x: -sizes[index].width / 2, y: y), withAttributes: attributes)
        }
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

}
