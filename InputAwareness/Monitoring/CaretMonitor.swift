import AppKit
import ApplicationServices
import Carbon

/// Publishes the foreground editor's insertion rectangle in Accessibility (Quartz) screen coordinates.
final class CaretMonitor {
    var onCaretChange: ((CGRect?) -> Void)?
    var onAccessibilityTrustChange: ((Bool) -> Void)?

    private var activationObserver: NSObjectProtocol?
    private var session: CaretSession?
    private var state = CaretMonitorState()
    private var lastRect: CGRect?

    func start() {
        guard activationObserver == nil else { return }
        state.start(trusted: AXIsProcessTrusted())
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.followFrontmostApp() }
        followFrontmostApp()
    }

    func stop() {
        guard activationObserver != nil || session != nil else { return }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        state.stop()
        replaceSession(with: nil)
    }

    /// Call on the main thread. Monotonic sample time is shared across processes on this Mac.
    func updateSupplementalCaret(bundleID: String, quartzRect: CGRect?, sampledAtUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard activationObserver != nil, let session,
              let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == session.pid,
              front.bundleIdentifier == bundleID || (quartzRect == nil && bundleID.isEmpty) else { return }
        session.submit(SupplementalCaret(rect: quartzRect, sampledAt: sampledAtUptime))
    }

    private func followFrontmostApp() {
        guard activationObserver != nil else { return }
        let front = NSWorkspace.shared.frontmostApplication
        if session?.pid != front?.processIdentifier {
            replaceSession(with: front)
        }
    }

    private func replaceSession(with app: NSRunningApplication?) {
        let version = state.nextSession()
        session?.stop()
        session = nil
        publish(nil)
        guard let app else { return }
        let newSession = CaretSession(app: app, reportTrust: { [weak self] trusted in
            DispatchQueue.main.async {
                guard let self, self.state.accept(trusted: trusted, from: version) else { return }
                self.onAccessibilityTrustChange?(trusted)
            }
        }) { [weak self] rect in
            DispatchQueue.main.async {
                guard let self, self.state.generation == version else { return }
                // AX can complete after the app switch but before the activation notification.
                guard rect == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == self.session?.pid else {
                    self.followFrontmostApp()
                    return
                }
                self.publish(rect)
            }
        }
        session = newSession
        newSession.start()
    }

    private func publish(_ rect: CGRect?) {
        guard lastRect != rect else { return }
        lastRect = rect
        onCaretChange?(rect)
    }

    deinit { stop() }
}

/// Keep the last delivered trust value across foreground sessions. Each new
/// worker reports its first reading, including a change during thread startup.
struct CaretMonitorState {
    private(set) var generation = 0
    private var lastTrust: Bool?

    mutating func start(trusted: Bool) { lastTrust = trusted }
    mutating func stop() { lastTrust = nil }

    mutating func nextSession() -> Int {
        generation += 1
        return generation
    }

    mutating func accept(trusted: Bool, from version: Int) -> Bool {
        guard version == generation, let lastTrust, trusted != lastTrust else { return false }
        self.lastTrust = trusted
        return true
    }
}

struct SupplementalCaret {
    let rect: CGRect?
    let sampledAt: TimeInterval
}

/// Accessibility IPC and its observer live on the same run loop. A stalled external editor
/// cannot block the menu bar, and no requests accumulate while one sample is in progress.
private final class CaretSession {
    let pid: pid_t
    private let runningApp: NSRunningApplication
    private let reportTrust: (Bool) -> Void
    private var lastTrust: Bool?
    private let deliver: (CGRect?) -> Void
    private let lifecycle = NSLock()
    private var runLoop: CFRunLoop?
    private var stopped = false
    private var incomingSample: SupplementalCaret?
    private var deliveryScheduled = false

    private let app: AXUIElement
    private var observer: AXObserver?
    private var timer: Timer?
    private var initialized = false
    private let resolver = CaretResolver()
    private var previousRect: CGRect?
    private var fastUpdatesUntil: TimeInterval = 0
    private let editorNotifications = [kAXSelectedTextChangedNotification, kAXValueChangedNotification]
    private let scrollNotifications = [kAXLayoutChangedNotification, kAXMovedNotification]
    private var scrollEditor: AXUIElement?

    init(app: NSRunningApplication, reportTrust: @escaping (Bool) -> Void, deliver: @escaping (CGRect?) -> Void) {
        pid = app.processIdentifier
        runningApp = app
        self.app = AXUIElementCreateApplication(app.processIdentifier)
        self.reportTrust = reportTrust
        self.deliver = deliver
    }

    func start() {
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()!
            lifecycle.lock()
            guard !stopped else { lifecycle.unlock(); return }
            runLoop = loop
            let hasPendingSample = incomingSample != nil
            lifecycle.unlock()

            autoreleasepool { refresh() }
            if hasPendingSample { receiveSupplemental() }
            CFRunLoopRun()
            timer?.invalidate()
            disconnect()
            lifecycle.lock()
            runLoop = nil
            lifecycle.unlock()
        }
        thread.name = "InputDolmeng.Caret"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() {
        lifecycle.lock()
        stopped = true
        let loop = runLoop
        lifecycle.unlock()
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
        }
    }

    func submit(_ sample: SupplementalCaret) {
        lifecycle.lock()
        guard !stopped, sample.sampledAt.isFinite, sample.sampledAt <= ProcessInfo.processInfo.systemUptime else {
            lifecycle.unlock()
            return
        }
        if sample.sampledAt >= (incomingSample?.sampledAt ?? 0) {
            incomingSample = sample
        }
        guard let loop = runLoop else { lifecycle.unlock(); return }
        let shouldWake = !deliveryScheduled
        deliveryScheduled = true
        lifecycle.unlock()
        if shouldWake {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in self?.receiveSupplemental() }
            CFRunLoopWakeUp(loop)
        }
    }

    private func receiveSupplemental() {
        lifecycle.lock()
        let sample = incomingSample
        incomingSample = nil
        deliveryScheduled = false
        lifecycle.unlock()
        guard let sample else { return }
        if resolver.receive(sample, now: ProcessInfo.processInfo.systemUptime) {
            schedule(after: 0)
        }
    }

    private func connect() {
        // A search update during IME commit can delay the focused-element reply
        // past 200 ms. Allow that request to finish on this session's AX thread.
        AXUIElementSetMessagingTimeout(app, CaretAccessibility.applicationTimeout)
        // Electron distributions can rename the framework (e.g. Codex). A packed
        // Electron renderer is another signal, independent of the app's name.
        let flags = CaretResolver.accessibilityAttributes(bundleURL: runningApp.bundleURL,
                                                          identifier: runningApp.bundleIdentifier)
        for flag in flags {
            if AXUIElementSetAttributeValue(app, flag as CFString, kCFBooleanTrue) == .success { break }
        }

        let created = AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            let session = Unmanaged<CaretSession>.fromOpaque(context).takeUnretainedValue()
            if notification as String == kAXLayoutChangedNotification || notification as String == kAXMovedNotification {
                // Layout notifications are also emitted for unrelated animations.
                // Only wake an editor already tracking a potentially clipped marker.
                if session.resolver.editor == element, let delay = session.resolver.scrollLayoutDelay() {
                    session.schedule(after: delay)
                }
                return
            }
            let isFocusEvent = notification as String == kAXFocusedUIElementChangedNotification ||
                notification as String == kAXFocusedWindowChangedNotification
            if isFocusEvent {
                session.resolver.focusWillChange(at: ProcessInfo.processInfo.systemUptime,
                    windowChanged: notification as String == kAXFocusedWindowChangedNotification)
            }
            session.noteMovement()
            session.schedule(after: isFocusEvent ? 0 : 0.01)
        }, &observer)
        if created == .success, let observer {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for notification in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                                 kAXSelectedTextChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
                AXObserverAddNotification(observer, app, notification as CFString, context)
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        noteMovement()
        initialized = true
    }

    private func disconnect() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        scrollEditor = nil
        initialized = false
    }

    private func schedule(after delay: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: delay)
        if let timer, timer.isValid {
            if deadline < timer.fireDate { timer.fireDate = deadline }
            return
        }
        let newTimer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            autoreleasepool { self?.refresh() }
        }
        timer = newTimer
        RunLoop.current.add(newTimer, forMode: .default)
    }

    private func refresh() {
        timer = nil
        let oldEditor = resolver.editor
        let trusted = AXIsProcessTrusted()
        if lastTrust != trusted {
            lastTrust = trusted
            if !trusted { disconnect() }
            reportTrust(trusted)
        }
        let available = trusted && !IsSecureEventInputEnabled()
        if available && !initialized { connect() }
        let rect = resolver.resolve(app: app, available: available)
        // The initial rectangle need not wait for notification registration IPC.
        if previousRect != rect {
            previousRect = rect
            if rect != nil { noteMovement() }
            deliver(rect)
        }
        if oldEditor != resolver.editor {
            observe(editorNotifications, from: oldEditor, to: resolver.editor)
            noteMovement()
        }
        let nextScrollEditor = resolver.scrollObservationTarget(previous: scrollEditor)
        if nextScrollEditor != scrollEditor {
            observe(scrollNotifications, from: scrollEditor, to: nextScrollEditor)
            scrollEditor = nextScrollEditor
        }
        // A focus notification can precede the renderer exposing its editor.
        // Poll briefly through that gap, then slow down for idle non-text controls.
        let moving = ProcessInfo.processInfo.systemUptime < fastUpdatesUntil
        schedule(after: resolver.nextInterval(moving: moving))
    }

    private func noteMovement() {
        fastUpdatesUntil = ProcessInfo.processInfo.systemUptime + 0.32
    }

    private func observe(_ names: [String], from old: AXUIElement?, to new: AXUIElement?) {
        guard let observer else { return }
        if let old {
            for name in names { AXObserverRemoveNotification(observer, old, name as CFString) }
        }
        if let new {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in names { AXObserverAddNotification(observer, new, name as CFString, context) }
        }
    }
}

/// The resolver uses only flags, ranges and geometry. Never request the editor's text.
class CaretAccessibility {
    static let applicationTimeout: Float = 0.30

    func configure(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, 0.2)
    }

    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    func attributes(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef]? {
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
        if status == .notImplemented {
            return names.map { attribute(element, $0) ?? NSNull() }
        }
        guard status == .success,
              let result = values as? [CFTypeRef], result.count == names.count else { return nil }
        return result
    }

    func parameter(_ element: AXUIElement, _ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &value) == .success
            ? value : nil
    }

    func firstChild(_ element: AXUIElement) -> AXUIElement? {
        var children: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 1, &children) == .success
        else { return nil }
        return (children as? [AXUIElement])?.first
    }

    func hit(_ app: AXUIElement, at point: CGPoint) -> AXUIElement? {
        var result: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &result) == .success
        else { return nil }
        return result
    }

    // A counter change only requests a new AX reading. No event tap, event
    // payload, pointer location or typing data is required.
    func scrollCount() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .scrollWheel)
    }

    func writable(_ element: AXUIElement, _ name: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &result) == .success && result.boolValue
    }
}

/// All state below belongs to one foreground session, on its AX thread.
final class CaretResolver {
    private let ax: CaretAccessibility
    private var focus: AXUIElement?
    private(set) var editor: AXUIElement?
    private var clips: [AXUIElement] = []
    private var parentGroup: AXUIElement?
    private var markerHit: MarkerHit?
    private var textCandidate = false
    private var measuredHeight: CGFloat?
    private var focusEvent: TimeInterval?
    private var sampleBoundary: TimeInterval
    private var sample: SupplementalCaret?
    private var needsSample = false
    private var previousIndex: Int?
    private var previousFieldFrame: CGRect?
    private enum LineCorrection { case none, oneLine, insetFirstLine }
    private var lineCorrection: LineCorrection = .none
    private var emptyAnchor: EmptyAnchor?
    private var lastExact = false
    private var retryDelay: TimeInterval?

    private struct MarkerHit {
        let target: AXUIElement
        let point: CGPoint
        let container: CGRect
        let caret: CGRect
        var scrollCount: UInt32 = 0
        var obstruction: AXUIElement?
        var hidden = false
    }

    // A duplicate Chromium focus notification is emitted after the first IMK
    // report. Only a proven empty caret can retain its still-fresh sample.
    private struct EmptyAnchor: Equatable {
        let window: AXUIElement
        let clips: [AXUIElement]
        let frames: [CGRect]
        let visibleLength: Int?
        let paragraph: CGRect?
        let count: Int
    }

    init(ax: CaretAccessibility = CaretAccessibility(), now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.ax = ax
        sampleBoundary = now
        focusEvent = now
    }

    static func accessibilityAttributes(bundleURL: URL?, identifier: String?) -> [String] {
        let enhanced = "AXEnhancedUserInterface"
        if identifier?.hasPrefix("com.google.Chrome") == true || identifier == "org.chromium.Chromium" {
            return [enhanced]
        }
        if let bundleURL, ["Contents/Frameworks/Electron Framework.framework", "Contents/Resources/app.asar"]
            .contains(where: { FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent($0).path) }) {
            return ["AXManualAccessibility", enhanced]
        }
        return []
    }

    func nextInterval(moving: Bool) -> TimeInterval {
        if let retryDelay { return retryDelay }
        if moving { return 0.032 }
        return editor != nil || textCandidate ? 0.25 : 1.2
    }

    func scrollLayoutDelay() -> TimeInterval? {
        guard let markerHit, markerHit.scrollCount != ax.scrollCount() else { return nil }
        return 0.016
    }

    // Subscribe only after observing overflow. Keep the subscription during
    // typing so each keystroke doesn't remove and reinstall two AX observers.
    func scrollObservationTarget(previous: AXUIElement?) -> AXUIElement? {
        guard let editor, markerHit != nil || previous == editor else { return nil }
        return editor
    }

    func focusWillChange(at time: TimeInterval, windowChanged: Bool = true) {
        // Record the event, not the end of the (possibly slow) AX query. A new
        // palette sample may already be waiting by the time the editor appears.
        // Multiple unobserved transitions may have left and returned to the
        // same field. In that case a matching final snapshot is insufficient.
        if windowChanged || emptyAnchor == nil || focusEvent != nil {
            emptyAnchor = nil
            invalidateSamples(before: time)
        }
        focusEvent = time
    }

    private func invalidateSamples(before time: TimeInterval) {
        sampleBoundary = max(sampleBoundary, time)
        if let sample, sample.sampledAt < sampleBoundary { self.sample = nil }
    }

    func receive(_ incoming: SupplementalCaret, now: TimeInterval) -> Bool {
        guard incoming.sampledAt >= sampleBoundary, incoming.sampledAt <= now,
              incoming.sampledAt >= (sample?.sampledAt ?? 0) else { return false }
        let changed = sample?.rect != incoming.rect
        let expired = sample.map { now - $0.sampledAt > 1 } ?? true
        sample = incoming
        // The palette can become ready even if AX missed a focus notification.
        return (needsSample && (changed || expired)) ||
            (editor == nil && changed && incoming.rect != nil)
    }

    func resolve(app: AXUIElement, available: Bool,
                 clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> CGRect? {
        let now = clock()
        needsSample = false
        textCandidate = false
        retryDelay = nil
        let previousHit = markerHit
        markerHit = nil
        let wasExact = lastExact
        lastExact = false
        let oldAnchor = emptyAnchor
        emptyAnchor = nil
        let event = focusEvent
        focusEvent = nil
        let focused = available ? element(ax.attribute(app, kAXFocusedUIElementAttribute)) : nil
        // Never cache eligibility just because AX kept the same object. A disabled
        // or read-only view can become editable (or secure) without a focus change.
        let field = focused.flatMap { editableField($0) }
        let current = field?.element
        let changed = focus != focused || editor != current
        if changed || event != nil {
            if changed || oldAnchor == nil { invalidateSamples(before: event ?? now) }
            focus = focused
            editor = current
            parentGroup = nil
            clips = current.map(clippingElements) ?? []
            measuredHeight = nil
            previousFieldFrame = nil
            previousIndex = nil
            lineCorrection = .none
        }
        guard available, let field else {
            invalidateSamples(before: now)
            return nil
        }

        guard let values = ax.attributes(field.element, Self.geometryAttributes) else {
            invalidateSamples(before: now)
            return nil
        }
        let box = frame(values)
        let ranges = values[3] as? [CFTypeRef]
        let otherSelection = ranges?.first.flatMap(range)
        let selected = range(values[2]) ?? otherSelection
        if (ranges?.count ?? 0) > 1 || (ranges?.count == 1 && otherSelection == nil) {
            invalidateSamples(before: now)
            return nil
        }
        if (previousIndex != nil && previousIndex != selected?.location) ||
            (previousFieldFrame != nil && box != previousFieldFrame) {
            invalidateSamples(before: now)
        }
        let stationary = previousIndex == selected?.location && previousFieldFrame == box
        previousIndex = selected?.location
        previousFieldFrame = box
        let count = (values[4] as? NSNumber)?.intValue
        var insertion = insertionRect(field, selection: selected, other: otherSelection, count: count, box: box) {
            marker, caret in
            guard stationary, field.canHaveScrollingLines, let box else { return true }
            return self.markerVisible(marker, caret: caret, field: field.element, box: box,
                                      app: app, previous: previousHit)
        }
        // Loss of marker geometry does not prove that a previously obscured
        // line scrolled back into view. IMK can still report the old position.
        if case .collapsed(nil) = insertion, stationary, let previousHit, previousHit.hidden {
            markerHit = previousHit
            insertion = .none
        }
        // Chromium's first hit after a wheel tick may be stale in either
        // direction. Consume the tick even if geometry is temporarily missing:
        // unrelated layout events must not keep waking the idle timer.
        if markerHit != nil {
            let count = ax.scrollCount()
            if let previousHit, previousHit.scrollCount != count { retryDelay = 0.032 }
            markerHit?.scrollCount = count
        }
        if case .collapsed(nil) = insertion, wasExact, !changed, event == nil,
           field.role == kAXTextFieldRole, let selected, selected.length == 0, let box {
            // The field editor can briefly omit range geometry during IME commit.
            // Check the current selection twice. Never keep drawing a cached rect.
            guard singleSelection(values[3], at: selected.location),
                  let same = element(ax.attribute(app, kAXFocusedUIElementAttribute)), same == focused,
                  let again = editableField(same), again.element == field.element, again.role == field.role,
                  again.subrole == field.subrole,
                  let retry = ax.attributes(again.element, Self.geometryAttributes), frame(retry) == box,
                  let range = range(retry[2]), range.location == selected.location, range.length == 0,
                  (retry[4] as? NSNumber)?.intValue == count, singleSelection(retry[3], at: range.location) else {
                invalidateSamples(before: now)
                return nil
            }
            insertion = insertionRect(again, selection: range, other: nil, count: count, box: box)
            if case .collapsed(nil) = insertion {
                retryDelay = 0.01
                invalidateSamples(before: now)
                return nil
            }
        }
        switch insertion {
        case .none:
            invalidateSamples(before: now)
            return nil
        case .exact(let rect), .insetFirstLine(let rect):
            if let event { invalidateSamples(before: event) }
            let viewport = viewportBounds(in: box)
            if case .insetFirstLine = insertion {
                // Do not mistake a clipped first row for a cell's interior padding.
                let visible = range(values[5])
                guard let box, !clips.isEmpty, viewport.fullyContains(box),
                      singleSelection(values[3], at: 0),
                      visible.map({ $0.location == 0 && $0.length == 0 }) ?? true else {
                    invalidateSamples(before: now)
                    return nil
                }
            }
            // A known offscreen caret must never be replaced by an older visible sample.
            guard viewport.contains(rect) else {
                invalidateSamples(before: now)
                return nil
            }
            // A newline as the first keystroke has no adjacent glyph. Only
            // remember this line convention after validating the entire field.
            if case .insetFirstLine = insertion { lineCorrection = .insetFirstLine }
            lastExact = true
            return rect
        case .unverified(let raw):
            if let event { invalidateSamples(before: event) }
            // A trailing newline may not have a glyph. Use this editor's
            // measured convention unless IMK independently confirms one of
            // the two candidates at the same x and line height.
            let shifted = raw.offsetBy(dx: 0, dy: raw.height)
            let viewport = viewportBounds(in: box)
            // An empty field proved only the position of its first row. Use
            // that weaker evidence solely for a trailing, glyphless insertion
            // while both possible rows and the entire field remain visible.
            let trailingInset = lineCorrection == .insetFirstLine && selected?.location == count &&
                field.role == kAXTextFieldRole && field.subrole != kAXSearchFieldSubrole
            let fallback = lineCorrection == .oneLine || trailingInset ? shifted : raw
            guard viewport.contains(fallback),
                  !trailingInset || (viewport.contains(raw) && box.map(viewport.fullyContains) == true) else {
                invalidateSamples(before: now)
                return nil
            }
            needsSample = true
            guard let rect = supplemental(in: viewport, now: clock()),
                  abs(rect.midX - raw.midX) <= 2, abs(rect.height - raw.height) <= 1 else { return fallback }
            if abs(rect.minY - raw.minY) <= 1 { return raw }
            if abs(rect.minY - shifted.minY) <= 1 { return shifted }
            return fallback
        case .collapsed(let estimate):
            needsSample = true
            let atStart = selected?.location == 0 && selected?.length == 0 && singleSelection(values[3], at: 0)
            let empty = atStart && (count == 0 || (count == 1 && estimate != nil))
            let viewport = viewportBounds(in: box, rememberFrames: empty)
            if let estimate, !viewport.complete || !viewport.contains(estimate) {
                invalidateSamples(before: now)
                return nil
            }
            let visible = range(values[5])
            if empty, let count, viewport.complete,
               visible.map({ $0.location == 0 && $0.length >= 0 && $0.length <= count }) ?? true,
               let window = element(ax.attribute(app, kAXFocusedWindowAttribute)) {
                emptyAnchor = EmptyAnchor(window: window, clips: clips, frames: viewport.frames,
                                          visibleLength: visible?.length, paragraph: estimate, count: count)
            }
            if let event, changed || emptyAnchor == nil || emptyAnchor != oldAnchor {
                invalidateSamples(before: event)
            } else if oldAnchor != nil && emptyAnchor != oldAnchor {
                invalidateSamples(before: now)
            }
            // A slow AX reply can cross the helper's expiry boundary.
            guard let rect = supplemental(in: viewport, now: clock()) else { return estimate }
            // A fresh line box is stronger evidence than a delayed IMK sample
            // from the previous paragraph or scroll position.
            if let estimate, abs(rect.midY - estimate.midY) > estimate.height / 2 { return estimate }
            return rect
        }
    }

    private func singleSelection(_ value: CFTypeRef, at index: Int) -> Bool {
        guard let selections = value as? [CFTypeRef], !selections.isEmpty else { return true }
        guard selections.count == 1, let r = range(selections[0]) else { return false }
        return r.location == index && r.length == 0
    }

    private func supplemental(in viewport: Viewport, now: TimeInterval) -> CGRect? {
        guard let sample, sample.sampledAt >= sampleBoundary, sample.sampledAt <= now,
              now - sample.sampledAt <= 1, let rect = sample.rect, Self.isCaret(rect),
              viewport.complete, viewport.contains(rect) else { return nil }
        return rect
    }

    private struct Field {
        let element: AXUIElement
        let role: String?
        let subrole: String?

        // A wrapping title may be a text field. Geometry and a verified
        // marker must still demonstrate overflow before any hit checks.
        var canHaveScrollingLines: Bool {
            role == kAXTextAreaRole || (role == kAXTextFieldRole && subrole != kAXSearchFieldSubrole)
        }
    }

    private static let eligibilityAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, "AXEditable", "AXEditableAncestor",
        "AXProtectedContent"
    ]
    private static let geometryAttributes = [
        kAXPositionAttribute, kAXSizeAttribute, kAXSelectedTextRangeAttribute,
        kAXSelectedTextRangesAttribute, kAXNumberOfCharactersAttribute, kAXVisibleCharacterRangeAttribute
    ]

    private func editableField(_ focused: AXUIElement) -> Field? {
        if focus != focused { ax.configure(focused) }
        guard var values = ax.attributes(focused, Self.eligibilityAttributes) else { return nil }
        let ancestor = element(values[4])
        let field = ancestor ?? focused
        if field != focused {
            guard allowed(values) else { return nil }
            if editor != field { ax.configure(field) }
            guard let parent = ax.attributes(field, Self.eligibilityAttributes) else { return nil }
            values = parent
        }
        let role = values[0] as? String
        let isText = role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole
        textCandidate = isText || ancestor != nil
        guard allowed(values) else { return nil }
        if let editable = values[3] as? NSNumber {
            guard editable.boolValue else { return nil }
        } else if ancestor == nil {
            guard isText,
                  ax.writable(field, kAXValueAttribute) || ax.writable(field, kAXSelectedTextAttribute)
            else { return nil }
        }
        return Field(element: field, role: role, subrole: values[1] as? String)
    }

    private func allowed(_ values: [CFTypeRef]) -> Bool {
        values[1] as? String != kAXSecureTextFieldSubrole &&
            (values[2] as? NSNumber)?.boolValue != false && (values[5] as? NSNumber)?.boolValue != true
    }

    private enum Insertion {
        case exact(CGRect)
        case insetFirstLine(CGRect)
        case unverified(CGRect)
        case collapsed(estimate: CGRect?)
        case none
    }

    private func insertionRect(_ info: Field, selection: CFRange?, other: CFRange?,
                               count: Int?, box: CGRect?,
                               visible: (AXTextMarker, CGRect) -> Bool = { _, _ in true }) -> Insertion {
        let field = info.element
        if let selection {
            guard selection.location >= 0, selection.length >= 0 else { return .none }
            if let other, other.length < 0 || other.location < 0 ||
                (other.length > 0 && (selection.location != other.location || selection.length != other.length)) {
                return .none
            }
            if selection.length > 0 {
                // A provisional syllable is sometimes selected. The marked endpoint
                // is safe, a regular selection (or a stale helper sample) is not.
                guard let marked = markerRange(ax.attribute(field, "AXTextInputMarkedTextMarkerRange")) else { return .none }
                let end = AXTextMarkerRangeCopyEndMarker(marked)
                guard !CFEqual(AXTextMarkerRangeCopyStartMarker(marked), end) else { return .none }
                let collapsed = AXTextMarkerRangeCreate(nil, end, end)
                return bounds(field, "AXBoundsForTextMarkerRange", collapsed).map(Insertion.exact) ?? .none
            }
            var r = selection
            if let value = AXValueCreate(.cfRange, &r),
               let caret = bounds(field, kAXBoundsForRangeParameterizedAttribute, value) {
                return verifiedCaret(info, at: selection.location, count: count, box: box, caret: caret)
            }
        }

        // Some web views omit AXSelectedTextRange and only expose text markers.
        guard let markers = markerRange(ax.attribute(field, "AXSelectedTextMarkerRange")) else {
            // An empty, editable control cannot have a non-empty selection.
            // Still require fresh IMK geometry within every clipping ancestor.
            if selection?.location == 0, count == 1, info.role == kAXTextAreaRole,
               let first = ax.firstChild(field), let estimate = emptyLine(first, in: field) {
                return .collapsed(estimate: estimate)
            }
            return selection != nil || count == 0 ? .collapsed(estimate: nil) : .none
        }
        if !CFEqual(AXTextMarkerRangeCopyStartMarker(markers), AXTextMarkerRangeCopyEndMarker(markers)) {
            let length = ax.parameter(field, "AXLengthForTextMarkerRange", markers) as? NSNumber
            guard length?.intValue == 0 else { return .none }
        }
        let end = AXTextMarkerRangeCopyEndMarker(markers)
        if let rect = bounds(field, "AXBoundsForTextMarkerRange", markers) {
            return visible(end, rect) ? .exact(rect) : .none
        }
        let line = emptyParagraph(field, markers: markers, atStart: selection?.location == 0)
        if let line, !visible(end, line) { return .none }
        return .collapsed(estimate: line)
    }

    // A web editor can retain the same marker bounds and visible range when
    // its parent scrolls. Only trust a hit test that previously resolved to
    // this exact marker element. Chromium's first hit can lag a scroll.
    private func markerVisible(_ marker: AXTextMarker, caret: CGRect, field: AXUIElement, box: CGRect,
                               app: AXUIElement, previous: MarkerHit?) -> Bool {
        guard let parentGroup, box.height > 2 * caret.height else { return true }
        func unresolved() -> Bool {
            if let previous, previous.hidden, previous.caret == caret {
                markerHit = previous
                return false
            }
            return true
        }
        guard let container = frame(parentGroup) else { return unresolved() }
        guard box.height > container.height + caret.height,
              container.contains(CGPoint(x: caret.midX, y: caret.midY)) else { return true }
        guard let target = element(ax.parameter(field, "AXUIElementForTextMarker", marker)),
              let line = frame(target) else { return unresolved() }
        guard target != field, line.width >= 2, line.height > 0,
              line.height < 2 * caret.height, caret.midY >= line.minY, caret.midY <= line.maxY,
              caret.midX >= line.minX - 1, caret.midX <= line.maxX + 1 else { return unresolved() }
        let point = CGPoint(x: min(line.maxX - 1, max(line.minX + 1, caret.midX)), y: line.midY)
        let hit = ax.hit(app, at: point)
        if hit == target {
            markerHit = MarkerHit(target: target, point: point, container: container, caret: caret)
            return true
        }
        guard var prior = previous, prior.target == target, prior.point == point,
              prior.container == container else { return true }
        if let hit, hit != field, hit != parentGroup,
           ax.attribute(hit, kAXSubroleAttribute) as? String == "AXEmptyGroup",
           frame(hit)?.contains(container) == true {
            if prior.obstruction == hit { prior.hidden = true }
            else if !prior.hidden { retryDelay = 0.032 }
            prior.obstruction = hit
        } else {
            prior.obstruction = nil
        }
        markerHit = prior
        return !prior.hidden
    }

    private func verifiedCaret(_ info: Field, at index: Int, count: Int?, box: CGRect?, caret: CGRect) -> Insertion {
        // Standard AppKit insertion ranges have zero width. Keep nonzero WebKit
        // caret geometry unchanged; those ranges already include a painted line.
        guard caret.width == 0, info.role == kAXTextFieldRole || info.role == kAXTextAreaRole ||
                info.role == kAXComboBoxRole else { return .exact(caret) }
        let shifted = caret.offsetBy(dx: 0, dy: caret.height)
        if let box, box.height + 1 >= caret.height,
           caret.midX >= box.minX - 1, caret.midX <= box.maxX + 1 {
            // Search fields scroll their text horizontally without moving the
            // insertion x. A neighboring glyph's x can be unscrolled/absent.
            let singleLine = info.subrole == kAXSearchFieldSubrole ||
                (info.role == kAXTextFieldRole && abs(box.height - caret.height) <= 3)
            if singleLine {
                if abs(box.midY - shifted.midY) <= 1 { return .exact(shifted) }
                if abs(box.midY - caret.midY) <= 1 { return .exact(caret) }
            }
            // An empty multiline editor has no adjacent glyph. The standard
            // AppKit insertion range ends at the editor's first visible edge.
            if index == 0 && count == 0 && abs(box.minY - caret.maxY) <= 1 {
                lineCorrection = .oneLine
                return .exact(shifted)
            }
            // A wrapping text field can have an inset first line. Its empty
            // range straddles the top edge but is centered outside the cell.
            // Require space for two complete lines starting at that inset.
            if info.role == kAXTextFieldRole, !singleLine, index == 0, count == 0,
               caret.midY < box.minY - Viewport.tolerance, caret.maxY > box.minY,
               caret.midX >= box.minX, caret.midX <= box.maxX,
               shifted.maxY + caret.height <= box.maxY {
                return .insetFirstLine(shifted)
            }
        }
        guard let count, index <= count, count > 0 else { return .exact(caret) }
        // Use the glyph on the insertion boundary. At a soft wrap, the adjacent
        // row's glyph is not evidence unless its edge also matches this x.
        for i in [index - 1, index] where i >= 0 && i < count {
            var range = CFRange(location: i, length: 1)
            var glyph = CGRect.zero
            guard let value = AXValueCreate(.cfRange, &range),
                  unpack(ax.parameter(info.element, kAXBoundsForRangeParameterizedAttribute, value),
                         .cgRect, into: &glyph),
                  glyph.height > 0, glyph.width > 0,
                  min(abs(glyph.minX - caret.midX), abs(glyph.maxX - caret.midX)) <= 1 else { continue }
            if abs(glyph.minY - caret.minY) <= 1 {
                lineCorrection = .none
                return .exact(caret)
            }
            if abs(glyph.minY - shifted.minY) <= 1 {
                lineCorrection = .oneLine
                return .exact(shifted)
            }
        }
        return .unverified(caret)
    }

    private func emptyParagraph(_ field: AXUIElement, markers: AXTextMarkerRange, atStart: Bool) -> CGRect? {
        let start = AXTextMarkerRangeCopyStartMarker(markers)
        var paragraph = element(ax.parameter(field, "AXUIElementForTextMarker", start))
        if paragraph == nil || paragraph == field {
            guard atStart else { return nil }
            paragraph = ax.firstChild(field)
        }
        guard let paragraph else { return nil }
        return emptyLine(paragraph, in: field)
    }

    private func emptyLine(_ paragraph: AXUIElement, in field: AXUIElement) -> CGRect? {
        guard ax.attribute(paragraph, kAXSubroleAttribute) as? String == "AXEmptyGroup",
              element(ax.attribute(paragraph, kAXParentAttribute)) == field,
              let line = frame(paragraph), line.height > 0, line.width > 0 else { return nil }
        // A direct empty paragraph (including ProseMirror) has its own line box.
        // Use it until this editor exposes actual text metrics or IMK geometry.
        let height = min(line.height, measuredHeight ?? line.height)
        return CGRect(x: line.minX, y: line.minY + ((line.height - height) / 2).rounded(), width: 0, height: height)
    }

    private func clippingElements(_ field: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var node = field
        for _ in 0..<24 {
            guard let parent = element(ax.attribute(node, kAXParentAttribute)), parent != node else { break }
            ax.configure(parent)
            let role = ax.attribute(parent, kAXRoleAttribute) as? String
            if node == field && role == kAXGroupRole { parentGroup = parent }
            if role == kAXScrollAreaRole || role == "AXWebArea" || role == kAXWindowRole {
                result.append(parent)
            }
            if role == kAXWindowRole { break }
            node = parent
        }
        return result
    }

    private struct Viewport {
        static let tolerance: CGFloat = 1
        var frame = CGRect.infinite
        var complete = true
        var frames: [CGRect] = []

        mutating func intersect(_ clip: CGRect?, record: Bool) {
            guard let clip else { complete = false; return }
            guard clip.width > 0, clip.height > 0 else { frame = .null; return }
            if record { frames.append(clip) }
            frame = frame.intersection(clip.insetBy(dx: -Self.tolerance, dy: -Self.tolerance))
        }

        func contains(_ caret: CGRect) -> Bool {
            frame.contains(CGPoint(x: caret.midX, y: caret.midY))
        }

        func fullyContains(_ box: CGRect) -> Bool {
            // Undo the one-point tolerance used for measured caret centers.
            complete && !frame.isNull && frame.insetBy(dx: Self.tolerance, dy: Self.tolerance).contains(box)
        }
    }

    private func viewportBounds(in box: CGRect?, rememberFrames: Bool = false) -> Viewport {
        var viewport = Viewport()
        viewport.intersect(box, record: rememberFrames)
        for clip in clips where !viewport.frame.isNull { viewport.intersect(frame(clip), record: rememberFrames) }
        return viewport
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let values = ax.attributes(element, [kAXPositionAttribute, kAXSizeAttribute]) else { return nil }
        return frame(values)
    }

    private func frame(_ values: [CFTypeRef]) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard unpack(values[0], .cgPoint, into: &point), unpack(values[1], .cgSize, into: &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width >= 0, size.height >= 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func isCaret(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.height.isFinite &&
        rect.size.height > 0 && rect.size.height <= 1024 && rect.size.width >= 0 && rect.size.width <= 4
    }

    private func bounds(_ field: AXUIElement, _ name: String, _ arg: CFTypeRef) -> CGRect? {
        var rect = CGRect.zero
        guard unpack(ax.parameter(field, name, arg), .cgRect, into: &rect), Self.isCaret(rect) else { return nil }
        measuredHeight = rect.height
        return rect
    }

    private func range(_ value: CFTypeRef?) -> CFRange? {
        var result = CFRange()
        return unpack(value, .cfRange, into: &result) ? result : nil
    }

    private func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func markerRange(_ value: CFTypeRef?) -> AXTextMarkerRange? {
        guard let value, CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        return (value as! AXTextMarkerRange)
    }

    private func unpack<T>(_ value: CFTypeRef?, _ type: AXValueType, into output: inout T) -> Bool {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        let wrapped = value as! AXValue
        guard AXValueGetType(wrapped) == type else { return false }
        return withUnsafeMutablePointer(to: &output) { AXValueGetValue(wrapped, type, $0) }
    }
}
