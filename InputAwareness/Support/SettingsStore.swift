import Foundation

extension Notification.Name {
    static let inputAwarenessSettingsDidChange = Notification.Name("InputAwareness.settingsDidChange")
}

final class SettingsStore {
    static let shared = SettingsStore()

    var onChange: ((AppSettings) -> Void)?

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let encoder: JSONEncoder
    private var originalToPreserve: Data?

    private(set) var settings: AppSettings
    private var saveTimer: Timer?

    init(userDefaults: UserDefaults = .standard, storageKey: String = "InputAwareness.settings") {
        self.userDefaults = userDefaults
        self.storageKey = storageKey

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        let loaded = Self.load(from: userDefaults, storageKey: storageKey)
        settings = loaded.settings
        originalToPreserve = loaded.original
    }

    func reload() {
        flushPendingChanges()
        let loaded = Self.load(from: userDefaults, storageKey: storageKey)
        originalToPreserve = loaded.original
        guard loaded.settings != settings else { return }
        settings = loaded.settings
        notifyObservers()
    }

    func resetToDefaults() {
        replace(with: AppSettings.makeDefaults())
    }

    @discardableResult
    func replace(with newSettings: AppSettings) -> AppSettings {
        apply(newSettings)
        return settings
    }

    @discardableResult
    func update(_ mutate: (inout AppSettings) -> Void) -> AppSettings {
        var draft = settings
        mutate(&draft)
        return replace(with: draft)
    }

    @discardableResult
    func updateGlobal(_ mutate: (inout GlobalIndicatorSettings) -> Void) -> AppSettings {
        update { settings in
            mutate(&settings.global)
        }
    }

    /// Keep the preview live. Mouse-up flushes immediately, and a short idle
    /// deadline covers drags that end without a mouse-up event in the window.
    func updatePlacementWhileDragging(_ mutate: (inout GlobalIndicatorSettings) -> Void) {
        var draft = settings
        mutate(&draft.global)
        apply(draft, dragging: true)
    }

    func flushPendingChanges() {
        guard let saveTimer else { return }
        saveTimer.invalidate()
        self.saveTimer = nil
        persist(settings)
    }

    private func apply(_ draft: AppSettings, dragging: Bool = false) {
        let next = draft.normalizedIndependentSources()
        guard next != settings else { return }
        settings = next
        if dragging {
            let delay = 0.15
            if let saveTimer {
                saveTimer.fireDate = Date(timeIntervalSinceNow: delay)
            } else {
                let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                    self?.flushPendingChanges()
                }
                saveTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            saveTimer?.invalidate()
            saveTimer = nil
            persist(settings)
        }
        notifyObservers()
    }

    @discardableResult
    func updateOverride(for source: InputSourceState, _ mutate: (inout SourceIndicatorOverride) -> Void) -> AppSettings {
        update { settings in
            var override = settings.perSource[source]
            mutate(&override)
            settings.perSource[source] = override
        }
    }

    func effectiveSettings(for source: InputSourceState) -> ResolvedIndicatorSettings {
        settings.resolvedIndicatorSettings(for: source)
    }

    private func persist(_ settings: AppSettings) {
        let json: String?
        if settings == AppSettings.makeDefaults() {
            json = nil
        } else {
            guard let data = try? encoder.encode(settings) else { return }
            json = String(decoding: data, as: UTF8.self)
        }
        // Reading preferences never rewrites them. Keep one local copy of the
        // last damaged input just before a successful edit replaces it.
        if let originalToPreserve {
            userDefaults.set(originalToPreserve, forKey: storageKey + ".beforeRecovery")
            self.originalToPreserve = nil
        }
        if let json {
            userDefaults.set(json, forKey: storageKey)
        } else {
            userDefaults.removeObject(forKey: storageKey)
        }
    }

    private func notifyObservers() {
        onChange?(settings)
        NotificationCenter.default.post(
            name: .inputAwarenessSettingsDidChange,
            object: self,
            userInfo: ["settings": settings]
        )
    }

    private static func load(from defaults: UserDefaults, storageKey: String) -> (settings: AppSettings, original: Data?) {
        guard let data = defaults.string(forKey: storageKey).map({ Data($0.utf8) })
                ?? defaults.data(forKey: storageKey) else { return (.makeDefaults(), nil) }
        let loaded = AppSettings.readStored(data)
        return (loaded.settings, loaded.recovered ? data : nil)
    }
}
