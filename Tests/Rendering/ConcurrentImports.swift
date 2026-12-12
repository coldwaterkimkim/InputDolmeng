import AppKit

private final class ImportResults {
    private let lock = NSLock()
    private var fetched: [URL] = []
    var urls: [URL] { lock.withLock { fetched } }
    func record(_ url: URL) { lock.withLock { fetched.append(url) } }
}

func verifyConcurrentImports(in root: URL) throws {
    let directory = root.appendingPathComponent("parallel", isDirectory: true)
    let store = ImageAssetStore(assetDirectoryURL: directory)
    let source = root.appendingPathComponent("same.png")
    let data = png(96, 64, fill: CGRect(x: 0, y: 0, width: 60, height: 40))
    try data.write(to: source)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let orphan = directory.appendingPathComponent("same.png.json")
    let metadata = Data("existing recipe".utf8)
    try metadata.write(to: orphan)
    let results = ImportResults()
    let finished = DispatchGroup()
    DispatchQueue.global(qos: .userInitiated).async(group: finished) {
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if let asset = try? store.importPNG(from: source) { results.record(asset.url) }
        }
    }
    waitFor("parallel imports") { finished.wait(timeout: .now()) == .success }
    let urls = results.urls
    check(Set(urls).count == 32 && store.listAssets().count == 32, "unique names for all simultaneous imports")
    check(try urls.allSatisfy { try Data(contentsOf: $0) == data }, "all published images are complete")
    check(!urls.contains(orphan.deletingPathExtension()), "orphan editing data never attaches to a new image")
    check(try Data(contentsOf: orphan) == metadata, "orphan editing data preserved")
    check(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 33, "temporary files cleaned up")

    let imported = try store.importPNG(from: source)
    let cached = IndicatorImageCache.shared.cachedImage(at: imported.path)
    check(cached != nil && IndicatorImageCache.shared.image(at: imported.path) === cached, "reuse verified pixels on first draw")
    let modified = try imported.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    try png(96, 64, fill: CGRect(x: 0, y: 0, width: 30, height: 60)).write(to: imported.url, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: imported.path)
    check(IndicatorImageCache.shared.cachedImage(at: imported.path) == nil, "replacement cannot borrow a validated image")
    check(IndicatorImageCache.shared.image(at: imported.path)?.width == 30, "replacement decoded")
    let badge = try store.generateBadgePNG(.defaultForSource(.korean), source: .korean)
    check(IndicatorImageCache.shared.cachedImage(at: badge.path) != nil, "reuse generated pixels too")
}
