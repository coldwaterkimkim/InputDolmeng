import AppKit

// The test process never launches NSApplication, creates windows or reads real settings.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let library = root.appendingPathComponent("assets", isDirectory: true)
let store = ImageAssetStore(assetDirectoryURL: library)

func check(_ condition: Bool, _ description: String, line: Int = #line) {
    guard condition else {
        fputs("Rendering line \(line) failed: \(description)\n", stderr)
        exit(1)
    }
}

func png(_ width: Int, _ height: Int, fill: CGRect? = nil, red: CGFloat = 0.7) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if let fill {
        context.setFillColor(red: red, green: 0.2, blue: 0.1, alpha: 1)
        context.fill(fill)
    }
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

func rejected(_ expected: ImageAssetStoreError, action: () throws -> Void) throws {
    let before = store.listAssets()
    do {
        try action()
        check(false, "expected rejection \(expected)")
    } catch let error as ImageAssetStoreError {
        check(error == expected, "expected \(expected), got \(error)")
    }
    check(store.listAssets() == before, "rejection must not add or replace an asset")
}

func pixels(_ image: CGImage) -> Data {
    let bytesPerRow = image.width * 4
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: context.data!, count: bytesPerRow * image.height)
}

func label(_ text: String, source: InputSourceState) throws -> Data {
    let badge = GeneratedIndicatorBadgeSettings(text: text)
    let asset = try store.generateBadgePNG(badge, source: source)
    let bitmap = NSBitmapImageRep(data: try Data(contentsOf: asset.url))!
    check(bitmap.pixelsWide == 71 && bitmap.pixelsHigh == 58, "preserve the existing badge dimensions")
    return pixels(bitmap.cgImage!)
}

func settings(_ path: String, _ source: InputSourceState = .korean) -> ResolvedIndicatorSettings {
    var app = AppSettings.makeDefaults()
    app.perSource[source].customImagePath = path
    app.perSource[source].size = 29
    app.perSource[source].style = .customImage
    return app.resolvedIndicatorSettings(for: source)
}

func imageLayer(_ view: HaloView) -> CALayer { view.layer!.sublayers!.last! }

func waitFor(_ description: String, until test: () -> Bool) {
    let limit = ProcessInfo.processInfo.systemUptime + 2
    while !test() && ProcessInfo.processInfo.systemUptime < limit {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    check(test(), description)
}

let wide = png(90, 70, fill: CGRect(x: 8, y: 39, width: 60, height: 20))
let tall = png(90, 70, fill: CGRect(x: 3, y: 6, width: 20, height: 60))
let blank = png(90, 70)
let inbox = root.appendingPathComponent("input.PNG")
var corrupt = wide
corrupt[corrupt.count / 2] ^= 1
for bad in [Data("not an image".utf8), wide.dropLast(1), wide.dropLast(12), corrupt] {
    try bad.write(to: inbox)
    try rejected(.invalidPNG) { _ = try store.importPNG(from: inbox) }
}
try blank.write(to: inbox)
try rejected(.transparentPNG) { _ = try store.importPNG(from: inbox) }
let clear = IndicatorColor(red: 0, green: 0, blue: 0, alpha: 0)
try rejected(.transparentPNG) {
    _ = try store.generateBadgePNG(.init(text: "A", backgroundColor: clear, textColor: clear), source: .english)
}
try wide.write(to: inbox)
let imported = try store.importPNG(from: inbox)
check(try Data(contentsOf: imported.url) == wide, "preserve original PNG bytes")
check(try store.importPNG(from: imported.url) == imported, "don't duplicate an asset inside the library")
let cropped = try IndicatorPNG(data: wide)
check(cropped.image.width == 60 && cropped.image.height == 20, "crop asymmetric padding")
check(pixels(cropped.image).enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 255 }, "crop the correct rows")
let singlePixel = try IndicatorPNG(data: png(32, 32, fill: CGRect(x: 31, y: 0, width: 1, height: 1)))
check(singlePixel.image.width == 1 && singlePixel.image.height == 1, "last non-transparent pixel")
let large = try IndicatorPNG(data: png(4096, 256, fill: CGRect(x: 0, y: 0, width: 4096, height: 256)))
check(large.image.width <= 2048 && large.image.width == 16 * large.image.height, "bounded full-image decode")

for (prefix, lastA, lastB, source) in [("가나다라마바사아자차카", "타", "파", InputSourceState.korean),
                                       ("ABCDEFGHIJK", "L", "Z", .english)] {
    let a = try label(prefix + lastA, source: source)
    let b = try label(prefix + lastB, source: source)
    check(a != b, "twelfth glyph must change rendered pixels in \(source)")
    check(a == (try label(prefix + lastA, source: source)), "same label renders deterministically")
}

let view = HaloView(frame: .zero)
let current = settings(imported.path)
view.apply(settings: current)
check(view.visualSize.width == 29 && view.renderingPadding == 1, "custom image at 29 pt")
check(view.visualSize == HaloView.visualSize(for: current), "drawing and measurement match")
let previous = IndicatorImageCache.shared.image(at: imported.path)!
check(imageLayer(view).contents as AnyObject? === previous, "geometry and all views use the same image")
let changedColor = png(90, 70, fill: CGRect(x: 8, y: 39, width: 60, height: 20), red: 0.3)
let oldDate = try imported.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
try changedColor.write(to: imported.url, options: .atomic)
try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: imported.path)
view.apply(settings: current)
check(imageLayer(view).contents as AnyObject? !== previous, "replace same-size content with preserved modification date")
check(pixels(IndicatorImageCache.shared.image(at: imported.path)!) != pixels(previous), "new pixels must be visible")

// No explicit apply between file operations. The actual file-system source triggers every refresh.
var updates = 0
var monitor: IndicatorFileMonitor? = IndicatorFileMonitor(path: imported.path) {
    updates += 1
    view.apply(settings: current)
}
try tall.write(to: imported.url)
waitFor("in-place rewrite") { view.visualSize.height == 29 && view.visualSize.width < 10 }
try wide.write(to: imported.url, options: .atomic)
waitFor("atomic replacement") { view.visualSize.width == 29 && view.visualSize.height < 10 }
try FileManager.default.removeItem(at: imported.url)
waitFor("deletion falls back to a visible ring") { imageLayer(view).isHidden && view.renderingPadding == 4 }
try tall.write(to: imported.url, options: .atomic)
waitFor("restore missing file") { !imageLayer(view).isHidden && view.visualSize.height == 29 }
try blank.write(to: imported.url)
waitFor("transparent replacement") { imageLayer(view).isHidden }
try rejected(.transparentPNG) { _ = try store.importPNG(from: imported.url) }
weak var released = monitor
monitor = nil
let updateCount = updates
try wide.write(to: imported.url)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
check(released == nil && updates == updateCount, "monitor teardown")
view.apply(settings: current)
check(!imageLayer(view).isHidden, "recover from cached invalid image")

let other = root.appendingPathComponent("other.png")
try tall.write(to: other)
for cache in [IndicatorImageCache(byteLimit: cropped.byteCount), IndicatorImageCache(countLimit: 1)] {
    let first = cache.image(at: imported.path)!
    check(cache.image(at: imported.path) === first, "cache hit")
    check(cache.image(at: other.path) != nil, "second image")
    check(cache.image(at: imported.path) !== first, "evict oldest image at limit")
}

func switches(_ names: [String], count: Int, rounds: Int) {
    let pair = [settings(names[0], .korean), settings(names[1], .english)]
    let views = (0..<count).map { _ in HaloView(frame: .zero) }
    let images = names.map { IndicatorImageCache.shared.image(at: $0)! }
    let screen = CGSize(width: 1440, height: 900)
    for i in 0..<rounds {
        let index = i % 2
        let rendering = HaloView.Rendering(pair[index]).fitted(in: screen)
        for view in views {
            view.apply(rendering)
            check(view.visualSize == rendering.visualSize, "consistent fitted size")
            check(imageLayer(view).contents as AnyObject? === images[index], "no repeated decode while switching")
        }
    }
}

let pair = try [InputSourceState.korean, .english].map { source in
    try store.generateBadgePNG(.defaultForSource(source), source: source).path
}
for count in [1, 8] { switches(pair, count: count, rounds: 200) }
let fitted = HaloView.Rendering(settings(pair[0]).replacingSize(500)).fitted(in: CGSize(width: 100, height: 90))
view.apply(fitted)
check(view.preferredSize.width <= 100 && view.preferredSize.height <= 90, "fit within a small screen")
for (i, url) in [inbox, other].enumerated() {
    try png(512, 512, fill: CGRect(x: 0, y: 64, width: 512, height: 384), red: CGFloat(i)).write(to: url)
}
for count in [1, 8] { switches([inbox.path, other.path], count: count, rounds: 30) }
print("PASS rendering: PNG integrity, alpha, long labels, reload, eviction, 29 pt × 1/8 views, 200/30 switches")
verifyFullScreenPolicy()
verifyFullScreenLifecycle()
verifyOverlayLifecycle()
verifyCaretBoundaries()
try verifyConcurrentImports(in: root)
print("PASS full-screen transitions, 8/16 fixed panels, idle, restart, screen edges, click-through and concurrent PNG imports")
