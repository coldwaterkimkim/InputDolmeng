import AppKit
import Carbon

private final class DisplayLayoutWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class DisplayPreviewCanvasView: NSView {
    override var isFlipped: Bool {
        false
    }
}

private final class DisplayIndicatorTokenView: NSView {
    var indicatorID: String = ""
    var onDragChanged: ((String, CGPoint) -> Void)?
    var onDragEnded: ((String, CGPoint) -> Void)?
    var onNudge: ((String, CGPoint) -> Void)?

    private let numberLabel = NSTextField(labelWithString: "")
    private var dragOffset = CGPoint.zero
    private var dragStart: CGPoint?
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = frameRect.width / 2
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("선택한 뒤 방향키로 1pt, Shift와 방향키로 10pt씩 옮겨.")
        numberLabel.setAccessibilityElement(false)

        numberLabel.alignment = .center
        numberLabel.font = .systemFont(ofSize: 11, weight: .bold)
        numberLabel.textColor = .labelColor
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(numberLabel)

        NSLayoutConstraint.activate([
            numberLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            numberLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(index: Int, origin: CGPoint) {
        if numberLabel.stringValue != "\(index)" {
            numberLabel.stringValue = "\(index)"
            setAccessibilityLabel("표시기 \(index)")
        }
        setAccessibilityValue("X \(Int(origin.x.rounded())), Y \(Int(origin.y.rounded()))")
    }

    override var acceptsFirstResponder: Bool { true }

    override func accessibilityPerformPress() -> Bool {
        window?.makeFirstResponder(self) == true
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        layer?.borderWidth = 4
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        layer?.borderWidth = 2
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch Int(event.keyCode) {
        case kVK_LeftArrow: onNudge?(indicatorID, CGPoint(x: -step, y: 0))
        case kVK_RightArrow: onNudge?(indicatorID, CGPoint(x: step, y: 0))
        case kVK_DownArrow: onNudge?(indicatorID, CGPoint(x: 0, y: -step))
        case kVK_UpArrow: onNudge?(indicatorID, CGPoint(x: 0, y: step))
        case kVK_Tab:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
        default: super.keyDown(with: event)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The number label and the rim are one drag target.
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let superview else { return }
        window?.makeFirstResponder(self)
        let location = superview.convert(event.locationInWindow, from: nil)
        dragStart = location
        didDrag = false
        dragOffset = CGPoint(x: location.x - frame.midX, y: location.y - frame.midY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let superview, let dragStart else { return }
        let location = superview.convert(event.locationInWindow, from: nil)
        guard didDrag || hypot(location.x - dragStart.x, location.y - dragStart.y) >= 2 else { return }
        didDrag = true
        onDragChanged?(indicatorID, CGPoint(x: location.x - dragOffset.x, y: location.y - dragOffset.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            didDrag = false
        }
        guard let superview, didDrag else { return }
        let location = superview.convert(event.locationInWindow, from: nil)
        onDragEnded?(indicatorID, CGPoint(x: location.x - dragOffset.x, y: location.y - dragOffset.y))
    }
}

final class DisplayIndicatorLayoutWindowController: NSWindowController, NSWindowDelegate {
    var onWindowWillClose: (() -> Void)?

    private enum Constants {
        static let previewMaxWidth: CGFloat = 720
        static let previewMaxHeight: CGFloat = 420
        static let tokenMinimumSize: CGFloat = 20
        static let tokenMaximumSize: CGFloat = 34
    }

    private let settingsStore: SettingsStore
    private let currentSnapshotProvider: () -> InputSourceSnapshot
    private let targetScreenFrame: CGRect
    private var settingsObserver: NSObjectProtocol?

    private let infoLabel = NSTextField(wrappingLabelWithString: "")
    private let previewCanvas = DisplayPreviewCanvasView(frame: .zero)
    private let closeButton = NSButton(title: "Done", target: nil, action: nil)
    private var tokenViews: [String: DisplayIndicatorTokenView] = [:]
    private var previewScale: CGFloat = 1

    init(targetScreenFrame: CGRect, settingsStore: SettingsStore, currentSnapshotProvider: @escaping () -> InputSourceSnapshot) {
        self.targetScreenFrame = targetScreenFrame
        self.settingsStore = settingsStore
        self.currentSnapshotProvider = currentSnapshotProvider

        let previewSize = Self.makePreviewSize(for: targetScreenFrame.size)
        let window = DisplayLayoutWindow(
            contentRect: NSRect(x: 0, y: 0, width: previewSize.width + 40, height: previewSize.height + 110),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Display Indicator Layout"
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false

        super.init(window: window)
        window.delegate = self
        buildUI(previewSize: previewSize)
        bindSettings()
        syncFromSettings()
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func showWindowAndActivate() {
        guard let window else { return }
        NSApp.setActivationPolicy(.accessory)
        NSApp.activateForSettings()
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        settingsStore.flushPendingChanges()
        NSApp.setActivationPolicy(.accessory)
        onWindowWillClose?()
    }

    func inputSourceDidChange() {
        syncFromSettings()
    }

    private func buildUI(previewSize: CGSize) {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false

        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.maximumNumberOfLines = 2
        infoLabel.preferredMaxLayoutWidth = previewSize.width
        infoLabel.stringValue = "원을 끌거나 선택한 뒤 방향키로 1pt, Shift와 방향키로 10pt씩 옮겨. 바로 저장돼."

        previewCanvas.wantsLayer = true
        previewCanvas.layer?.cornerRadius = 12
        previewCanvas.layer?.borderWidth = 1
        previewCanvas.layer?.borderColor = NSColor.separatorColor.cgColor
        previewCanvas.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        previewCanvas.translatesAutoresizingMaskIntoConstraints = false
        previewCanvas.widthAnchor.constraint(equalToConstant: previewSize.width).isActive = true
        previewCanvas.heightAnchor.constraint(equalToConstant: previewSize.height).isActive = true

        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\r"
        closeButton.target = self
        closeButton.action = #selector(handleClose)

        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        buttonRow.addArrangedSubview(NSView())
        buttonRow.addArrangedSubview(closeButton)

        root.addArrangedSubview(infoLabel)
        root.addArrangedSubview(previewCanvas)
        root.addArrangedSubview(buttonRow)
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
        ])
    }

    private func bindSettings() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .inputAwarenessSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, notification.object as? SettingsStore === self.settingsStore else { return }
            self.syncFromSettings()
        }
    }

    private func syncFromSettings() {
        window?.contentView?.layoutSubtreeIfNeeded()
        let settings = settingsStore.settings
        previewScale = previewCanvas.bounds.width / max(targetScreenFrame.width, 1)
        let indicators = settings.global.displayIndicators

        syncTokenViews(indicators: indicators)

        let metrics = currentLayoutMetrics()
        for (index, indicator) in indicators.enumerated() {
            guard let tokenView = tokenViews[indicator.id] else { continue }
            let previewOrigin = logicalPreviewOrigin(for: indicator, indicatorSize: metrics.indicatorSize)
            tokenView.configure(index: index + 1, origin: CGPoint(x: previewOrigin.x / previewScale, y: previewOrigin.y / previewScale))
            let tokenFrame = visualTokenFrame(
                fromLogicalPreviewOrigin: previewOrigin,
                scaledIndicatorSize: metrics.scaledIndicatorSize,
                tokenSize: metrics.tokenSize
            )
            tokenView.frame = tokenFrame
            tokenView.layer?.cornerRadius = metrics.tokenSize / 2
        }
    }

    private func syncTokenViews(indicators: [DisplayIndicatorPlacement]) {
        let activeIDs = Set(indicators.map(\.id))

        for (id, view) in tokenViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            tokenViews.removeValue(forKey: id)
        }

        for indicator in indicators where tokenViews[indicator.id] == nil {
            let tokenView = DisplayIndicatorTokenView(frame: .zero)
            tokenView.indicatorID = indicator.id
            tokenView.onDragChanged = { [weak self] indicatorID, center in
                self?.updateIndicator(indicatorID: indicatorID, previewCenter: center)
            }
            tokenView.onDragEnded = { [weak self] indicatorID, center in
                self?.updateIndicator(indicatorID: indicatorID, previewCenter: center)
                self?.settingsStore.flushPendingChanges()
            }
            tokenView.onNudge = { [weak self, weak tokenView] indicatorID, delta in
                guard let self, let tokenView else { return }
                let center = CGPoint(x: tokenView.frame.midX + delta.x * self.previewScale,
                                     y: tokenView.frame.midY + delta.y * self.previewScale)
                self.updateIndicator(indicatorID: indicatorID, previewCenter: center)
                self.settingsStore.flushPendingChanges()
            }
            previewCanvas.addSubview(tokenView)
            tokenViews[indicator.id] = tokenView
        }
    }

    private func updateIndicator(indicatorID: String, previewCenter: CGPoint) {
        let metrics = currentLayoutMetrics()
        let halfScaledWidth = metrics.scaledIndicatorSize.width / 2
        let halfScaledHeight = metrics.scaledIndicatorSize.height / 2
        let maxX = max(0, previewCanvas.bounds.width - metrics.scaledIndicatorSize.width)
        let maxY = max(0, previewCanvas.bounds.height - metrics.scaledIndicatorSize.height)

        let previewOrigin = CGPoint(
            x: min(max(previewCenter.x - halfScaledWidth, 0), maxX),
            y: min(max(previewCenter.y - halfScaledHeight, 0), maxY)
        )

        let actualOrigin = CGPoint(
            x: round(previewOrigin.x / max(previewScale, 0.0001)),
            y: round(previewOrigin.y / max(previewScale, 0.0001))
        )

        guard let current = settingsStore.settings.global.displayIndicators.first(where: { $0.id == indicatorID }) else { return }
        let previous = logicalPreviewOrigin(for: current, indicatorSize: metrics.indicatorSize)
        guard actualOrigin.x != round(previous.x / previewScale) ||
              actualOrigin.y != round(previous.y / previewScale) else { return }

        settingsStore.updatePlacementWhileDragging { global in
            guard let index = global.displayIndicators.firstIndex(where: { $0.id == indicatorID }) else { return }
            global.displayIndicators[index].originX = actualOrigin.x
            global.displayIndicators[index].originY = actualOrigin.y
            global.displayIndicators[index].referenceScreenWidth = Double(targetScreenFrame.width)
            global.displayIndicators[index].referenceScreenHeight = Double(targetScreenFrame.height)
            global.displayIndicators[index].edgeAnchor = nil
        }
    }

    private func currentLayoutMetrics() -> (indicatorSize: CGSize, scaledIndicatorSize: CGSize, tokenSize: CGFloat) {
        let snapshot = currentSnapshotProvider()
        let resolved = settingsStore.settings.resolvedIndicatorSettings(for: snapshot.state)
        let fitted = HaloView.settings(resolved, fittingIn: targetScreenFrame.size)
        let indicatorSize = HaloView.visualSize(for: fitted)
        let scaledIndicatorSize = CGSize(
            width: indicatorSize.width * previewScale,
            height: indicatorSize.height * previewScale
        )
        return (
            indicatorSize: indicatorSize,
            scaledIndicatorSize: scaledIndicatorSize,
            tokenSize: min(max(max(scaledIndicatorSize.width, scaledIndicatorSize.height), Constants.tokenMinimumSize), Constants.tokenMaximumSize)
        )
    }

    private func logicalPreviewOrigin(for indicator: DisplayIndicatorPlacement, indicatorSize: CGSize) -> CGPoint {
        let referenceScreenSize = DisplayIndicatorGeometry.referenceScreenSize(
            for: indicator,
            indicatorSize: indicatorSize,
            targetScreenSize: targetScreenFrame.size,
            candidateScreenSizes: NSScreen.screens.map { $0.frame.size },
            allIndicators: settingsStore.settings.global.displayIndicators
        )
        let screenOrigin = DisplayIndicatorGeometry.origin(
            for: indicator,
            targetScreenSize: targetScreenFrame.size,
            indicatorSize: indicatorSize,
            referenceScreenSize: referenceScreenSize
        )

        return CGPoint(
            x: screenOrigin.x * previewScale,
            y: screenOrigin.y * previewScale
        )
    }

    private func visualTokenFrame(
        fromLogicalPreviewOrigin origin: CGPoint,
        scaledIndicatorSize: CGSize,
        tokenSize: CGFloat
    ) -> CGRect {
        let insetX = (tokenSize - scaledIndicatorSize.width) / 2
        let insetY = (tokenSize - scaledIndicatorSize.height) / 2
        return CGRect(
            x: origin.x - insetX,
            y: origin.y - insetY,
            width: tokenSize,
            height: tokenSize
        )
    }

    @objc
    private func handleClose() {
        close()
    }

    static func newPlacement(
        among indicators: [DisplayIndicatorPlacement], screenSize: CGSize, indicatorSize: CGSize
    ) -> DisplayIndicatorPlacement {
        let scale = max(0.0001, makePreviewSize(for: screenSize).width / max(1, screenSize.width))
        let clearance = max(max(indicatorSize.width, indicatorSize.height), Constants.tokenMinimumSize / scale) + 4 / scale
        // A large badge may not fit twice. Keep its two editor handles independently draggable.
        let step = ceil(min(clearance, (Constants.tokenMaximumSize + 4) / scale))
        let screens = NSScreen.screens.map { $0.frame.size }
        let origins = indicators.map { indicator in
            let reference = DisplayIndicatorGeometry.referenceScreenSize(
                for: indicator, indicatorSize: indicatorSize, targetScreenSize: screenSize,
                candidateScreenSizes: screens, allIndicators: indicators
            )
            return DisplayIndicatorGeometry.origin(
                for: indicator, targetScreenSize: screenSize, indicatorSize: indicatorSize, referenceScreenSize: reference
            )
        }
        let center = CGPoint(x: round((screenSize.width - indicatorSize.width) / 2),
                             y: round((screenSize.height - indicatorSize.height) / 2))
        var best = center
        var bestDistance: CGFloat = -1
        let limit = Int(ceil(max(center.x, center.y) / step))
        // Search outward from the center. If the screen is crowded, prefer the largest remaining gap.
        for ring in 0...max(0, limit) {
            for y in -ring...ring {
                for x in -ring...ring where max(abs(x), abs(y)) == ring {
                    let candidate = CGPoint(x: center.x + CGFloat(x) * step,
                                            y: center.y + CGFloat(y) * step)
                    guard candidate.x >= 0, candidate.y >= 0,
                          candidate.x + indicatorSize.width <= screenSize.width,
                          candidate.y + indicatorSize.height <= screenSize.height else { continue }
                    let distance = origins.reduce(CGFloat.infinity) { nearest, origin in
                        min(nearest, max(abs(candidate.x - origin.x), abs(candidate.y - origin.y)))
                    }
                    if ring == 0 && distance >= clearance { return .centeredDefault() }
                    if distance > bestDistance {
                        best = candidate
                        bestDistance = distance
                    }
                }
            }
            if bestDistance >= clearance { break }
        }
        return DisplayIndicatorPlacement(
            originX: best.x, originY: best.y,
            referenceScreenWidth: screenSize.width, referenceScreenHeight: screenSize.height
        )
    }

    private static func makePreviewSize(for screenSize: CGSize) -> CGSize {
        guard screenSize.width > 0, screenSize.height > 0 else {
            return CGSize(width: 720, height: 405)
        }

        let widthScale = Constants.previewMaxWidth / screenSize.width
        let heightScale = Constants.previewMaxHeight / screenSize.height
        let scale = min(widthScale, heightScale)

        return CGSize(
            width: round(screenSize.width * scale),
            height: round(screenSize.height * scale)
        )
    }
}
