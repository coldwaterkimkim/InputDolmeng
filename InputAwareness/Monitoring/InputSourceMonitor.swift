import Carbon
import Foundation

enum InputSourceState: String, Codable, CaseIterable {
    case korean
    case english
    case unknown

    var displayLabel: String {
        switch self {
        case .korean:
            return "KOR"
        case .english:
            return "ENG"
        case .unknown:
            return "UNKNOWN"
        }
    }

    var storageKey: String {
        rawValue
    }
}

struct InputSourceSnapshot: Equatable {
    let state: InputSourceState
    let sourceID: String
    let localizedName: String
    let languages: [String]

    static let unknown = InputSourceSnapshot(
        state: .unknown,
        sourceID: "unknown",
        localizedName: "Unknown",
        languages: []
    )

    var debugSummary: String {
        let joinedLanguages = languages.isEmpty ? "-" : languages.joined(separator: ", ")
        return "\(state.displayLabel) | \(localizedName) | \(sourceID) | \(joinedLanguages)"
    }
}

private let inputSourceNotificationCallback: CFNotificationCallback = { _, observer, _, _, _ in
    guard let observer else { return }
    let monitor = Unmanaged<InputSourceMonitor>.fromOpaque(observer).takeUnretainedValue()
    monitor.handleInputSourceChanged()
}

final class InputSourceMonitor {
    var onSnapshotChange: ((InputSourceSnapshot) -> Void)?

    private(set) var currentSnapshot = InputSourceSnapshot.unknown
    private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDistributedCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            inputSourceNotificationCallback,
            kTISNotifySelectedKeyboardInputSourceChanged,
            nil,
            .deliverImmediately
        )

        refreshCurrentSnapshot(notify: true)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDistributedCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
    }

    func handleInputSourceChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshCurrentSnapshot(notify: true)
        }
    }

    private func refreshCurrentSnapshot(notify: Bool) {
        let snapshot = makeSnapshot()
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        if notify {
            onSnapshotChange?(snapshot)
        }
    }

    private func makeSnapshot() -> InputSourceSnapshot {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()

        let sourceID = stringProperty(for: source, key: kTISPropertyInputSourceID) ?? "unknown"
        let localizedName = stringProperty(for: source, key: kTISPropertyLocalizedName) ?? sourceID
        let languages = arrayProperty(for: source, key: kTISPropertyInputSourceLanguages)

        let state = classifyState(sourceID: sourceID, localizedName: localizedName, languages: languages)
        return InputSourceSnapshot(state: state, sourceID: sourceID, localizedName: localizedName, languages: languages)
    }

    private func classifyState(sourceID: String, localizedName: String, languages: [String]) -> InputSourceState {
        if let primaryLanguage = languages.first?.lowercased() {
            if primaryLanguage.hasPrefix("ko") {
                return .korean
            }

            if primaryLanguage.hasPrefix("en") {
                return .english
            }
        }

        let normalizedID = sourceID.lowercased()
        let normalizedName = localizedName.lowercased()

        if normalizedID.contains("korean") || normalizedName.contains("korean") {
            return .korean
        }

        if normalizedID.contains("abc") || normalizedID.contains("us") || normalizedName == "abc" || normalizedName == "u.s." {
            return .english
        }

        return .unknown
    }

    private func stringProperty(for source: TISInputSource, key: CFString) -> String? {
        guard let rawValue = TISGetInputSourceProperty(source, key) else { return nil }
        let value = Unmanaged<AnyObject>.fromOpaque(rawValue).takeUnretainedValue()
        return value as? String
    }

    private func arrayProperty(for source: TISInputSource, key: CFString) -> [String] {
        guard let rawValue = TISGetInputSourceProperty(source, key) else { return [] }
        let value = Unmanaged<AnyObject>.fromOpaque(rawValue).takeUnretainedValue()
        return value as? [String] ?? []
    }
}
