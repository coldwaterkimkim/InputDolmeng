import AppKit
import Carbon

/// Count storage writes without reading the user's settings or creating a persistent suite.
private final class TestDefaults: UserDefaults {
    var value: Any?
    var recoveryCopy: Data?
    var writes = 0
    override func string(forKey key: String) -> String? { value as? String }
    override func data(forKey key: String) -> Data? { value as? Data }
    override func set(_ newValue: Any?, forKey key: String) {
        if key == "InputAwareness.settings.beforeRecovery" {
            recoveryCopy = newValue as? Data
        } else {
            value = newValue
        }
        writes += 1
    }
    override func removeObject(forKey key: String) { value = nil; writes += 1 }
}

private func checkSettings() throws {
    let defaults = TestDefaults()
    let store = SettingsStore(userDefaults: defaults)
    var expected = AppSettings.makeDefaults()
    expected.global.placementMode = .followCaret
    expected.global.showsDockIndicator = true
    expected.global.size = 29
    expected.global.dockIndicatorIdleSeconds = 90
    expected.global.displayIndicators = DisplayIndicatorPlacement.preset(
        anchors: DisplayIndicatorEdgeAnchor.eightEdges,
        referenceScreenSize: CGSize(width: 1440, height: 900), indicatorSize: CGSize(width: 29, height: 23))
    expected.perSource.korean.size = 29
    expected.perSource.english.style = .dot
    store.replace(with: expected)
    let stored = defaults.value as! String
    precondition(SettingsStore(userDefaults: defaults).settings == expected)
    defaults.value = Data(stored.utf8)
    precondition(SettingsStore(userDefaults: defaults).settings == expected)

    var json = try JSONSerialization.jsonObject(with: Data(stored.utf8)) as! [String: Any]
    var global = json["global"] as! [String: Any]
    global["placementMode"] = "followCursor"
    global["compatibilityMode"] = "unrecognized"
    var placements = global["displayIndicators"] as! [[String: Any]]
    placements[2]["id"] = placements[1]["id"]
    placements[5]["edgeAnchor"] = "futureAnchor"
    global["displayIndicators"] = placements
    json["global"] = global
    var sources = json["perSource"] as! [String: Any]
    sources["korean"] = ["isOverrideEnabled": false, "style": "dot", "size": 41, "isEnabled": false]
    sources["unknown"] = ["isOverrideEnabled": true, "style": "futureStyle", "size": 35]
    json["perSource"] = sources
    defaults.value = try JSONSerialization.data(withJSONObject: json)
    let migrated = SettingsStore(userDefaults: defaults).settings
    precondition(migrated.global.placementMode == .fixed)
    precondition(migrated.global.displayIndicators.count == 8)
    precondition(Set(migrated.global.displayIndicators.map(\.id)).count == 8)
    precondition(migrated.global.displayIndicators[5].edgeAnchor == nil)
    precondition(migrated.global.displayIndicators[7] == expected.global.displayIndicators[7])
    precondition(migrated.perSource.english.style == .dot && migrated.perSource.unknown.size == 35)
    let korean = migrated.resolvedIndicatorSettings(for: .korean)
    precondition(korean.shouldDisplay && korean.style == .ring && korean.size == 29)
    precondition(migrated.global.dockIndicatorIdleSeconds == 90)
    store.updateOverride(for: .korean) { $0.opacity = 0 }
    precondition(!store.effectiveSettings(for: .korean).shouldDisplay)
    precondition(store.effectiveSettings(for: .english).shouldDisplay)

    var updates = 0
    store.onChange = { _ in updates += 1 }
    defaults.writes = 0
    for x in 1...120 {
        store.updatePlacementWhileDragging {
            $0.displayIndicators[0].originX = Double(x)
            $0.displayIndicators[0].edgeAnchor = nil
        }
    }
    precondition(defaults.writes == 0 && updates == 120)
    store.flushPendingChanges()
    precondition(defaults.writes == 1)
    precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
    store.updatePlacementWhileDragging { $0.displayIndicators[0].originX = 123 }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    precondition(defaults.writes == 2)
    store.updatePlacementWhileDragging { $0.displayIndicators[0].originX = 124 }
    store.updateGlobal { $0.placementMode = .fixed }
    store.flushPendingChanges()
    precondition(defaults.writes == 3 && SettingsStore(userDefaults: defaults).settings == store.settings)
    print("PASS settings: legacy migration, layout, opacity, 120 live drag updates → 1 write, timeout, interleaved edit")
}

private func checkRecovery() throws {
    typealias Map = [String: Any]
    var good = AppSettings.makeDefaults()
    good.global.placementMode = .followCaret
    good.global.showsDockIndicator = true
    good.global.size = 29
    good.global.displayIndicators = DisplayIndicatorPlacement.preset(
        anchors: DisplayIndicatorEdgeAnchor.eightEdges,
        referenceScreenSize: CGSize(width: 1440, height: 900), indicatorSize: CGSize(width: 29, height: 23))
    good.perSource.english.style = .dot
    good.perSource.korean.customImagePath = "/test/keep.png"
    good.perSource.korean.generatedBadge = GeneratedIndicatorBadgeSettings(text: "테스트")
    let valid = try JSONEncoder().encode(good)
    let defaults = TestDefaults()
    defaults.value = valid
    let store = SettingsStore(userDefaults: defaults)
    precondition(store.settings == good && defaults.writes == 0)

    var config = try JSONSerialization.jsonObject(with: valid) as! Map
    var global = config["global"] as! Map
    var items = global["displayIndicators"] as! [Map]
    items[2]["originX"] = "invalid"
    items[3]["referenceScreenHeight"] = "bad reference"
    global["displayIndicators"] = items
    global["alwaysShowToggleShortcut"] = ["keyCode": -1]
    global["opacity"] = "unreadable"
    config["global"] = global
    var sources = config["perSource"] as! Map
    var ko = sources["korean"] as! Map
    ko["generatedBadge"] = ["text": "테스트", "cornerRadius": "bad radius"]
    sources["korean"] = ko
    sources["unknown"] = nil
    config["perSource"] = sources
    let damaged = try JSONSerialization.data(withJSONObject: config)
    precondition((try? JSONDecoder().decode(AppSettings.self, from: damaged)) == nil)
    defaults.value = String(decoding: damaged, as: UTF8.self)
    store.reload()
    precondition(defaults.writes == 0 && defaults.recoveryCopy == nil)
    let recovered = store.settings
    precondition(recovered.global.placementMode == .followCaret && recovered.global.showsDockIndicator)
    precondition(recovered.global.displayIndicators.map(\.id) ==
        good.global.displayIndicators.enumerated().compactMap { $0.offset == 2 ? nil : $0.element.id })
    precondition(recovered.global.displayIndicators[2].referenceScreenHeight == nil)
    precondition(recovered.global.alwaysShowToggleShortcut == .defaultAlwaysShowToggle)
    precondition(recovered.perSource.english == good.perSource.english)
    precondition(recovered.perSource.korean == good.perSource.korean)
    precondition(recovered.perSource.unknown.size == 29)
    store.updateGlobal { $0.dockIndicatorIdleSeconds = 31 }
    precondition(defaults.recoveryCopy == damaged && defaults.writes == 2)
    store.updateGlobal { $0.dockIndicatorIdleSeconds = 21 }
    precondition(defaults.writes == 3 && SettingsStore(userDefaults: defaults).settings == store.settings)

    defaults.value = valid
    store.reload()
    defaults.value = Data("{".utf8)
    store.reload()
    precondition(store.settings == .makeDefaults() && defaults.writes == 3)
    store.updateGlobal { $0.masterEnabled = false }
    precondition(defaults.recoveryCopy == Data("{".utf8))
    precondition(SettingsStore(userDefaults: defaults).settings == store.settings)

    global["masterEnabled"] = "not a boolean"
    config["global"] = global
    defaults.value = try JSONSerialization.data(withJSONObject: config)
    store.reload()
    precondition(!store.settings.global.masterEnabled)
    // Returning to a clean value before the next edit must cancel the pending backup.
    defaults.value = valid
    store.reload()
    store.resetToDefaults()
    precondition(defaults.value == nil && defaults.recoveryCopy == Data("{".utf8))

    // A finite JSON number can still trap when a settings label converts it
    // to integer points or percent. Keep valid custom sizes above the slider.
    var extremes = good
    extremes.global.size = 1e21
    extremes.perSource.korean.size = Double.greatestFiniteMagnitude
    extremes.perSource.english.size = 615
    extremes.perSource.english.opacity = -0.2
    extremes.perSource.unknown.opacity = 1e308
    let oversized = try JSONEncoder().encode(extremes)
    defaults.value = oversized
    store.reload()
    let safe = store.settings
    precondition(safe.global.size == safe.global.style.fallbackSize)
    precondition(safe.perSource.english.size == 615 && safe.perSource.english.opacity == 0)
    precondition(safe.perSource.unknown.opacity == 1)
    for source in InputSourceState.allCases {
        let displayed = safe.resolvedIndicatorSettings(for: source)
        precondition(safe.perSource[source].size == displayed.size && Int(exactly: displayed.size) != nil)
        precondition(safe.perSource[source].opacity == displayed.opacity)
    }
    store.updateGlobal { $0.dockIndicatorIdleSeconds = 32 }
    precondition(defaults.recoveryCopy == oversized)
    precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
    print("PASS recovery: independent fields, preserved positions, strict import, original retained on first write")
}

private func checkLanguages() {
    let classify = InputSourceMonitor.classifyState
    precondition(classify("test", ["ko-KR", "en"]) == .korean)
    precondition(classify("test", ["en_US"]) == .english)
    precondition(classify("com.apple.keylayout.Russian", ["ru", "en"]) == .unknown)
    precondition(classify("com.apple.keylayout.Russian", []) == .unknown)
    precondition(classify("com.apple.keylayout.US", []) == .english)
    precondition(classify("com.apple.keylayout.ABC", ["und"]) == .english)
    precondition(classify("com.apple.inputmethod.Korean.2SetKorean", []) == .korean)
    precondition(classify("test", ["kok"]) == .unknown)

    let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String]
    let layouts = TISCreateInputSourceList(filter as CFDictionary, true).takeRetainedValue() as! [TISInputSource]
    var checked = 0
    for source in layouts {
        guard let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let rawLanguages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { continue }
        let id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        let languages = Unmanaged<CFArray>.fromOpaque(rawLanguages).takeUnretainedValue() as! [String]
        guard let first = languages.first, !["und", "mul", ""].contains(first) else { continue }
        let language = Locale.Language(identifier: first).languageCode?.identifier
        let expected: InputSourceState = language == "ko" ? .korean : (language == "en" ? .english : .unknown)
        precondition(classify(id, languages) == expected, "unexpected layout classification for \(id)")
        checked += 1
    }
    precondition(checked > 0)
    let monitor = InputSourceMonitor()
    var changes = 0
    monitor.onSnapshotChange = { _ in changes += 1 }
    monitor.start()
    monitor.start()
    monitor.refreshForCaretEntry()
    monitor.stop()
    monitor.refreshForCaretEntry()
    precondition(changes == 1)
    monitor.start()
    monitor.stop()
    precondition(changes == 2)
    print("PASS language samples and \(checked) tagged layouts (\(layouts.count) installed)")
}

private func checkLifecycle() {
    // Only local notifications are posted. No system sleep, active input
    // service, visible panel, user settings, or global shortcut is needed.
    _ = NSApplication.shared
    let defaults = TestDefaults()
    let store = SettingsStore(userDefaults: defaults)
    store.updateGlobal {
        $0.masterEnabled = false
        $0.showsMenuBarIcon = false
        $0.placementMode = .followCaret
    }
    let monitor = InputSourceMonitor()
    let center = NSWorkspace.shared.notificationCenter
    let delegate = AppDelegate(settingsStore: store, inputSourceMonitor: monitor)
    let launch = Notification(name: NSApplication.didFinishLaunchingNotification)
    let quit = Notification(name: NSApplication.willTerminateNotification)
    delegate.applicationDidFinishLaunching(launch)
    var starts = 0
    let downstream = monitor.onSnapshotChange
    monitor.onSnapshotChange = { snapshot in
        starts += 1
        downstream?(snapshot)
    }
    func sleepNow() { center.post(name: NSWorkspace.willSleepNotification, object: nil) }
    func wakeNow() { center.post(name: NSWorkspace.didWakeNotification, object: nil) }
    sleepNow()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    precondition(starts == 0, "deferred launch must not restart a sleeping session")
    wakeNow()
    wakeNow()
    precondition(starts == 1)
    for cycle in 1...12 {
        defaults.writes = 0
        store.updatePlacementWhileDragging { $0.displayIndicators[0].originY = Double(cycle) }
        precondition(defaults.writes == 0)
        sleepNow()
        sleepNow()
        precondition(defaults.writes == 1)
        precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
        wakeNow()
        precondition(starts == cycle + 1)
    }
    sleepNow()
    delegate.applicationWillTerminate(quit)
    wakeNow()
    precondition(starts == 13)
    precondition(NSApp.windows.allSatisfy { !$0.isVisible })
    print("PASS lifecycle: sleep during launch, 12 sleep/wake cycles, pending edit flush and quit while asleep")
}

private func checkHotKeys() {
    // Two monitors compete for the same test key. No key events are generated.
    let first = GlobalHotKeyMonitor(), other = GlobalHotKeyMonitor()
    defer { first.stop(); other.stop() }
    let modifiers = UInt32(controlKey | optionKey | cmdKey | shiftKey)
    let a = KeyboardShortcut(keyCode: UInt32(kVK_F16), modifiers: modifiers, keyLabel: "F16")
    let b = KeyboardShortcut(keyCode: UInt32(kVK_F17), modifiers: modifiers, keyLabel: "F17")
    precondition(first.start(shortcut: a) && other.start(shortcut: b))
    precondition(!first.start(shortcut: b))
    precondition(first.registeredShortcut == a && first.isAvailable)
    other.stop()
    precondition(!other.start(shortcut: a) && !other.isAvailable)
    precondition(first.start(shortcut: b) && first.start(shortcut: b))
    precondition(other.start(shortcut: a) && other.isAvailable)
    other.stop()
    var retiring: GlobalHotKeyMonitor? = GlobalHotKeyMonitor()
    precondition(retiring!.start(shortcut: a))
    retiring = nil
    precondition(other.start(shortcut: a))
    print("PASS Carbon shortcut conflict, old binding retained, retry and automatic cleanup")
}

try checkSettings()
try checkRecovery()
checkLanguages()
checkHotKeys()
checkLifecycle()
