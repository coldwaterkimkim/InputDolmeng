import AppKit
import Carbon
import Darwin
import InputMethodKit

/// Only the currently active InputMethodKit session may publish a position.
private final class GeometryPublisher {
    static let shared = GeometryPublisher()
    private weak var active: InputDolmengCaretController?
    private var descriptor: Int32 = -1
    private var timer: Timer?
    private var lastSample: CaretTransport.Sample?
    private var lastSentAt: TimeInterval = 0
    private var expeditedUntil: TimeInterval = 0
    private var bundleID: String?

    func activate(_ controller: InputDolmengCaretController) {
        if active !== controller {
            clearPreviousSample()
            active = controller
            bundleID = nil
        }
        // Query the client after returning from its synchronous activation callback.
        schedule(in: 0)
    }

    func deactivate(_ controller: InputDolmengCaretController) {
        guard active === controller else { return }
        timer?.invalidate()
        timer = nil
        clearPreviousSample()
        active = nil
        bundleID = nil
        disconnect()
    }

    private func schedule(in delay: TimeInterval) {
        timer?.invalidate()
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.refresh() }
        next.tolerance = min(delay / 5, 0.02)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func refresh() {
        guard let active else { disconnect(); return }
        // When the app has closed its listener, no text-client IPC is performed.
        if descriptor < 0, !connectToApp() { schedule(in: 1); return }
        guard !IsSecureEventInputEnabled(), let client = active.client() else {
            clearPreviousSample()
            schedule(in: 0.3)
            return
        }
        if bundleID == nil { bundleID = client.bundleIdentifier() }
        guard let bundleID, bundleID == NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            clearPreviousSample()
            schedule(in: 0.3)
            return
        }

        let frame = insertionRect(client)
        let sample = CaretTransport.Sample(bundleID: bundleID, rect: frame.map {
            [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)]
        })
        let now = ProcessInfo.processInfo.systemUptime
        let changed = sample.bundleID != lastSample?.bundleID || sample.rect != lastSample?.rect
        if changed { expeditedUntil = now + 0.5 }
        if changed || now - lastSentAt >= 0.4 {
            if send(sample) { lastSample = sample; lastSentAt = now }
        }
        schedule(in: now < expeditedUntil ? 0.04 : 0.12)
    }

    private func insertionRect(_ client: IMKTextInput) -> CGRect? {
        let selection = client.selectedRange()
        let marked = client.markedRange()
        // The index accepted by the client is relative to the inline composition.
        // The documented zero index uses the current insertion position when there is none.
        var offset = 0
        if selection.location != NSNotFound {
            if marked.location != NSNotFound, marked.length > 0,
               selection.location >= marked.location,
               selection.location - marked.location <= marked.length {
                let relative = selection.location - marked.location
                guard selection.length <= marked.length - relative else { return nil }
                offset = relative + selection.length
            } else if selection.length > 0 {
                return nil
            }
        }

        var rect = CGRect.zero
        _ = client.attributes(forCharacterIndex: offset, lineHeightRectangle: &rect)
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width >= 0, rect.width <= 4, rect.height > 0, rect.height <= 1024 else { return nil }
        return rect
    }

    private func connectToApp() -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var enabled: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0,
              CaretTransport.withAddress({ Darwin.connect(fd, $0, $1) }) == 0,
              CaretTransport.verifyPeer(fd, identifiers: CaretTransport.hostIdentifiers) else {
            close(fd)
            return false
        }
        descriptor = fd
        return true
    }

    private func clearPreviousSample() {
        if let lastSample, lastSample.rect != nil {
            _ = send(CaretTransport.Sample(bundleID: lastSample.bundleID, rect: nil))
        }
        lastSample = nil
    }

    private func send(_ sample: CaretTransport.Sample) -> Bool {
        guard descriptor >= 0, var data = try? JSONEncoder().encode(sample) else { return false }
        data.append(10)
        let count = data.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
        guard count == data.count else { disconnect(); return false }
        return true
    }

    private func disconnect() {
        if descriptor >= 0 { close(descriptor); descriptor = -1 }
        lastSample = nil
    }
}

@objc(InputDolmengCaretController)
private final class InputDolmengCaretController: IMKInputController {
    override func recognizedEvents(_ sender: Any!) -> Int { 0 }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        GeometryPublisher.shared.activate(self)
    }

    override func deactivateServer(_ sender: Any!) {
        GeometryPublisher.shared.deactivate(self)
        super.deactivateServer(sender)
    }

    override func inputControllerWillClose() {
        GeometryPublisher.shared.deactivate(self)
        super.inputControllerWillClose()
    }
}

private final class PaletteDelegate: NSObject, NSApplicationDelegate {
    let server: IMKServer
    init?(bundle: Bundle) {
        guard let name = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
              let identifier = bundle.bundleIdentifier,
              let server = IMKServer(name: name, bundleIdentifier: identifier) else { return nil }
        self.server = server
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        server.paletteWillTerminate() ? .terminateNow : .terminateCancel
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
guard let delegate = PaletteDelegate(bundle: .main) else { exit(EXIT_FAILURE) }
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
