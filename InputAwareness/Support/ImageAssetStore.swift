import AppKit
import CryptoKit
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

    var recipeURL: URL { url.appendingPathExtension("json") }
    var isBadge: Bool { url.lastPathComponent.hasPrefix("editable-badge-") }
}

// A distinct filename prefix prevents missing metadata from making a new
// badge look like a legacy file whose text can be recovered from its name.
private struct LinkedBadgeRecipe: Codable {
    static let prefix = "editable-badge-v2-"
    let badge: GeneratedIndicatorBadgeSettings
    let pngByteCount: Int
    let sha256: Data

    init(badge: GeneratedIndicatorBadgeSettings, png: Data) throws {
        self.badge = badge
        pngByteCount = png.count
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: png)
        hash.update(data: try encoder.encode(badge))
        sha256 = Data(hash.finalize())
    }
}

// The editor retains only the last result for its current selection. Changes
// to either file invalidate it, even if a replacement keeps the original mtime.
struct BadgeRecipeSnapshot {
    fileprivate typealias Stamp = IndicatorImageCache.Stamp
    let path: String
    let badge: GeneratedIndicatorBadgeSettings?
    private let pngStamp: Stamp?
    private let recipeStamp: Stamp?

    var isCurrent: Bool {
        pngStamp == Stamp(path) && recipeStamp == Stamp(path + ".json")
    }

    fileprivate init(path: String, badge: GeneratedIndicatorBadgeSettings, pngStamp: Stamp, recipeStamp: Stamp) {
        self.path = path
        self.badge = badge
        self.pngStamp = pngStamp
        self.recipeStamp = recipeStamp
    }

    init?(asset: UploadedPNGAsset, fallback: GeneratedIndicatorBadgeSettings?) {
        guard asset.isBadge else { return nil }
        path = asset.path
        pngStamp = Stamp(asset.path)
        recipeStamp = Stamp(asset.recipeURL.path)
        let json = Self.read(asset.recipeURL, matching: recipeStamp)
        if asset.url.lastPathComponent.hasPrefix(LinkedBadgeRecipe.prefix) {
            if let json, let linked = try? JSONDecoder().decode(LinkedBadgeRecipe.self, from: json),
               let pngStamp, pngStamp.size == linked.pngByteCount,
               let png = Self.read(asset.url, matching: pngStamp),
               let verified = try? LinkedBadgeRecipe(badge: linked.badge, png: png),
               linked.sha256 == verified.sha256 {
                badge = linked.badge
            } else {
                badge = nil
            }
            return
        }

        // Older apps wrote the settings directly, or just a text slug. Only
        // reuse the saved colors when that slug still identifies this badge.
        let parts = asset.url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 4)
        guard parts.count == 5, InputSourceState(rawValue: String(parts[2])) != nil,
              Int(parts[3]) != nil else { return nil }
        if let json, let legacy = try? JSONDecoder().decode(GeneratedIndicatorBadgeSettings.self, from: json),
           !legacy.text.isEmpty {
            badge = legacy
            return
        }
        let text = String(parts[4])
        if let fallback {
            let slug = fallback.text.replacingOccurrences(of: "/", with: "-")
            if text == slug || (text.hasPrefix(slug + "-") && Int(text.dropFirst(slug.count + 1)) != nil) {
                badge = fallback
                return
            }
        }
        badge = GeneratedIndicatorBadgeSettings(text: text)
    }

    // A generated badge is 71 x 58. Never read a large external replacement
    // just to decide whether its editing information is still usable.
    private static func read(_ url: URL, matching stamp: Stamp?) -> Data? {
        guard let stamp, stamp.size > 0, stamp.size <= 256 * 1024,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard Stamp(descriptor: file.fileDescriptor) == stamp,
              let data = try? file.read(upToCount: Int(stamp.size)), data.count == stamp.size else { return nil }
        return data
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

/// Shared by background imports and the main-thread views. The lock only
/// protects the bounded recency list. No file read or decode runs under it.
final class IndicatorImageCache {
    static let shared = IndicatorImageCache()

    fileprivate struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: time_t
        let modifiedNanoseconds: Int
        let changedSeconds: time_t
        let changedNanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.init(info)
        }

        init?(descriptor: Int32) {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return nil }
            self.init(info)
        }

        private init?(_ info: stat) {
            guard info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }

        // A rename may update ctime. It must not change the file's contents.
        func hasSamePayload(as other: Stamp) -> Bool {
            device == other.device && inode == other.inode && size == other.size &&
                modifiedSeconds == other.modifiedSeconds && modifiedNanoseconds == other.modifiedNanoseconds
        }
    }

    private struct Entry {
        let path: String
        let stamp: Stamp
        let png: IndicatorPNG?
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [Entry] = []
    private var bytes = 0

    init(byteLimit: Int = 32 * 1024 * 1024, countLimit: Int = 12) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    private func lookup(_ path: String, stamp: Stamp?) -> Entry? {
        lock.withLock {
            guard let index = entries.lastIndex(where: { $0.path == path }) else { return nil }
            let old = entries.remove(at: index)
            guard old.stamp == stamp else {
                bytes -= old.png?.byteCount ?? 0
                return nil
            }
            entries.append(old)
            return old
        }
    }

    func cachedImage(at path: String) -> CGImage? {
        lookup(path, stamp: Stamp(path))?.png?.image
    }

    func image(at path: String) -> CGImage? {
        let stamp = Stamp(path)
        if let entry = lookup(path, stamp: stamp) { return entry.png?.image }
        guard let stamp, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let png = try? IndicatorPNG(data: data)
        guard Stamp(path) == stamp else { return nil }
        remember(png, at: path, stamp: stamp)
        return png?.image
    }

    fileprivate func remember(_ png: IndicatorPNG?, at path: String, stamp: Stamp) {
        let cost = png?.byteCount ?? 0
        guard cost <= byteLimit, countLimit > 0 else { return }
        lock.withLock {
            if let index = entries.lastIndex(where: { $0.path == path }) {
                bytes -= entries.remove(at: index).png?.byteCount ?? 0
            }
            while entries.count >= countLimit || bytes + cost > byteLimit {
                bytes -= entries.removeFirst().png?.byteCount ?? 0
            }
            entries.append(Entry(path: path, stamp: stamp, png: png))
            bytes += cost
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

        let source = sourceURL.standardizedFileURL
        let inLibrary = source.deletingLastPathComponent().path == assetDirectoryURL.standardizedFileURL.path
        let local = assetDirectoryURL.appendingPathComponent(source.lastPathComponent)
        if inLibrary, IndicatorImageCache.shared.cachedImage(at: local.path) != nil { return asset(at: local) }

        guard let stamp = IndicatorImageCache.Stamp(source.path), let data = try? Data(contentsOf: source) else {
            throw ImageAssetStoreError.importFailed
        }
        let decoded = try IndicatorPNG(data: data)
        guard IndicatorImageCache.Stamp(source.path) == stamp else { throw ImageAssetStoreError.importFailed }
        if inLibrary {
            IndicatorImageCache.shared.remember(decoded, at: local.path, stamp: stamp)
            return asset(at: local)
        }
        do {
            return try publish(data, decoded: decoded, name: sourceURL.deletingPathExtension().lastPathComponent).asset
        } catch {
            throw ImageAssetStoreError.importFailed
        }
    }

    func makeBadgePreview(_ badge: GeneratedIndicatorBadgeSettings, source: InputSourceState) -> NSImage {
        Self.renderBadgeImage(badge.normalized(for: source))
    }

    func generateBadgePNG(_ badge: GeneratedIndicatorBadgeSettings, source: InputSourceState) throws -> UploadedPNGAsset {
        try generateBadgeWithRecipe(badge, source: source).asset
    }

    func generateBadgeWithRecipe(
        _ badge: GeneratedIndicatorBadgeSettings, source: InputSourceState
    ) throws -> (asset: UploadedPNGAsset, recipe: BadgeRecipeSnapshot?) {
        ensureAssetDirectory()

        let normalizedBadge = badge.normalized(for: source)
        guard let data = Self.pngData(for: normalizedBadge) else {
            throw ImageAssetStoreError.badgeRenderFailed
        }
        let decoded = try IndicatorPNG(data: data)

        let textSlug = sanitizedBaseName(normalizedBadge.text)
        let timestamp = Int(Date().timeIntervalSince1970)
        do {
            let recipe = try LinkedBadgeRecipe(badge: normalizedBadge, png: data)
            let name = "\(LinkedBadgeRecipe.prefix)\(source.storageKey)-\(timestamp)-\(textSlug)"
            return try publish(data, decoded: decoded, name: name, recipe: recipe)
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

    private func asset(at url: URL) -> UploadedPNGAsset {
        UploadedPNGAsset(displayName: url.deletingPathExtension().lastPathComponent, path: url.path)
    }

    private func publish(
        _ data: Data, decoded: IndicatorPNG, name: String, recipe: LinkedBadgeRecipe? = nil
    ) throws -> (asset: UploadedPNGAsset, recipe: BadgeRecipeSnapshot?) {
        // Publish only a complete file, without overwriting concurrent imports
        // or reusing a deleted badge's orphaned editing recipe.
        let staging = assetDirectoryURL.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: staging, options: .withoutOverwriting)
        var published = false
        defer { if !published { try? fileManager.removeItem(at: staging) } }
        let stagedRecipe = staging.appendingPathExtension("json")
        if let recipe {
            try JSONEncoder().encode(recipe).write(to: stagedRecipe, options: .withoutOverwriting)
        }
        var recipePending = recipe != nil
        defer { if recipePending { try? fileManager.removeItem(at: stagedRecipe) } }
        let initialRecipe = recipePending ? IndicatorImageCache.Stamp(stagedRecipe.path) : nil
        let handle = try FileHandle(forReadingFrom: staging)
        defer { try? handle.close() }
        let initial = IndicatorImageCache.Stamp(descriptor: handle.fileDescriptor)
        let base = sanitizedBaseName(name)
        var suffix = 1
        while true {
            let stem = suffix == 1 ? base : "\(base)-\(suffix)"
            let destination = assetDirectoryURL.appendingPathComponent(stem).appendingPathExtension("png")
            suffix += 1
            let recipeURL = destination.appendingPathExtension("json")
            if fileManager.fileExists(atPath: recipeURL.path) { continue }
            if renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
                if errno == EEXIST { continue }
                throw ImageAssetStoreError.importFailed
            }
            published = true
            if recipePending {
                guard renamex_np(stagedRecipe.path, recipeURL.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw ImageAssetStoreError.badgeWriteFailed
                }
                recipePending = false
            }
            // A concurrent replacement at the destination must never give our
            // decoded pixels the replacement's file identity.
            var savedRecipe: BadgeRecipeSnapshot?
            if let initial, let stamp = IndicatorImageCache.Stamp(descriptor: handle.fileDescriptor),
               stamp.hasSamePayload(as: initial),
               stamp == IndicatorImageCache.Stamp(destination.path) {
                IndicatorImageCache.shared.remember(decoded, at: destination.path, stamp: stamp)
                // The editor can reuse its draft only while both just-published files are unchanged.
                if let recipe, let initialRecipe, let finalRecipe = IndicatorImageCache.Stamp(recipeURL.path),
                   finalRecipe.hasSamePayload(as: initialRecipe) {
                    savedRecipe = BadgeRecipeSnapshot(path: destination.path, badge: recipe.badge,
                                                      pngStamp: stamp, recipeStamp: finalRecipe)
                }
            }
            return (asset(at: destination), savedRecipe)
        }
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
