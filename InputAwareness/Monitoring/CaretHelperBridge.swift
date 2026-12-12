import AppKit
import ApplicationServices
import Carbon
import Darwin
import Security

/// Main-queue bridge for the optional, per-user InputMethodKit palette.
final class CaretHelperBridge {
    enum State: Equatable {
        case inactive, needsInstallation, waiting, connected
        case failed(String)
    }

    var onStateChange: ((State) -> Void)?
    var onCaretChange: ((String, CGRect?, TimeInterval) -> Void)?
    private(set) var state: State = .inactive {
        didSet { if oldValue != state { onStateChange?(state) } }
    }

    private var lockFD: Int32 = -1
    private var boundSocket: FileIdentity?
    private var listener: DispatchSourceRead?
    private var client: DispatchSourceRead?
    private var pending = Data()
    private var lastBundleID: String?
    private var sampleBoundary: TimeInterval = 0
    private var powerObservers: [NSObjectProtocol] = []
    private var sleeping = false
    private var pausedRetryDelay: TimeInterval?
    private var registrationRetry: Timer?
    private var palette: TISInputSource?
    private var launchedHere: NSRunningApplication?
    private var monitoredApp: NSRunningApplication?
    private var exitSource: DispatchSourceProcess?
    private var healthySince: TimeInterval?
    private var reconnectAttempts = 0
    private static let reconnectDelays: [TimeInterval] = [0.25, 1, 3]
    private var cleanupTimer: Timer?
    private enum AfterCleanup { case stop, start, install }
    private var afterCleanup: AfterCleanup?
    private var sessionGeneration = 0
    private var enabledHere = false
    private var selectedHere = false
    private let installer = CaretPaletteInstaller()

    /// Restarts an already installed, matching palette. Never copies software from here.
    func start() {
        if cleanupTimer != nil {
            if state == .inactive && afterCleanup != .install { afterCleanup = .start }
            return
        }
        guard listener == nil, state == .inactive, AXIsProcessTrusted() else { return }
        activate(install: false)
    }

    /// Explicit user retry. A matching installation never needs another file copy.
    func retryConnection() {
        guard listener == nil else { return }
        if cleanupTimer != nil { afterCleanup = .start; return }
        stop()
        if cleanupTimer != nil { afterCleanup = .start; return }
        start()
    }

    /// Called only after the user chooses to install/update the palette.
    func installAndStart() {
        guard listener == nil else { return }
        guard AXIsProcessTrusted() else {
            state = .failed("Allow Accessibility access before enabling the caret helper.")
            return
        }
        if cleanupTimer != nil { afterCleanup = .install; return }
        if installer.isCurrent { retryConnection(); return }
        stop()
        if cleanupTimer != nil { afterCleanup = .install; return }
        guard state == .inactive else { return }
        activate(install: true)
    }

    private func activate(install: Bool) {
        do {
            if !install && !installer.isCurrent {
                state = .needsInstallation
                return
            }
            try openListener()
            if install {
                let previousCopies = try installer.checkRunningCopies(quitForUpdate: true)
                try installAfterExit(previousCopies, attemptsRemaining: 12)
            } else {
                try registerAndSelect(register: findPalette() == nil)
            }
        } catch {
            fail(error)
        }
    }

    private func installAfterExit(_ previousCopies: [NSRunningApplication], attemptsRemaining: Int) throws {
        if previousCopies.contains(where: { !$0.isTerminated }) {
            guard attemptsRemaining > 0 else { throw installer.restartRequired }
            // Allow AppKit to receive the termination event before Launch Services is asked to reopen it.
            retry { try $0.installAfterExit(previousCopies, attemptsRemaining: attemptsRemaining - 1) }
            return
        }
        try installer.install()
        try registerAndSelect(register: true)
    }

    private func registerAndSelect(register: Bool) throws {
        if register { try check(TISRegisterInputSource(installer.installed as CFURL), "register") }
        try selectPalette(attemptsRemaining: 12)
    }

    private func findPalette() -> TISInputSource? {
        // Selecting a palette leaves the current Korean/English keyboard input source selected.
        let filter = [kTISPropertyBundleID as String: CaretTransport.helperIdentifier,
                      kTISPropertyInputSourceID as String: CaretTransport.helperIdentifier,
                      kTISPropertyInputSourceCategory as String: kTISCategoryPaletteInputSource as String]
        let sources = TISCreateInputSourceList(filter as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        return sources?.first
    }

    private func selectPalette(attemptsRemaining: Int) throws {
        // TIS objects obtained before enabling can have stale flags. Fetch on each turn.
        if let source = findPalette() {
            palette = source
            guard isSet(kTISPropertyInputSourceIsSelectCapable, on: source) else {
                throw bridgeError("macOS registered the caret palette as nonselectable.")
            }
            if isSet(kTISPropertyInputSourceIsEnabled, on: source) {
                launchPalette(alreadySelected: isSet(kTISPropertyInputSourceIsSelected, on: source))
                return
            }
            if !enabledHere {
                guard isSet(kTISPropertyInputSourceIsEnableCapable, on: source) else {
                    throw bridgeError("Allow InputDolmeng Caret Helper in System Settings → Keyboard → Input Sources.")
                }
                try check(TISEnableInputSource(source), "enable")
                enabledHere = true
            }
        }

        guard attemptsRemaining > 0 else {
            throw bridgeError(palette == nil ? "macOS did not register the caret palette." :
                "Allow InputDolmeng Caret Helper in System Settings → Keyboard → Input Sources, then try again.")
        }
        retry { try $0.selectPalette(attemptsRemaining: attemptsRemaining - 1) }
    }

    private var quietLaunch: NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        return config
    }

    private func launchPalette(alreadySelected: Bool) {
        let url = installer.installed.standardizedFileURL
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: CaretTransport.helperIdentifier)
            .contains { $0.bundleURL?.standardizedFileURL == url && !$0.isTerminated }
        let generation = sessionGeneration
        retry(after: 8) { _ in
            throw bridgeError("The caret helper did not finish launching. Please retry.")
        }
        NSWorkspace.shared.openApplication(at: url, configuration: quietLaunch) { [weak self] app, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let isInstalledCopy = app?.bundleURL?.standardizedFileURL == url
                guard generation == self.sessionGeneration, self.listener != nil else {
                    if !running, isInstalledCopy, let app, !app.isTerminated {
                        // A quick stop/start may already have adopted this exact
                        // launch as a preexisting app before its first reply.
                        if self.listener != nil {
                            if self.launchedHere == nil,
                               self.monitoredApp == nil || self.monitoredApp?.processIdentifier == app.processIdentifier {
                                self.launchedHere = app
                            }
                            return
                        }
                        guard self.cleanupTimer == nil else { return }
                        self.launchedHere = app
                        if case let .failed(reason) = self.state { self.cleanUp(after: reason) }
                        else { self.cleanUp(after: nil) }
                    }
                    return
                }
                self.registrationRetry?.invalidate()
                self.registrationRetry = nil
                if !running && isInstalledCopy { self.launchedHere = app }
                guard AXIsProcessTrusted() else { self.stop(); return }
                guard let app, isInstalledCopy, error == nil else {
                    let cause = error ?? bridgeError("macOS could not launch the installed caret palette.")
                    if self.reconnectAttempts > 0 { self.scheduleReconnect(cause) }
                    else { self.fail(cause) }
                    return
                }
                self.watchTermination(of: app)
                guard !app.isTerminated else { self.paletteExited(app); return }
                // Launch Services returns before InputMethodKit necessarily finishes connecting.
                do { try self.finishSelection(attemptsRemaining: 12, initiallySelected: alreadySelected) }
                catch { self.fail(error) }
            }
        }
    }

    // The palette closes its socket when an editor loses focus. Only a process
    // exit means the palette needs to be reopened, including exits while idle.
    private func watchTermination(of app: NSRunningApplication) {
        exitSource?.cancel()
        monitoredApp = app
        let source = DispatchSource.makeProcessSource(identifier: app.processIdentifier, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self, weak app] in
            if let app { self?.paletteExited(app) }
        }
        exitSource = source
        source.resume()
    }

    private func paletteExited(_ app: NSRunningApplication) {
        guard listener != nil, app === monitoredApp else { return }
        exitSource?.cancel()
        exitSource = nil
        monitoredApp = nil
        launchedHere = nil
        registrationRetry?.invalidate()
        registrationRetry = nil
        disconnectClient()
        if let healthySince, ProcessInfo.processInfo.systemUptime - healthySince >= 30 {
            reconnectAttempts = 0
        }
        healthySince = nil
        let cause = bridgeError("The caret helper quit unexpectedly.")
        if installer.hasPendingUpdate { fail(cause); return }
        scheduleReconnect(cause)
    }

    private func scheduleReconnect(_ cause: Error) {
        guard reconnectAttempts < Self.reconnectDelays.count else {
            fail(bridgeError(cause.localizedDescription + " Could not reconnect. Please retry."))
            return
        }
        state = .inactive
        let delay = Self.reconnectDelays[reconnectAttempts]
        reconnectAttempts += 1
        retry(after: delay) { bridge in
            guard bridge.installer.isCurrent else {
                throw bridgeError("The installed caret helper changed. Check the installation and retry.")
            }
            guard let source = bridge.findPalette(),
                  bridge.isSet(kTISPropertyInputSourceIsEnabled, on: source) else {
                throw bridgeError("Allow the caret helper in Keyboard → Input Sources and retry.")
            }
            bridge.launchPalette(alreadySelected: bridge.isSet(kTISPropertyInputSourceIsSelected, on: source))
        }
    }

    private func finishSelection(attemptsRemaining: Int, initiallySelected: Bool) throws {
        guard let source = findPalette(), isSet(kTISPropertyInputSourceIsEnabled, on: source) else {
            throw bridgeError("The caret palette is disabled in System Settings → Keyboard → Input Sources.")
        }
        palette = source
        if isSet(kTISPropertyInputSourceIsSelected, on: source) {
            try selectionConfirmed(initiallySelected)
            return
        }
        // paramErr can also occur while the newly launched IMK server is starting.
        let status = TISSelectInputSource(source)
        if status == noErr && !initiallySelected { selectedHere = true }
        if let fresh = findPalette(), isSet(kTISPropertyInputSourceIsSelected, on: fresh) {
            try selectionConfirmed(initiallySelected)
            return
        }
        guard attemptsRemaining > 0 && (status == paramErr || status == noErr) else {
            if status == paramErr {
                throw bridgeError("macOS could not select the running caret palette (−50). Check that InputDolmeng Caret Helper is allowed in Keyboard → Input Sources.")
            }
            if status != noErr { try check(status, "select") }
            throw bridgeError("macOS has not activated the caret palette. Check its permission in Keyboard → Input Sources.")
        }
        retry { try $0.finishSelection(attemptsRemaining: attemptsRemaining - 1, initiallySelected: initiallySelected) }
    }

    private func selectionConfirmed(_ initiallySelected: Bool) throws {
        if !initiallySelected { selectedHere = true }
        guard let app = monitoredApp, !app.isTerminated else {
            throw bridgeError("The caret helper exited during activation.")
        }
        try installer.commitUpdate()
        healthySince = ProcessInfo.processInfo.systemUptime
        state = client == nil ? .waiting : .connected
    }

    private func retry(after delay: TimeInterval = 0.25, _ action: @escaping (CaretHelperBridge) throws -> Void) {
        registrationRetry?.invalidate()
        let generation = sessionGeneration
        registrationRetry = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.listener != nil, self.sessionGeneration == generation else { return }
            self.registrationRetry = nil
            guard AXIsProcessTrusted() else { self.stop(); return }
            do { try action(self) } catch { self.fail(error) }
        }
        if sleeping {
            pausedRetryDelay = delay
            registrationRetry?.fireDate = .distantFuture
        }
    }

    private func observePowerChanges() {
        let center = NSWorkspace.shared.notificationCenter
        powerObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.listener != nil, !self.sleeping else { return }
                self.sleeping = true
                self.clearGeometry()
                if let timer = self.registrationRetry {
                    self.pausedRetryDelay = max(0, timer.fireDate.timeIntervalSinceNow)
                    timer.fireDate = .distantFuture
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.listener != nil else { return }
                self.sleeping = false
                guard AXIsProcessTrusted() else { self.stop(); return }
                // Uptime excludes sleep. Even a sub-second-old buffered sample
                // may refer to a different editor or display before sleep.
                self.sampleBoundary = ProcessInfo.processInfo.systemUptime
                self.clearGeometry()
                if let delay = self.pausedRetryDelay {
                    self.pausedRetryDelay = nil
                    self.registrationRetry?.fireDate = Date(timeIntervalSinceNow: delay)
                }
                if let app = self.monitoredApp, app.isTerminated { self.paletteExited(app) }
            }
        ]
    }

    private func isSet(_ key: CFString, on source: TISInputSource) -> Bool {
        guard let p = TISGetInputSourceProperty(source, key) else { return false }
        return (Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue() as? NSNumber)?.boolValue == true
    }

    private func check(_ status: OSStatus, _ verb: String) throws {
        guard status == noErr else { throw bridgeError("macOS could not " + verb + " the caret palette (" + String(status) + ").") }
    }

    private func openListener() throws {
        let dir = CaretTransport.directoryURL.path
        if mkdir(dir, 0o700) != 0 && errno != EEXIST { throw posixError() }
        var info = stat()
        guard lstat(dir, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(), (info.st_mode & 0o777) == 0o700 else {
            throw bridgeError("The caret socket directory is not private to this user.")
        }

        // One owner can safely clear a socket left after a crash. Never unlink a live server.
        lockFD = open(CaretTransport.directoryURL.appendingPathComponent("host.lock").path,
                      O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw posixError() }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw bridgeError("Another caret helper host is active.") }
        let path = CaretTransport.socketURL.path
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK, info.st_uid == geteuid() else {
                throw bridgeError("The caret socket path is already in use.")
            }
            guard unlink(path) == 0 else { throw posixError() }
        } else if errno != ENOENT {
            throw posixError()
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError() }
        var transferred = false
        defer { if !transferred { close(fd) } }
        try makeNonblocking(fd)
        guard CaretTransport.withAddress({ Darwin.bind(fd, $0, $1) }) == 0 else { throw posixError() }
        guard let socket = FileIdentity(CaretTransport.socketURL, type: S_IFSOCK),
              socket.owner == geteuid() else {
            throw bridgeError("The caret socket changed while starting.")
        }
        boundSocket = socket
        guard chmod(path, 0o600) == 0, listen(fd, 4) == 0 else { throw posixError() }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.acceptClient(from: fd) }
        listener = source
        sampleBoundary = ProcessInfo.processInfo.systemUptime
        observePowerChanges()
        transferred = true
        source.resume()
    }

    private func acceptClient(from server: Int32) {
        guard listener?.handle == UInt(server) else { return }
        guard AXIsProcessTrusted() else { stop(); return }
        // Bound the work per main-loop turn, even if another same-user process connects repeatedly.
        for _ in 0..<4 {
            let fd = accept(server, nil, nil)
            guard fd >= 0 else { return }
            guard CaretTransport.verifyPeer(fd, identifiers: [CaretTransport.helperIdentifier]),
                  (try? makeNonblocking(fd)) != nil else { close(fd); continue }
            disconnectClient()
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in self?.readClient(fd) }
            source.setCancelHandler { close(fd) }
            client = source
            source.resume()
            if healthySince != nil { state = .connected }
        }
    }

    private func makeNonblocking(_ fd: Int32) throws {
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw posixError() }
    }

    private func readClient(_ fd: Int32) {
        guard client?.handle == UInt(fd) else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &bytes, bytes.count)
        if n == -1 && (errno == EINTR || errno == EAGAIN) { return }
        guard n > 0 else { disconnectClient(); return }
        guard AXIsProcessTrusted() else { stop(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let suppressed = sleeping || IsSecureEventInputEnabled()
        if suppressed {
            sampleBoundary = now
            clearGeometry()
        }
        pending.append(contentsOf: bytes.prefix(n))
        while let newline = pending.firstIndex(of: 10) {
            let line = pending[..<newline]
            guard line.count <= 2048, let sample = try? JSONDecoder().decode(CaretTransport.Sample.self, from: line),
                  !sample.bundleID.isEmpty, sample.bundleID.utf8.count <= 255 else { disconnectClient(); return }
            pending.removeSubrange(...newline)
            guard !suppressed, sample.sampledAtUptime >= sampleBoundary,
                  sample.sampledAtUptime <= now, now - sample.sampledAtUptime <= 1 else { continue }
            sampleBoundary = sample.sampledAtUptime
            if let values = sample.rect {
                guard values.count == 4, values.allSatisfy(\.isFinite), values[2] >= 0, values[3] > 0 else {
                    disconnectClient(); return
                }
                deliver(sample.bundleID, CGRect(x: values[0], y: values[1], width: values[2], height: values[3]), sample.sampledAtUptime)
            } else {
                deliver(sample.bundleID, nil, sample.sampledAtUptime)
            }
        }
        if pending.count > 2048 { disconnectClient() }
    }

    private func deliver(_ bundleID: String, _ rect: CGRect?, _ time: TimeInterval) {
        if let lastBundleID, lastBundleID != bundleID { onCaretChange?(lastBundleID, nil, time) }
        lastBundleID = bundleID
        onCaretChange?(bundleID, rect, time)
    }

    private func disconnectClient() {
        client?.cancel()
        client = nil
        pending.removeAll()
        clearGeometry()
        if state == .connected { state = .waiting }
    }

    private func clearGeometry() {
        if let lastBundleID { onCaretChange?(lastBundleID, nil, ProcessInfo.processInfo.systemUptime) }
        lastBundleID = nil
    }

    func stop() {
        if cleanupTimer != nil { afterCleanup = .stop; return }
        endSession(failure: nil)
    }

    private func fail(_ error: Error) {
        endSession(failure: error.localizedDescription)
    }

    private func endSession(failure: String?) {
        sessionGeneration += 1
        for observer in powerObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        powerObservers.removeAll()
        pausedRetryDelay = nil
        sleeping = false
        registrationRetry?.invalidate()
        registrationRetry = nil
        exitSource?.cancel()
        exitSource = nil
        monitoredApp = nil
        healthySince = nil
        reconnectAttempts = 0
        disconnectClient()
        listener?.cancel()
        listener = nil
        if let boundSocket, FileIdentity(CaretTransport.socketURL, type: S_IFSOCK) == boundSocket {
            unlink(CaretTransport.socketURL.path)
        }
        boundSocket = nil
        cleanUp(after: failure)
    }

    // Retain ownership of failed operations so a later stop/retry can finish
    // them. Never disable a palette or quit an app that predated this session.
    private func cleanUp(after failure: String?) {
        var errors = [String]()
        if let palette, selectedHere || enabledHere {
            let current = findPalette() ?? palette
            if selectedHere && isSet(kTISPropertyInputSourceIsSelected, on: current) {
                let status = TISDeselectInputSource(current)
                if status != noErr { errors.append("Deselect failed (\(status)).") }
            }
            if enabledHere && isSet(kTISPropertyInputSourceIsEnabled, on: current) {
                let status = TISDisableInputSource(findPalette() ?? current)
                if status != noErr { errors.append("Disable failed (\(status)).") }
            }
            let fresh = findPalette()
            selectedHere = selectedHere && fresh.map { isSet(kTISPropertyInputSourceIsSelected, on: $0) } == true
            enabledHere = enabledHere && fresh.map { isSet(kTISPropertyInputSourceIsEnabled, on: $0) } == true
            if selectedHere || enabledHere { errors.append("The caret palette is still active.") }
        }
        if !selectedHere && !enabledHere { palette = nil }

        var checkExit = false
        if let app = launchedHere, !app.isTerminated {
            if app.terminate() { checkExit = !app.isTerminated }
            else if !app.isTerminated { errors.append("The caret helper refused to quit.") }
        }
        // Restore the file synchronously, even when the host itself is quitting.
        if installer.hasPendingUpdate {
            do {
                try installer.rollbackUpdate()
                try check(TISRegisterInputSource(installer.installed as CFURL), "re-register")
            } catch { errors.append(error.localizedDescription) }
        }
        let message = ([failure].compactMap { $0 } + errors).joined(separator: " ")
        if checkExit {
            state = message.isEmpty ? .inactive : .failed(message)
            awaitTermination(message: message, attempts: 12)
        } else {
            finishCleanup(message: message)
        }
    }

    private func awaitTermination(message: String, attempts: Int) {
        cleanupTimer?.invalidate()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.cleanupTimer = nil
            if self.launchedHere?.isTerminated == false && attempts > 1 {
                self.awaitTermination(message: message, attempts: attempts - 1)
            } else {
                self.finishCleanup(message: message)
            }
        }
    }

    private func finishCleanup(message: String) {
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        var detail = message
        if launchedHere?.isTerminated == false {
            if detail.isEmpty { detail = "The caret helper is still running. Quit it and retry." }
        } else {
            launchedHere = nil
        }
        let action = afterCleanup
        afterCleanup = nil
        let restored = installer.takeRestoredRunningCopy()
        if launchedHere == nil, let action, !selectedHere, !enabledHere, !installer.hasPendingUpdate {
            state = .inactive
            switch action {
            case .stop: break
            case .start: start()
            case .install: installAndStart()
            }
            return
        }
        state = detail.isEmpty ? .inactive : .failed(detail)
        // An update can have stopped a user's already running copy. Only
        // restart that exact verified installation after a failed update.
        guard let restored, action == nil, !detail.isEmpty, launchedHere == nil,
              AXIsProcessTrusted(), !NSRunningApplication.runningApplications(
                withBundleIdentifier: CaretTransport.helperIdentifier
              ).contains(where: { !$0.isTerminated }) else { return }
        let generation = sessionGeneration
        NSWorkspace.shared.openApplication(at: restored, configuration: quietLaunch) { [weak self] app, error in
            DispatchQueue.main.async {
                guard let self, self.sessionGeneration == generation,
                      case .failed(let message) = self.state else { return }
                if error != nil || app?.bundleURL?.standardizedFileURL != restored || app?.isTerminated != false {
                    self.state = .failed(message + " The previous caret helper could not restart.")
                }
            }
        }
    }
}

private func bridgeError(_ description: String) -> NSError {
    NSError(domain: "InputDolmeng.CaretHelper", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
}

private func posixError() -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
}

// A path alone cannot identify what we bound or staged before an async operation.
private struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let owner: uid_t

    init?(_ url: URL, type: mode_t = S_IFDIR) {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == type else { return nil }
        device = info.st_dev
        inode = info.st_ino
        owner = info.st_uid
    }
}

private final class CaretPaletteInstaller {
    private let fm = FileManager.default
    private let name = "InputDolmengCaretHelper.app"
    private var embedded: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Input Methods").appendingPathComponent(name)
    }
    private var directory: URL { fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods") }
    var installed: URL { directory.appendingPathComponent(name) }
    var restartRequired: Error {
        bridgeError("The previous InputDolmeng Caret Helper is still running. Quit it and retry the update, or restart your Mac.")
    }

    private struct Identity: Equatable {
        let hash: Data
        let team: String
        let file: FileIdentity
    }

    private struct PendingUpdate {
        let staging: URL
        let old: Identity
        let new: Identity
    }

    private var pending: PendingUpdate?
    private var interrupted: Identity?
    var hasPendingUpdate: Bool { pending != nil }

    private func helperRequirement() throws -> SecRequirement {
        guard let trustedTeam = CaretTransport.signingTeam else { throw bridgeError("This app needs a signing identity to install its caret helper.") }
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(trustedTeam)\" and identifier \"\(CaretTransport.helperIdentifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw bridgeError("The caret helper's signing identity could not be checked.")
        }
        return requirement
    }

    private func identity(at url: URL) throws -> Identity {
        var object: SecStaticCode?
        var raw: CFDictionary?
        let requirement = try helperRequirement()
        guard let file = FileIdentity(url),
              SecStaticCodeCreateWithPath(url as CFURL, [], &object) == errSecSuccess, let object,
              SecStaticCodeCheckValidity(object, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(object, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any], info[kSecCodeInfoIdentifier as String] as? String == CaretTransport.helperIdentifier,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let hash = info[kSecCodeInfoUnique as String] as? Data else {
            throw bridgeError("A signed InputDolmeng caret helper is required.")
        }
        return Identity(hash: hash, team: team, file: file)
    }

    var isCurrent: Bool {
        guard FileIdentity(directory)?.owner == geteuid(),
              let expected = try? identity(at: embedded), let actual = try? identity(at: installed),
              actual.file.owner == geteuid(),
              actual.team == expected.team, actual.hash == expected.hash else { return false }
        return true
    }

    func checkRunningCopies(quitForUpdate: Bool) throws -> [NSRunningApplication] {
        guard fm.fileExists(atPath: installed.path) else { return [] }
        let expected = try identity(at: embedded)
        let previous = try identity(at: installed)
        guard previous.hash != expected.hash else { return [] }
        // Validate the old installation *before* replacing it. Other similarly named helpers
        // and other copies of this bundle identifier belong to their own processes.
        let url = installed.standardizedFileURL
        guard FileIdentity(directory)?.owner == geteuid(), previous.file.owner == geteuid(),
              url.resolvingSymlinksInPath() == url, let executable = Bundle(url: url)?.executableURL else {
            throw bridgeError("The installed caret helper path could not be verified.")
        }
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: CaretTransport.helperIdentifier).filter {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL == url &&
                $0.executableURL?.standardizedFileURL == executable.standardizedFileURL
        }
        let requirement = try helperRequirement()
        for app in copies where !app.isTerminated {
            var code: SecCode?
            let attributes = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
                  let code, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else {
                if app.isTerminated { continue }
                throw restartRequired
            }
        }
        if quitForUpdate {
            for app in copies where !app.isTerminated {
                guard FileIdentity(installed) == previous.file, app.terminate() else { throw restartRequired }
                interrupted = previous
            }
        }
        return copies
    }

    func takeRestoredRunningCopy() -> URL? {
        defer { interrupted = nil }
        guard let interrupted, pending == nil, (try? identity(at: installed)) == interrupted else { return nil }
        return installed.standardizedFileURL
    }

    func install() throws {
        guard pending == nil else { throw bridgeError("The previous caret helper update still needs recovery.") }
        let expected = try identity(at: embedded)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileIdentity(directory)?.owner == geteuid() else {
            throw bridgeError("The user's Input Methods folder is not a local owned directory.")
        }
        var info = stat()
        let exists = lstat(installed.path, &info) == 0
        var prior: Identity?
        if exists {
            guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid() else {
                throw bridgeError("Another item already occupies the caret helper's install path.")
            }
            let previous = try identity(at: installed)
            guard previous.team == expected.team else { throw bridgeError("Another developer owns the installed caret helper.") }
            if previous.hash == expected.hash { return }
            prior = previous
            // A service may have relaunched while the previous process was exiting.
            guard try checkRunningCopies(quitForUpdate: false).isEmpty else { throw restartRequired }
        } else if errno != ENOENT {
            throw posixError()
        }
        let staging = directory.appendingPathComponent(".InputDolmeng-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { if pending == nil { try? fm.removeItem(at: staging) } }
        let copy = staging.appendingPathComponent(name)
        try fm.copyItem(at: embedded, to: copy)
        let staged = try identity(at: copy)
        guard staged.hash == expected.hash else { throw bridgeError("The staged caret helper's signature changed.") }
        let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
        if let prior, FileIdentity(installed) != prior.file {
            throw bridgeError("The installed caret helper changed during staging.")
        }
        guard renamex_np(copy.path, installed.path, flags) == 0 else { throw posixError() }
        if let prior { pending = PendingUpdate(staging: staging, old: prior, new: staged) }
    }

    func commitUpdate() throws {
        guard let pending else { interrupted = nil; return }
        guard try identity(at: installed) == pending.new else {
            throw bridgeError("The installed caret helper changed during activation.")
        }
        interrupted = nil
        discardBackup(pending, matching: pending.old)
    }

    func rollbackUpdate() throws {
        guard let pending else { return }
        let previous = pending.staging.appendingPathComponent(name)
        // Never overwrite another process's replacement. Keep the verified
        // previous bundle available for recovery if the swap cannot be undone.
        guard installed.standardizedFileURL.resolvingSymlinksInPath() == installed.standardizedFileURL,
              (try? identity(at: installed)) == pending.new,
              (try? identity(at: previous)) == pending.old,
              renamex_np(previous.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw bridgeError("Could not restore the previous caret helper. Its backup is in " + pending.staging.path + ".")
        }
        discardBackup(pending, matching: pending.new)
    }

    private func discardBackup(_ update: PendingUpdate, matching expected: Identity) {
        pending = nil
        let backup = update.staging.appendingPathComponent(name)
        guard (try? identity(at: backup)) == expected else { return }
        try? fm.removeItem(at: backup)
        // Never recursively remove anything added to this directory by another process.
        rmdir(update.staging.path)
    }
}
