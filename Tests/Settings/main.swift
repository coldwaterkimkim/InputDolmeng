import AppKit

final class TestDefaults: UserDefaults {
    private var value: Any?
    private(set) var writes = 0

    override func string(forKey key: String) -> String? { value as? String }
    override func data(forKey key: String) -> Data? { value as? Data }
    override func set(_ newValue: Any?, forKey key: String) { value = newValue; writes += 1 }
    override func removeObject(forKey key: String) { value = nil; writes += 1 }
}

final class TestFiles: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var directoryReads: Int { lock.withLock { reads } }
    override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        precondition(!Thread.isMainThread, "The settings panel scanned the library on the main thread")
        lock.withLock { reads += 1 }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

func waitForSettings(_ condition: () -> Bool, file: StaticString = #fileID, line: UInt = #line) {
    let deadline = ProcessInfo.processInfo.systemUptime + 4
    while !condition() {
        precondition(ProcessInfo.processInfo.systemUptime < deadline, "Timed out", file: file, line: line)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }
}

func sendTestAction(_ control: NSControl) {
    precondition(control.sendAction(control.action, to: control.target))
}

let korean = InputSourceSnapshot(state: .korean, sourceID: "test.ko", localizedName: "두벌식", languages: ["ko"])
let english = InputSourceSnapshot(state: .english, sourceID: "test.en", localizedName: "ABC", languages: ["en"])
let sandbox = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let defaults = TestDefaults()
let files = TestFiles()
let store = SettingsStore(userDefaults: defaults)
let assets = ImageAssetStore(fileManager: files, assetDirectoryURL: sandbox.appendingPathComponent("assets", isDirectory: true))

setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let controller = ControlPanelController(settingsStore: store, imageAssetStore: assets)
StatusItemController(settingsStore: store).checkMenu()
controller.checkControls()
try controller.checkBadges()
try controller.checkBadgeRecipes()
try controller.checkAsyncResults()
controller.checkLayout()
controller.checkReset()
controller.checkScrolling()
precondition(app.windows.filter(\.isVisible).isEmpty)
print("PASS settings UI. All windows stayed offscreen.")
