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
    private let decoder: JSONDecoder

    private(set) var settings: AppSettings
    private var saveTimer: Timer?

    init(userDefaults: UserDefaults = .standard, storageKey: String = "InputAwareness.settings") {
        self.userDefaults = userDefaults
        self.storageKey = storageKey

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
        self.settings = SettingsStore.normalize(SettingsStore.load(
            from: userDefaults,
            storageKey: storageKey,
            decoder: decoder
        ) ?? AppSettings.makeDefaults())
    }

    func reload() {
        flushPendingChanges()
        let loaded = Self.normalize(Self.load(
            from: userDefaults,
            storageKey: storageKey,
            decoder: decoder
        ) ?? AppSettings.makeDefaults())
        guard loaded != settings else { return }
        settings = loaded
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
        let next = Self.normalize(draft)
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
        if settings == AppSettings.makeDefaults() {
            userDefaults.removeObject(forKey: storageKey)
            return
        }

        guard
            let data = try? encoder.encode(settings),
            let jsonString = String(data: data, encoding: .utf8)
        else {
            return
        }

        userDefaults.set(jsonString, forKey: storageKey)
    }

    private func notifyObservers() {
        onChange?(settings)
        NotificationCenter.default.post(
            name: .inputAwarenessSettingsDidChange,
            object: self,
            userInfo: ["settings": settings]
        )
    }

    private static func load(from userDefaults: UserDefaults, storageKey: String, decoder: JSONDecoder) -> AppSettings? {
        if let jsonString = userDefaults.string(forKey: storageKey), let data = jsonString.data(using: .utf8) {
            return try? decoder.decode(AppSettings.self, from: data)
        }

        if let legacyData = userDefaults.data(forKey: storageKey) {
            return try? decoder.decode(AppSettings.self, from: legacyData)
        }

        return nil
    }

    private static func normalize(_ settings: AppSettings) -> AppSettings {
        settings.normalizedIndependentSources()
    }
}
