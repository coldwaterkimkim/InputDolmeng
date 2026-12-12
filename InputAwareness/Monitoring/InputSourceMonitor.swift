import Carbon
import AppKit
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
    private var workspaceActivationObserver: NSObjectProtocol?
    private var activationID: UInt = 0

    deinit { stop() }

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
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleApplicationActivation()
        }

        refreshCurrentSnapshot(force: true)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        activationID &+= 1

        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDistributedCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
        if let workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivationObserver)
            self.workspaceActivationObserver = nil
        }
    }

    func handleInputSourceChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isStarted else { return }
            self.refreshCurrentSnapshot()
        }
    }

    func refreshForCaretEntry() {
        guard isStarted else { return }
        refreshCurrentSnapshot()
    }

    private func handleApplicationActivation() {
        activationID &+= 1
        let id = activationID
        refreshCurrentSnapshot()

        for delay in [0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isStarted, self.activationID == id else { return }
                self.refreshCurrentSnapshot()
            }
        }
    }

    private func refreshCurrentSnapshot(force: Bool = false) {
        let snapshot = makeSnapshot()
        guard force || snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        onSnapshotChange?(snapshot)
    }

    private func makeSnapshot() -> InputSourceSnapshot {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return .unknown }

        let sourceID = stringProperty(for: source, key: kTISPropertyInputSourceID) ?? "unknown"
        let localizedName = stringProperty(for: source, key: kTISPropertyLocalizedName) ?? sourceID
        let languages = arrayProperty(for: source, key: kTISPropertyInputSourceLanguages)

        let state = Self.classifyState(sourceID: sourceID, languages: languages)
        return InputSourceSnapshot(state: state, sourceID: sourceID, localizedName: localizedName, languages: languages)
    }

    static func classifyState(sourceID: String, languages: [String]) -> InputSourceState {
        // A layout may advertise secondary languages. Use the primary BCP 47 subtag.
        let primary = languages.first?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        switch primary {
        case "ko": return .korean
        case "en": return .english
        case nil, "und", "mul": break
        default: return .unknown
        }

        let id = sourceID.lowercased()
        if id == "com.apple.inputmethod.korean" || id.hasPrefix("com.apple.inputmethod.korean.") {
            return .korean
        }
        switch id {
        case "com.apple.keylayout.abc", "com.apple.keylayout.us", "com.apple.keylayout.usinternational-pc":
            return .english
        default:
            return .unknown
        }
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
