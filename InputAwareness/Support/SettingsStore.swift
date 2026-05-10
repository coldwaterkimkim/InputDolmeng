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

    private(set) var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }
            persist(settings)
            notifyObservers()
        }
    }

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
        settings = Self.normalize(Self.load(
            from: userDefaults,
            storageKey: storageKey,
            decoder: decoder
        ) ?? AppSettings.makeDefaults())
    }

    func resetToDefaults() {
        settings = Self.normalize(AppSettings.makeDefaults())
    }

    @discardableResult
    func replace(with newSettings: AppSettings) -> AppSettings {
        settings = Self.normalize(newSettings)
        return settings
    }

    @discardableResult
    func update(_ mutate: (inout AppSettings) -> Void) -> AppSettings {
        var draft = settings
        mutate(&draft)
        settings = Self.normalize(draft)
        return settings
    }

    @discardableResult
    func updateGlobal(_ mutate: (inout GlobalIndicatorSettings) -> Void) -> AppSettings {
        update { settings in
            mutate(&settings.global)
        }
    }

    @discardableResult
    func updateOverride(for source: InputSourceState, _ mutate: (inout SourceIndicatorOverride) -> Void) -> AppSettings {
        update { settings in
            var override = settings.perSource[source]
            mutate(&override)
            settings.perSource[source] = override
        }
    }

    @discardableResult
    func setOverrideEnabled(_ isEnabled: Bool, for source: InputSourceState) -> AppSettings {
        updateOverride(for: source) { override in
            override.isOverrideEnabled = isEnabled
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
