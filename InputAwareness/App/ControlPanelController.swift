import AppKit
import ApplicationServices
import Carbon
import UniformTypeIdentifiers

extension NSApplication {
    func activateForSettings() {
        if #available(macOS 14.0, *) {
            activate()
        } else {
            activate(ignoringOtherApps: true)
        }
    }
}

private final class ControlPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// Each owner accepts only its latest result. File work is serialized across
// windows, while control state and cancellation stay on the main thread.
private final class SettingsAssetTask {
    private static let queue = DispatchQueue(label: "InputAwareness.settings.assets", qos: .userInitiated)
    private var pending: DispatchWorkItem?
    private var revision = 0
    var isRunning: Bool { pending != nil }

    func start<Value>(_ load: @escaping () -> Value, completion: @escaping (Value) -> Void) {
        cancel()
        let request = revision
        let item = DispatchWorkItem { [weak self] in
            let value = load()
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.revision else { return }
                self.pending = nil
                completion(value)
            }
        }
        pending = item
        Self.queue.async(execute: item)
    }

    func cancel() {
        revision += 1
        pending?.cancel()
        pending = nil
    }

    deinit { pending?.cancel() }
}

private enum PanelLayout {
    static let labelWidth: CGFloat = 100
    static let sliderWidth: CGFloat = 170
    static let popupWidth: CGFloat = 180
    static let rowSpacing: CGFloat = 8

    static func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
        return label
    }

    static func makeInlineLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = .tertiaryLabelColor
        return label
    }

    static func makeRow(label: String, content: NSView) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = rowSpacing

        row.addArrangedSubview(makeLabel(label))
        row.addArrangedSubview(content)
        row.addArrangedSubview(NSView())
        return row
    }

    static func makeSliderRow(label: String, slider: NSSlider, valueLabel: NSTextField) -> NSStackView {
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: sliderWidth).isActive = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = rowSpacing
        row.addArrangedSubview(makeLabel(label))
        row.addArrangedSubview(slider)
        row.addArrangedSubview(valueLabel)
        return row
    }

    static func makeSeparator() -> NSBox {
        let separator = NSBox()
        separator.boxType = .separator
        return separator
    }

    static func makeSectionBox(title: String) -> (box: NSBox, stack: NSStackView) {
        let box = NSBox()
        box.title = title
        box.titleFont = .systemFont(ofSize: 12, weight: .semibold)
        box.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let contentView = box.contentView {
            contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: contentView.topAnchor),
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
        }

        return (box, stack)
    }
}

private final class SourceWorkspaceSection: NSObject, NSTextFieldDelegate {
    let view = NSStackView()
    var onLayoutChanged: (() -> Void)?
    var onPreviewChanged: (() -> Void)?

    private let source: InputSourceState
    private let titleText: String
    private let assetStore: ImageAssetStore
    private let importTask = SettingsAssetTask()
    private let previewTask = SettingsAssetTask()
    private let recipeTask = SettingsAssetTask()
    private var recipe: BadgeRecipeSnapshot?
    private var hasEditedDraft = false
    private let onUpdate: (@escaping (inout SourceIndicatorOverride) -> Void) -> Void

    private let disclosureButton = NSButton(title: "", target: nil, action: nil)
    private let activeTag = NSTextField(labelWithString: " ACTIVE ")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let detailStack = NSStackView()

    private let showSwitch = NSButton(checkboxWithTitle: "Show Indicator", target: nil, action: nil)
    private let stylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let assetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let uploadButton = NSButton(title: "Import PNG…", target: nil, action: nil)
    private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
    private let previewImageView = NSImageView(frame: .zero)
    private let assetPathLabel = NSTextField(wrappingLabelWithString: "")
    private let badgeTextField = NSTextField(string: "")
    private let badgeLengthHint = NSTextField(labelWithString: "문구는 12자까지 입력할 수 있어.")
    private let badgeBackgroundWell = NSColorWell(frame: .zero)
    private let badgeTextWell = NSColorWell(frame: .zero)
    private let badgeFontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let badgeStrokeWidthSlider = NSSlider(value: 4, minValue: 0, maxValue: 10, target: nil, action: nil)
    private let badgeStrokeWidthValueLabel = NSTextField(labelWithString: "4")
    private let badgeTextWeightSlider = NSSlider(value: 0, minValue: -0.8, maxValue: 0.8, target: nil, action: nil)
    private let badgeTextWeightValueLabel = NSTextField(labelWithString: "Regular")
    private let badgeCornerRadiusSlider = NSSlider(value: 6, minValue: 0, maxValue: 18, target: nil, action: nil)
    private let badgeCornerRadiusValueLabel = NSTextField(labelWithString: "6")
    private let badgePreviewImageView = NSImageView(frame: .zero)
    private let generateBadgeButton = NSButton(title: "Generate & Use", target: nil, action: nil)
    private let sizeSlider = NSSlider(
        value: 18,
        minValue: IndicatorSizePolicy.minimum,
        maxValue: IndicatorSizePolicy.sliderMaximum,
        target: nil,
        action: nil
    )
    private let sizeValueLabel = NSTextField(string: "18")
    private let opacitySlider = NSSlider(value: 1.0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let opacityValueLabel = NSTextField(labelWithString: "1.00")
    private let colorWell = NSColorWell(frame: .zero)
    private let resetButton = NSButton(title: "Reset This Source", target: nil, action: nil)

    private var currentGlobal = AppSettings.defaultGlobalSettings()
    private var currentSettings = SourceIndicatorOverride()
    private var currentUploadedAssets: [UploadedPNGAsset] = []
    private var assetError: String?
    private var lastPreview: GeneratedIndicatorBadgeSettings?
    private var currentActiveSource: InputSourceState = .unknown
    private var isExpanded = false
    private var isSyncingUI = false

    init(
        source: InputSourceState,
        title: String,
        assetStore: ImageAssetStore,
        onUpdate: @escaping (@escaping (inout SourceIndicatorOverride) -> Void) -> Void
    ) {
        self.source = source
        self.titleText = title
        self.assetStore = assetStore
        self.onUpdate = onUpdate
        super.init()
        buildUI()
        wireActions()
    }

    func sync(
        settings: SourceIndicatorOverride,
        global: GlobalIndicatorSettings
    ) {
        currentGlobal = global
        let previous = currentSettings
        currentSettings = resolvedSettings(from: settings, global: global)
        guard previous != currentSettings else { return }
        let imageChanged = previous.customImagePath != currentSettings.customImagePath
        if imageChanged || previous.style != currentSettings.style {
            cancelImport()
        }

        isSyncingUI = true
        defer {
            isSyncingUI = false
            refreshHeader()
            refreshSummary()
            refreshAssetState()
        }

        showSwitch.state = currentSettings.isEnabled == true ? .on : .off
        selectItem(stylePopup, representedValue: currentSettings.style?.rawValue ?? IndicatorStyle.ring.rawValue)
        if previous.isEnabled == nil || imageChanged {
            let path = currentSettings.customImagePath
            if assetPopup.numberOfItems == currentUploadedAssets.count + 1,
               path == nil || currentUploadedAssets.contains(where: { $0.path == path }) {
                selectItem(assetPopup, representedValue: path ?? "")
            } else {
                rebuildAssetPopup(selectedPath: path)
            }
            refreshPreview()
        }
        // Badge edits are a draft until Generate & Use. Other settings must not erase them.
        if previous.isEnabled == nil || imageChanged || previous.generatedBadge != currentSettings.generatedBadge {
            restoreBadgeControls()
        }

        let style = currentSettings.style ?? .ring
        let size = normalizedSize(currentSettings.size ?? style.fallbackSize, style: style)
        setSizeControls(to: size)

        let opacity = clamp(currentSettings.opacity ?? 1.0, min: 0, max: 1)
        opacitySlider.doubleValue = opacity
        opacityValueLabel.stringValue = decimalString(opacity)

        colorWell.color = (currentSettings.color ?? currentGlobal.colors.color(for: source)).nsColor
    }

    func refreshLibrary(_ assets: [UploadedPNGAsset]) {
        if currentUploadedAssets != assets {
            currentUploadedAssets = assets
            rebuildAssetPopup(selectedPath: currentSettings.customImagePath)
        }
        // An existing image may have been replaced or removed since the last activation.
        if currentSettings.customImagePath != nil, !previewTask.isRunning {
            refreshPreview()
            refreshAssetState()
            refreshSummary()
        }
        refreshBadgeRecipe()
    }

    func setActiveSource(_ activeSource: InputSourceState) {
        currentActiveSource = activeSource
        refreshHeader()
    }

    func restoreBadgeControls() {
        recipeTask.cancel()
        hasEditedDraft = false
        refreshBadgeRecipe(resetDraft: true)
    }

    private func refreshBadgeRecipe(resetDraft: Bool = false) {
        guard !recipeTask.isRunning else { return }
        guard let path = currentSettings.customImagePath, assetStore.containsImportedAsset(path: path) else {
            recipe = nil
            if resetDraft { syncBadgeControls(with: currentSettings.generatedBadge) }
            return
        }
        let asset = UploadedPNGAsset(displayName: "", path: path)
        guard asset.isBadge else {
            recipe = nil
            if resetDraft { syncBadgeControls(with: nil) }
            return
        }
        if let recipe, recipe.path == path, recipe.isCurrent {
            if resetDraft { syncBadgeControls(with: recipe.badge) }
            return
        }
        // Never populate the editor from a stale defaults entry or a v2 filename.
        recipe = nil
        if !hasEditedDraft { syncBadgeControls(with: nil) }
        let fallback = currentSettings.generatedBadge
        recipeTask.start({ BadgeRecipeSnapshot(asset: asset, fallback: fallback) }) { [weak self] result in
            guard let self, self.currentSettings.customImagePath == path else { return }
            self.recipe = result?.isCurrent == true ? result : nil
            if !self.hasEditedDraft {
                self.syncBadgeControls(with: self.recipe?.badge)
            }
            self.refreshAssetState()
        }
        if !hasEditedDraft { generateBadgeButton.isEnabled = false }
    }

    var imageUnavailable: Bool {
        currentSettings.style == .customImage && !previewTask.isRunning && previewImageView.image == nil
    }

    private func buildUI() {
        let labels: [(NSView, String)] = [
            (showSwitch, "Show Indicator"), (stylePopup, "Style"), (assetPopup, "Saved PNG"),
            (clearButton, "Clear PNG"), (previewImageView, "Current PNG"), (colorWell, "Indicator Color"),
            (badgeTextField, "Badge Text"), (badgeBackgroundWell, "Badge Background"),
            (badgeTextWell, "Badge Text Color"), (badgeFontPopup, "Badge Font"),
            (badgeStrokeWidthSlider, "Stroke Width"), (badgeTextWeightSlider, "Text Weight"),
            (badgeCornerRadiusSlider, "Corner Radius"), (badgePreviewImageView, "Badge Preview"),
            (generateBadgeButton, "Generate & Use"), (sizeSlider, "Size"), (sizeValueLabel, "Size in points"),
            (opacitySlider, "Opacity"), (resetButton, "Reset This Source")
        ]
        for (control, label) in labels { control.setAccessibilityLabel("\(titleText) \(label)") }
        badgeTextField.setAccessibilityHelp(badgeLengthHint.stringValue)
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 4
        view.detachesHiddenViews = true
        view.setContentHuggingPriority(.required, for: .vertical)

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6

        disclosureButton.setButtonType(.momentaryPushIn)
        disclosureButton.isBordered = false
        disclosureButton.font = .systemFont(ofSize: 12, weight: .semibold)

        activeTag.font = .systemFont(ofSize: 9, weight: .bold)
        activeTag.textColor = .white
        activeTag.backgroundColor = .controlAccentColor
        activeTag.drawsBackground = true
        activeTag.alignment = .center
        activeTag.isBezeled = false
        activeTag.isEditable = false
        activeTag.isHidden = true
        activeTag.wantsLayer = true
        activeTag.layer?.cornerRadius = 3

        header.addArrangedSubview(disclosureButton)
        header.addArrangedSubview(activeTag)
        header.addArrangedSubview(NSView())

        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.maximumNumberOfLines = 2
        summaryLabel.preferredMaxLayoutWidth = 390

        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 6
        detailStack.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 4, right: 0)
        detailStack.isHidden = true
        detailStack.detachesHiddenViews = true
        detailStack.setContentHuggingPriority(.required, for: .vertical)

        stylePopup.translatesAutoresizingMaskIntoConstraints = false
        stylePopup.widthAnchor.constraint(equalToConstant: PanelLayout.popupWidth).isActive = true

        assetPopup.translatesAutoresizingMaskIntoConstraints = false
        assetPopup.widthAnchor.constraint(equalToConstant: 180).isActive = true

        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.widthAnchor.constraint(equalToConstant: 28).isActive = true
        previewImageView.heightAnchor.constraint(equalToConstant: 28).isActive = true
        previewImageView.imageScaling = .scaleProportionallyUpOrDown

        badgeTextField.translatesAutoresizingMaskIntoConstraints = false
        badgeTextField.widthAnchor.constraint(equalToConstant: 92).isActive = true
        badgeTextField.controlSize = .small
        badgeTextField.font = .systemFont(ofSize: 12)
        badgeTextField.placeholderString = "최대 12자"
        badgeLengthHint.font = .systemFont(ofSize: 11)
        badgeLengthHint.textColor = .systemRed
        badgeLengthHint.isHidden = true

        for colorWell in [badgeBackgroundWell, badgeTextWell] {
            colorWell.translatesAutoresizingMaskIntoConstraints = false
            colorWell.widthAnchor.constraint(equalToConstant: 32).isActive = true
            colorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }

        badgeFontPopup.translatesAutoresizingMaskIntoConstraints = false
        badgeFontPopup.widthAnchor.constraint(equalToConstant: 180).isActive = true

        badgePreviewImageView.translatesAutoresizingMaskIntoConstraints = false
        badgePreviewImageView.widthAnchor.constraint(equalToConstant: 42).isActive = true
        badgePreviewImageView.heightAnchor.constraint(equalToConstant: 34).isActive = true
        badgePreviewImageView.imageScaling = .scaleProportionallyUpOrDown

        generateBadgeButton.bezelStyle = .rounded
        generateBadgeButton.controlSize = .small

        assetPathLabel.font = .systemFont(ofSize: 10)
        assetPathLabel.textColor = .tertiaryLabelColor
        assetPathLabel.lineBreakMode = .byTruncatingMiddle
        assetPathLabel.maximumNumberOfLines = 2
        assetPathLabel.preferredMaxLayoutWidth = 390

        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small
        configureSizeValueField()

        detailStack.addArrangedSubview(showSwitch)
        detailStack.addArrangedSubview(PanelLayout.makeRow(label: "Style", content: stylePopup))
        detailStack.addArrangedSubview(buildBadgeEditorRow())
        detailStack.addArrangedSubview(badgeLengthHint)
        detailStack.addArrangedSubview(buildBadgeColorRow())
        detailStack.addArrangedSubview(PanelLayout.makeRow(label: "Badge Font", content: badgeFontPopup))
        detailStack.addArrangedSubview(PanelLayout.makeSliderRow(
            label: "Stroke Width",
            slider: badgeStrokeWidthSlider,
            valueLabel: badgeStrokeWidthValueLabel
        ))
        detailStack.addArrangedSubview(PanelLayout.makeSliderRow(
            label: "Text Weight",
            slider: badgeTextWeightSlider,
            valueLabel: badgeTextWeightValueLabel
        ))
        detailStack.addArrangedSubview(PanelLayout.makeSliderRow(
            label: "Corner Round",
            slider: badgeCornerRadiusSlider,
            valueLabel: badgeCornerRadiusValueLabel
        ))
        detailStack.addArrangedSubview(buildAssetRow())
        detailStack.addArrangedSubview(assetPathLabel)
        detailStack.addArrangedSubview(PanelLayout.makeSliderRow(label: "Size", slider: sizeSlider, valueLabel: sizeValueLabel))
        detailStack.addArrangedSubview(PanelLayout.makeSliderRow(label: "Opacity", slider: opacitySlider, valueLabel: opacityValueLabel))
        detailStack.addArrangedSubview(buildColorRow())
        detailStack.addArrangedSubview(buildResetRow())

        view.addArrangedSubview(header)
        view.addArrangedSubview(summaryLabel)
        view.addArrangedSubview(detailStack)

        populateStylePopup()
        populateFontPopup()
        refreshHeader()
        refreshSummary()
    }

    private func buildAssetRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        row.addArrangedSubview(PanelLayout.makeLabel("Custom PNG"))
        row.addArrangedSubview(assetPopup)
        row.addArrangedSubview(previewImageView)
        row.addArrangedSubview(uploadButton)
        row.addArrangedSubview(clearButton)
        return row
    }

    private func buildBadgeEditorRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        row.addArrangedSubview(PanelLayout.makeLabel("Editable Badge"))
        row.addArrangedSubview(badgeTextField)
        row.addArrangedSubview(badgePreviewImageView)
        row.addArrangedSubview(generateBadgeButton)
        row.addArrangedSubview(NSView())
        return row
    }

    private func buildBadgeColorRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        row.addArrangedSubview(PanelLayout.makeLabel("Badge Colors"))
        row.addArrangedSubview(PanelLayout.makeInlineLabel("BG"))
        row.addArrangedSubview(badgeBackgroundWell)
        row.addArrangedSubview(PanelLayout.makeInlineLabel("Text + Stroke"))
        row.addArrangedSubview(badgeTextWell)
        row.addArrangedSubview(NSView())
        return row
    }

    private func buildColorRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.addArrangedSubview(PanelLayout.makeLabel("Color"))
        row.addArrangedSubview(colorWell)
        row.addArrangedSubview(NSView())
        return row
    }

    private func buildResetRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.addArrangedSubview(resetButton)
        row.addArrangedSubview(NSView())
        return row
    }

    private func wireActions() {
        disclosureButton.target = self
        disclosureButton.action = #selector(toggleExpanded)

        showSwitch.target = self
        showSwitch.action = #selector(showChanged)

        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)

        assetPopup.target = self
        assetPopup.action = #selector(assetChanged)

        uploadButton.target = self
        uploadButton.action = #selector(uploadPNG)

        clearButton.target = self
        clearButton.action = #selector(clearPNG)

        badgeTextField.target = self
        badgeTextField.action = #selector(badgeDraftChanged)
        badgeTextField.delegate = self

        for colorWell in [badgeBackgroundWell, badgeTextWell] {
            colorWell.target = self
            colorWell.action = #selector(badgeDraftChanged)
        }

        badgeFontPopup.target = self
        badgeFontPopup.action = #selector(badgeDraftChanged)

        for (slider, action) in [
            (badgeStrokeWidthSlider, #selector(badgeDraftChanged)),
            (badgeTextWeightSlider, #selector(badgeDraftChanged)),
            (badgeCornerRadiusSlider, #selector(badgeDraftChanged))
        ] {
            slider.target = self
            slider.action = action
            slider.isContinuous = true
        }

        generateBadgeButton.target = self
        generateBadgeButton.action = #selector(generateBadgePNG)

        for (slider, action) in [
            (sizeSlider, #selector(sizeChanged)),
            (opacitySlider, #selector(opacityChanged))
        ] {
            slider.target = self
            slider.action = action
            slider.isContinuous = true
        }

        sizeValueLabel.target = self
        sizeValueLabel.action = #selector(sizeTextChanged)
        sizeValueLabel.delegate = self

        colorWell.target = self
        colorWell.action = #selector(colorChanged)

        resetButton.target = self
        resetButton.action = #selector(resetSource)
    }

    private func populateStylePopup() {
        stylePopup.removeAllItems()

        for style in IndicatorStyle.allCases {
            let item = NSMenuItem(title: style.displayLabel, action: nil, keyEquivalent: "")
            item.representedObject = style.rawValue
            stylePopup.menu?.addItem(item)
        }
    }

    private func populateFontPopup() {
        badgeFontPopup.removeAllItems()

        let systemItem = NSMenuItem(title: "System", action: nil, keyEquivalent: "")
        systemItem.representedObject = ""
        badgeFontPopup.menu?.addItem(systemItem)

        let familyNames = NSFontManager.shared.availableFontFamilies.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        for familyName in familyNames {
            let item = NSMenuItem(title: familyName, action: nil, keyEquivalent: "")
            item.representedObject = familyName
            badgeFontPopup.menu?.addItem(item)
        }
    }

    private func rebuildAssetPopup(selectedPath: String?) {
        assetPopup.removeAllItems()

        let emptyItem = NSMenuItem(title: "No Saved PNG", action: nil, keyEquivalent: "")
        emptyItem.representedObject = ""
        assetPopup.menu?.addItem(emptyItem)

        let normalizedSelectedPath = normalizedPath(selectedPath)
        let uploadedPaths = Set(currentUploadedAssets.map(\.path))

        if let normalizedSelectedPath, !uploadedPaths.contains(normalizedSelectedPath) {
            let currentTitle = "Current File: \(URL(fileURLWithPath: normalizedSelectedPath).lastPathComponent)"
            let currentItem = NSMenuItem(title: currentTitle, action: nil, keyEquivalent: "")
            currentItem.representedObject = normalizedSelectedPath
            assetPopup.menu?.addItem(currentItem)
        }

        for asset in currentUploadedAssets {
            let item = NSMenuItem(title: asset.displayName, action: nil, keyEquivalent: "")
            item.representedObject = asset.path
            assetPopup.menu?.addItem(item)
        }

        selectItem(assetPopup, representedValue: normalizedSelectedPath ?? "")
    }

    private func refreshHeader() {
        let arrow = isExpanded ? "▾" : "▸"
        disclosureButton.title = "\(arrow)  \(titleText)"
        disclosureButton.setAccessibilityLabel("\(titleText) \(isExpanded ? "접기" : "펼치기")")
        activeTag.isHidden = source != currentActiveSource
    }

    private func refreshSummary() {
        guard let isEnabled = currentSettings.isEnabled else {
            summaryLabel.stringValue = "설정값을 읽지 못했어"
            return
        }

        guard let style = currentSettings.style else {
            summaryLabel.stringValue = "스타일 설정이 비어 있어"
            return
        }

        if !isEnabled || style == .none || currentSettings.opacity == 0 {
            summaryLabel.stringValue = "Hidden"
            return
        }

        let size = intString(currentSettings.size ?? style.fallbackSize)
        let opacity = Int(((currentSettings.opacity ?? 1.0) * 100).rounded())
        let name = imageUnavailable ? "PNG unavailable · Ring" : style.displayLabel
        summaryLabel.stringValue = "\(name)  \(size)pt  \(opacity)%"
    }

    private func refreshAssetState() {
        let hasImage = normalizedPath(currentSettings.customImagePath) != nil
        previewImageView.alphaValue = hasImage ? 1 : 0.35
        clearButton.isEnabled = hasImage
        uploadButton.title = importTask.isRunning ? "Cancel" : "Import PNG…"
        uploadButton.setAccessibilityLabel("\(titleText) \(importTask.isRunning ? "Cancel PNG Import" : "Import PNG")")
        if importTask.isRunning || ((previewTask.isRunning || recipeTask.isRunning) && assetError == nil) {
            assetPathLabel.stringValue = "PNG를 확인하고 있어."
            assetPathLabel.textColor = .secondaryLabelColor
        } else {
            assetPathLabel.stringValue = assetError ?? assetDescription(for: currentSettings.customImagePath)
            assetPathLabel.textColor = assetError != nil || (hasImage && previewImageView.image == nil)
                ? .systemRed : .tertiaryLabelColor
        }
    }

    private func resolvedSettings(from raw: SourceIndicatorOverride, global: GlobalIndicatorSettings) -> SourceIndicatorOverride {
        let defaults = AppSettings.defaultSourceSettings(for: source, global: global)
        return SourceIndicatorOverride(
            isOverrideEnabled: true,
            isEnabled: raw.isEnabled ?? defaults.isEnabled,
            style: raw.style ?? defaults.style,
            customImagePath: normalizedPath(raw.customImagePath ?? defaults.customImagePath),
            generatedBadge: raw.generatedBadge ?? defaults.generatedBadge,
            size: raw.size ?? defaults.size,
            opacity: raw.opacity ?? defaults.opacity,
            color: raw.color ?? defaults.color
        )
    }

    private func selectItem(_ popup: NSPopUpButton, representedValue: String) {
        for item in popup.itemArray {
            if (item.representedObject as? String) == representedValue {
                popup.select(item)
                return
            }
        }

        popup.selectItem(at: 0)
    }

    private func refreshPreview() {
        previewTask.cancel()
        guard let path = currentSettings.customImagePath else {
            previewImageView.image = nil
            return
        }
        // Newly imported PNGs are already decoded. A cold or replaced file may still require I/O.
        if let image = IndicatorImageCache.shared.cachedImage(at: path) {
            previewImageView.image = NSImage(cgImage: image, size: .zero)
            return
        }
        previewImageView.image = nil
        previewTask.start({ IndicatorImageCache.shared.image(at: path) }) { [weak self] image in
            guard let self, self.currentSettings.customImagePath == path else { return }
            self.previewImageView.image = image.map { NSImage(cgImage: $0, size: .zero) }
            self.refreshAssetState()
            self.refreshSummary()
            self.onPreviewChanged?()
        }
    }

    private func syncBadgeControls(with badge: GeneratedIndicatorBadgeSettings?) {
        let badge = (badge ?? GeneratedIndicatorBadgeSettings.defaultForSource(source)).normalized(for: source)
        badgeTextField.stringValue = badge.text
        badgeBackgroundWell.color = badge.backgroundColor.nsColor
        badgeTextWell.color = badge.textColor.nsColor
        selectItem(badgeFontPopup, representedValue: badge.fontName ?? "")
        badgeStrokeWidthSlider.doubleValue = badge.strokeWidth
        badgeStrokeWidthValueLabel.stringValue = intString(badge.strokeWidth)
        badgeTextWeightSlider.doubleValue = badge.textWeight
        badgeTextWeightValueLabel.stringValue = textWeightLabel(for: badge.textWeight)
        badgeCornerRadiusSlider.doubleValue = badge.cornerRadius
        badgeCornerRadiusValueLabel.stringValue = intString(badge.cornerRadius)
        refreshBadgePreview()
    }

    private func currentBadgeDraft() -> GeneratedIndicatorBadgeSettings {
        GeneratedIndicatorBadgeSettings(
            text: badgeTextField.stringValue,
            backgroundColor: IndicatorColor(nsColor: badgeBackgroundWell.color),
            textColor: IndicatorColor(nsColor: badgeTextWell.color),
            strokeWidth: badgeStrokeWidthSlider.doubleValue.rounded(),
            textWeight: roundedTextWeight(badgeTextWeightSlider.doubleValue),
            cornerRadius: badgeCornerRadiusSlider.doubleValue.rounded(),
            fontName: normalizedPath(badgeFontPopup.selectedItem?.representedObject as? String)
        )
        .normalized(for: source)
    }

    private func refreshBadgePreview() {
        let tooLong = badgeTextField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).count > 12
        generateBadgeButton.isEnabled = !tooLong && (!recipeTask.isRunning || hasEditedDraft)
        if badgeLengthHint.isHidden == tooLong {
            badgeLengthHint.isHidden = !tooLong
            onLayoutChanged?()
        }
        guard !tooLong else {
            badgePreviewImageView.image = nil
            return
        }
        let badge = currentBadgeDraft()
        badgeStrokeWidthSlider.doubleValue = badge.strokeWidth
        badgeStrokeWidthValueLabel.stringValue = intString(badge.strokeWidth)
        badgeTextWeightSlider.doubleValue = badge.textWeight
        badgeTextWeightValueLabel.stringValue = textWeightLabel(for: badge.textWeight)
        badgeCornerRadiusSlider.doubleValue = badge.cornerRadius
        badgeCornerRadiusValueLabel.stringValue = intString(badge.cornerRadius)
        guard lastPreview != badge || badgePreviewImageView.image == nil else { return }
        lastPreview = badge
        badgePreviewImageView.image = assetStore.makeBadgePreview(badge, source: source)
    }

    private func assetDescription(for path: String?) -> String {
        guard let normalizedPath = normalizedPath(path) else {
            return "보관함에서 PNG를 고르거나 새 배지를 만들어. 다른 PNG를 가져올 수도 있어."
        }
        guard previewImageView.image != nil else {
            return "PNG를 읽을 수 없어. 다른 파일을 선택하거나 다시 가져와."
        }

        if assetStore.containsImportedAsset(path: normalizedPath) {
            let fileName = URL(fileURLWithPath: normalizedPath).lastPathComponent
            if fileName.hasPrefix("editable-badge-") {
                if recipe?.badge == nil {
                    return "PNG와 편집 정보가 일치하지 않아. 이미지만 사용해."
                }
                return "Generated: \(fileName)"
            }

            return "Saved: \(fileName)"
        }

        return normalizedPath
    }

    private func normalizedPath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }

    private func intString(_ value: Double) -> String {
        String(Int(value.rounded()))
    }

    private func decimalString(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private func roundedTextWeight(_ value: Double) -> Double {
        (clamp(value, min: -0.8, max: 0.8) * 10).rounded() / 10
    }

    private func textWeightLabel(for value: Double) -> String {
        let roundedValue = roundedTextWeight(value)
        if roundedValue <= -0.4 {
            return "Light"
        }
        if roundedValue >= 0.5 {
            return "Bold"
        }
        if roundedValue >= 0.2 {
            return "Medium"
        }
        return "Regular"
    }

    private func selectedStyle() -> IndicatorStyle {
        IndicatorStyle(rawValue: stylePopup.selectedItem?.representedObject as? String ?? "") ?? .ring
    }

    private func clamp(_ value: Double, min lowerBound: Double, max upperBound: Double) -> Double {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }

    private func normalizedSize(_ size: Double, style: IndicatorStyle) -> Double {
        IndicatorSizePolicy.normalized(size, fallback: style.fallbackSize)
    }

    private func setSizeControls(to size: Double) {
        sizeSlider.minValue = IndicatorSizePolicy.minimum
        sizeSlider.maxValue = max(IndicatorSizePolicy.sliderMaximum, size)
        sizeSlider.doubleValue = size
        sizeValueLabel.stringValue = intString(size)
    }

    private func configureSizeValueField() {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: IndicatorSizePolicy.minimum)
        formatter.usesGroupingSeparator = false

        sizeValueLabel.formatter = formatter
        sizeValueLabel.isEditable = true
        sizeValueLabel.isSelectable = true
        sizeValueLabel.isBezeled = true
        sizeValueLabel.drawsBackground = true
        sizeValueLabel.controlSize = .small
    }

    private func commitSize(_ value: Double) {
        onUpdate { settings in
            settings.isOverrideEnabled = true
            settings.size = value
        }
    }

    private func presentError(title: String, message: String) {
        assetError = "\(title) · \(message)"
        refreshAssetState()
        onLayoutChanged?()
    }

    @objc private func toggleExpanded() {
        isExpanded.toggle()
        detailStack.isHidden = !isExpanded
        refreshHeader()
        DispatchQueue.main.async { [weak self] in
            self?.onLayoutChanged?()
        }
    }

    @objc private func showChanged() {
        guard !isSyncingUI else { return }
        onUpdate { settings in
            settings.isOverrideEnabled = true
            settings.isEnabled = self.showSwitch.state == .on
        }
    }

    @objc private func styleChanged() {
        guard
            !isSyncingUI,
            let rawValue = stylePopup.selectedItem?.representedObject as? String,
            let style = IndicatorStyle(rawValue: rawValue)
        else {
            return
        }

        cancelImport()
        onUpdate { settings in
            settings.isOverrideEnabled = true
            settings.style = style
        }
    }

    @objc private func assetChanged() {
        guard !isSyncingUI else { return }
        guard let path = normalizedPath(assetPopup.selectedItem?.representedObject as? String) else {
            clearPNG()
            return
        }
        // Keep the previous selection until validation succeeds.
        selectItem(assetPopup, representedValue: currentSettings.customImagePath ?? "")
        importPNG(from: URL(fileURLWithPath: path))
    }

    @objc private func uploadPNG() {
        if importTask.isRunning {
            cancelImport()
            return
        }
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png]

        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard response == .OK, let url = panel?.url else { return }
            self?.importPNG(from: url)
        }
    }

    private func importPNG(from url: URL) {
        assetError = nil
        let previousBadge = currentSettings.customImagePath == url.path ? currentSettings.generatedBadge : nil
        importTask.start({ [assetStore, recipe] in
            Result {
                let asset = try assetStore.importPNG(from: url)
                let verified = recipe?.path == asset.path && recipe?.isCurrent == true
                    ? recipe : BadgeRecipeSnapshot(asset: asset, fallback: previousBadge)
                return (asset, verified)
            }
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let (asset, recipe)):
                guard recipe?.isCurrent != false else {
                    self.presentError(title: "PNG 가져오기 실패", message: "선택한 파일이 바뀌었어. 다시 선택해.")
                    return
                }
                let reselected = self.currentSettings.customImagePath == asset.path
                self.recipe = recipe
                self.onUpdate { settings in
                    settings.isOverrideEnabled = true
                    settings.style = .customImage
                    settings.customImagePath = asset.path
                    settings.generatedBadge = recipe?.badge
                }
                if reselected {
                    self.restoreBadgeControls()
                    self.refreshPreview()
                    self.refreshSummary()
                    self.onPreviewChanged?()
                }
                self.refreshAssetState()
            case .failure(let error):
                self.presentError(title: "PNG 가져오기 실패", message: error.localizedDescription)
            }
        }
        refreshAssetState()
    }

    func cancelImport() {
        guard importTask.isRunning || assetError != nil else { return }
        importTask.cancel()
        assetError = nil
        refreshAssetState()
    }

    func cancelFileTasks() {
        recipeTask.cancel()
        previewTask.cancel()
        cancelImport()
    }

    @objc private func clearPNG() {
        guard !isSyncingUI else { return }
        cancelImport()

        onUpdate { settings in
            settings.customImagePath = nil
            settings.generatedBadge = nil

            if settings.style == .customImage {
                settings.style = .ring
            }
        }
    }

    @objc private func badgeDraftChanged() {
        guard !isSyncingUI else { return }
        hasEditedDraft = true
        cancelImport()
        refreshBadgePreview()
    }

    @objc private func generateBadgePNG() {
        guard !isSyncingUI, generateBadgeButton.isEnabled else { return }
        cancelImport()
        let badge = currentBadgeDraft()
        do {
            let generated = try assetStore.generateBadgeWithRecipe(badge, source: source)
            recipe = generated.recipe
            onUpdate { settings in
                settings.isOverrideEnabled = true
                settings.style = .customImage
                settings.customImagePath = generated.asset.path
                settings.generatedBadge = badge
            }
        } catch {
            presentError(title: "배지 생성 실패", message: error.localizedDescription)
        }
    }

    @objc private func sizeChanged() {
        guard !isSyncingUI else { return }
        let value = normalizedSize(sizeSlider.doubleValue.rounded(), style: selectedStyle())
        setSizeControls(to: value)
        commitSize(value)
    }

    @objc private func sizeTextChanged() {
        guard !isSyncingUI else { return }

        let style = selectedStyle()
        let fallbackSize = currentSettings.size ?? style.fallbackSize
        let trimmedValue = sizeValueLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let rawValue = Double(trimmedValue), rawValue.isFinite else {
            setSizeControls(to: normalizedSize(fallbackSize, style: style))
            return
        }

        let value = normalizedSize(rawValue.rounded(), style: style)
        setSizeControls(to: value)
        commitSize(value)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === sizeValueLabel {
            sizeTextChanged()
            return
        }

        if obj.object as? NSTextField === badgeTextField {
            refreshBadgePreview()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === badgeTextField else { return }
        badgeDraftChanged()
    }

    @objc private func opacityChanged() {
        guard !isSyncingUI else { return }
        let value = clamp(opacitySlider.doubleValue, min: 0, max: 1)
        opacityValueLabel.stringValue = decimalString(value)

        onUpdate { settings in
            settings.isOverrideEnabled = true
            settings.opacity = value
        }
    }

    @objc private func colorChanged() {
        guard !isSyncingUI else { return }

        onUpdate { settings in
            settings.isOverrideEnabled = true
            settings.color = IndicatorColor(nsColor: self.colorWell.color)
        }
    }

    @objc private func resetSource() {
        cancelImport()
        onUpdate { settings in
            settings = AppSettings.defaultSourceSettings(for: self.source, global: self.currentGlobal)
        }
        restoreBadgeControls()
    }
}

final class ControlPanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    var onQuit: (() -> Void)?
    var onOpenDisplayIndicatorLayout: (() -> Void)?
    var onRequestAccessibilityAccess: (() -> Void)?
    var onSelectFollowCaret: (() -> Void)?
    var onInstallCaretHelper: (() -> Void)?
    var onRegisterShortcut: ((KeyboardShortcut) -> Bool)?
    var onWindowWillClose: (() -> Void)?

    private let settingsStore: SettingsStore
    private let imageAssetStore: ImageAssetStore
    private let libraryTask = SettingsAssetTask()
    private var knownAssetPaths: Set<String> = []
    private var lastPanelSettings: AppSettings?
    private var userResizedWindow = false

    private let statusLabel = NSTextField(labelWithString: "")
    private let effectiveLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(wrappingLabelWithString: "Global Appearance로 공통 크기/투명도를 한 번에 맞추고, 아래에서는 언어별 이미지/색상을 따로 다듬을 수 있어.")
    private weak var scrollViewRef: NSScrollView?
    private weak var documentViewRef: NSView?
    private weak var rootStackRef: NSStackView?

    private let masterSwitch = NSButton(checkboxWithTitle: "Show Indicator", target: nil, action: nil)
    private let menuBarSwitch = NSButton(checkboxWithTitle: "Show Menu Bar Icon", target: nil, action: nil)
    private let dockIndicatorSwitch = NSButton(checkboxWithTitle: "Show Display Indicators", target: nil, action: nil)
    private let alwaysShowSwitch = NSButton(checkboxWithTitle: "Always Show Indicator", target: nil, action: nil)
    private let shortcutButton = NSButton(title: KeyboardShortcut.defaultAlwaysShowToggle.displayLabel, target: nil, action: nil)
    private let shortcutStatusLabel = NSTextField(wrappingLabelWithString: "")
    private var shortcutAvailable = true
    private let dockIdleSlider = NSSlider(value: 5, minValue: 0, maxValue: 30, target: nil, action: nil)
    private let dockIdleValueLabel = NSTextField(labelWithString: "5s")
    private let placementControl = NSSegmentedControl(
        labels: ["Fixed", "Follow Caret"], trackingMode: .selectOne, target: nil, action: nil
    )
    private let fixedLayoutControls = NSStackView()
    private let displayIndicatorCountLabel = NSTextField(labelWithString: "")
    private let globalSizeSlider = NSSlider(
        value: 18,
        minValue: IndicatorSizePolicy.minimum,
        maxValue: IndicatorSizePolicy.sliderMaximum,
        target: nil,
        action: nil
    )
    private let globalSizeValueLabel = NSTextField(string: "18")
    private let globalOpacitySlider = NSSlider(value: 1.0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let globalOpacityValueLabel = NSTextField(labelWithString: "1.00")
    private let addDisplayIndicatorButton = NSButton(title: "Add Display Indicator", target: nil, action: nil)
    private let removeDisplayIndicatorButton = NSButton(title: "Remove One", target: nil, action: nil)
    private let fourCornerPresetButton = NSButton(title: "4 Corners", target: nil, action: nil)
    private let eightEdgePresetButton = NSButton(title: "8 Edges", target: nil, action: nil)
    private let openDisplayIndicatorLayoutButton = NSButton(title: "Open Indicator Layout Window", target: nil, action: nil)
    private let resetDisplayIndicatorsButton = NSButton(title: "Reset to One Indicator", target: nil, action: nil)
    private let accessibilityInfoLabel = NSTextField(wrappingLabelWithString: "")
    private let requestAccessibilityButton = NSButton(title: "Request Accessibility Access", target: nil, action: nil)
    private let caretHelperLabel = NSTextField(wrappingLabelWithString: "")
    private let installCaretHelperButton = NSButton(title: "Install Caret Helper…", target: nil, action: nil)
    private let resetAllButton = NSButton(title: "Reset All Sources", target: nil, action: nil)

    private lazy var koreanSection = SourceWorkspaceSection(source: .korean, title: "Korean", assetStore: imageAssetStore) { [weak self] mutate in
        self?.settingsStore.updateOverride(for: .korean, mutate)
    }
    private lazy var englishSection = SourceWorkspaceSection(source: .english, title: "English", assetStore: imageAssetStore) { [weak self] mutate in
        self?.settingsStore.updateOverride(for: .english, mutate)
    }
    private lazy var unknownSection = SourceWorkspaceSection(source: .unknown, title: "Other", assetStore: imageAssetStore) { [weak self] mutate in
        self?.settingsStore.updateOverride(for: .unknown, mutate)
    }

    private var settingsObserver: NSObjectProtocol?
    private var hasAccessibilityAccess = AXIsProcessTrusted()
    private var caretHelperState: CaretHelperBridge.State = .inactive
    private var foregroundWorkItems: [DispatchWorkItem] = []
    private var shortcutCaptureMonitor: Any?
    private var isSyncingUI = false
    private var currentSnapshot = InputSourceSnapshot.unknown

    init(settingsStore: SettingsStore, imageAssetStore: ImageAssetStore = .shared) {
        self.settingsStore = settingsStore
        self.imageAssetStore = imageAssetStore
        let panel = ControlPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 570, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "울트라돌멩의 인풋소스인디케이터 설정"
        panel.level = .normal
        panel.contentMinSize = NSSize(width: 570, height: 320)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.center()

        super.init(window: panel)
        panel.delegate = self
        buildPanel()
        configureLayoutCallbacks()
        wireActions()
        bindSettings()
        syncUI(from: settingsStore.settings)
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: NSApp)
        cancelForegroundWorkItems()
        stopCapturingShortcut()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func showIfNeeded() {
        guard let window else { return }

        cancelForegroundWorkItems()
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.setActivationPolicy(.accessory)

        if !window.isVisible {
            showWindow(nil)
        }

        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        adjustWindowToContent(animated: false)
        bringSettingsWindowToFront()
        scheduleForegroundPass(after: 0.12)
        scheduleForegroundPass(after: 0.35)
    }

    func windowWillClose(_ notification: Notification) {
        cancelForegroundWorkItems()
        libraryTask.cancel()
        for (_, section) in sections { section.cancelFileTasks() }
        stopCapturingShortcut()
        hideDockIconSoon()
        onWindowWillClose?()
    }

    func windowDidResignKey(_ notification: Notification) {
        cancelForegroundWorkItems()
        stopCapturingShortcut()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        userResizedWindow = true
    }

    func update(snapshot: InputSourceSnapshot) {
        let changedSource = currentSnapshot.state != snapshot.state
        currentSnapshot = snapshot
        statusLabel.stringValue = "\(snapshot.state.displayLabel)  \(snapshot.localizedName)"
        if changedSource, settingsStore.settings.global.placementMode == .fixed {
            updateAccessibilityControls(for: .fixed)
        }
        effectiveLabel.stringValue = effectiveSummary(settingsStore.effectiveSettings(for: snapshot.state))
        koreanSection.setActiveSource(snapshot.state)
        englishSection.setActiveSource(snapshot.state)
        unknownSection.setActiveSource(snapshot.state)
    }

    func updateShortcutAvailability(_ available: Bool) {
        shortcutAvailable = available
        setShortcutStatus(available ? "" : "저장된 단축키를 등록할 수 없어. 다른 단축키를 선택해.")
    }

    private func setShortcutStatus(_ message: String) {
        guard shortcutStatusLabel.stringValue != message else { return }
        shortcutStatusLabel.stringValue = message
        shortcutStatusLabel.isHidden = message.isEmpty
        adjustWindowToContent(animated: false)
    }

    private func buildPanel() {
        guard let contentView = window?.contentView else { return }

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let documentView = NSView()
        documentView.translatesAutoresizingMaskIntoConstraints = false

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        root.setContentHuggingPriority(.required, for: .vertical)

        scrollViewRef = scrollView
        documentViewRef = documentView
        rootStackRef = root

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)

        effectiveLabel.font = .systemFont(ofSize: 11)
        effectiveLabel.textColor = .secondaryLabelColor

        infoLabel.font = .systemFont(ofSize: 10)
        infoLabel.textColor = .tertiaryLabelColor
        infoLabel.preferredMaxLayoutWidth = 430
        globalSizeSlider.setAccessibilityLabel("Global Size")
        globalSizeValueLabel.setAccessibilityLabel("Global Size in points")
        globalOpacitySlider.setAccessibilityLabel("Global Opacity")
        dockIdleSlider.setAccessibilityLabel("Dock Idle in seconds")
        shortcutButton.setAccessibilityHelp("보조 키 두 개 이상과 일반 키를 함께 눌러. Esc로 취소할 수 있어.")
        shortcutButton.toolTip = shortcutButton.accessibilityHelp()
        configureGlobalSizeValueField()
        configureDisplayIndicatorButtons()

        root.addArrangedSubview(statusLabel)
        root.addArrangedSubview(effectiveLabel)
        root.addArrangedSubview(infoLabel)
        root.addArrangedSubview(PanelLayout.makeSeparator())
        let (appBox, appStack) = PanelLayout.makeSectionBox(title: "App")

        appStack.addArrangedSubview(masterSwitch)
        appStack.addArrangedSubview(menuBarSwitch)
        appStack.addArrangedSubview(dockIndicatorSwitch)

        placementControl.setAccessibilityLabel("Indicator placement")
        appStack.addArrangedSubview(PanelLayout.makeRow(label: "Placement", content: placementControl))

        fixedLayoutControls.orientation = .vertical
        fixedLayoutControls.alignment = .leading
        fixedLayoutControls.spacing = appStack.spacing
        appStack.addArrangedSubview(fixedLayoutControls)
        fixedLayoutControls.addArrangedSubview(alwaysShowSwitch)
        fixedLayoutControls.addArrangedSubview(PanelLayout.makeRow(label: "Toggle Shortcut", content: shortcutButton))
        shortcutStatusLabel.font = .systemFont(ofSize: 11)
        shortcutStatusLabel.textColor = .systemRed
        shortcutStatusLabel.preferredMaxLayoutWidth = 410
        shortcutStatusLabel.isHidden = true
        fixedLayoutControls.addArrangedSubview(shortcutStatusLabel)
        fixedLayoutControls.addArrangedSubview(PanelLayout.makeSliderRow(label: "Dock Idle", slider: dockIdleSlider, valueLabel: dockIdleValueLabel))

        displayIndicatorCountLabel.font = .systemFont(ofSize: 11)
        displayIndicatorCountLabel.textColor = .secondaryLabelColor
        fixedLayoutControls.addArrangedSubview(displayIndicatorCountLabel)

        let dockButtons = NSStackView()
        dockButtons.orientation = .horizontal
        dockButtons.alignment = .centerY
        dockButtons.spacing = 8
        dockButtons.addArrangedSubview(addDisplayIndicatorButton)
        dockButtons.addArrangedSubview(removeDisplayIndicatorButton)
        dockButtons.addArrangedSubview(openDisplayIndicatorLayoutButton)
        dockButtons.addArrangedSubview(NSView())
        fixedLayoutControls.addArrangedSubview(dockButtons)

        let presetButtons = NSStackView()
        presetButtons.orientation = .horizontal
        presetButtons.alignment = .centerY
        presetButtons.spacing = 8
        presetButtons.addArrangedSubview(fourCornerPresetButton)
        presetButtons.addArrangedSubview(eightEdgePresetButton)
        presetButtons.addArrangedSubview(resetDisplayIndicatorsButton)
        presetButtons.addArrangedSubview(NSView())
        fixedLayoutControls.addArrangedSubview(presetButtons)

        accessibilityInfoLabel.font = .systemFont(ofSize: 10)
        accessibilityInfoLabel.textColor = .secondaryLabelColor
        accessibilityInfoLabel.maximumNumberOfLines = 2
        accessibilityInfoLabel.preferredMaxLayoutWidth = 390
        appStack.addArrangedSubview(accessibilityInfoLabel)

        requestAccessibilityButton.bezelStyle = .rounded
        requestAccessibilityButton.controlSize = .small
        appStack.addArrangedSubview(requestAccessibilityButton)

        caretHelperLabel.font = .systemFont(ofSize: 10)
        caretHelperLabel.textColor = .secondaryLabelColor
        caretHelperLabel.preferredMaxLayoutWidth = 390
        appStack.addArrangedSubview(caretHelperLabel)
        installCaretHelperButton.bezelStyle = .rounded
        installCaretHelperButton.controlSize = .small
        appStack.addArrangedSubview(installCaretHelperButton)

        let appButtons = NSStackView()
        appButtons.orientation = .horizontal
        appButtons.alignment = .centerY
        appButtons.spacing = 8

        resetAllButton.bezelStyle = .rounded
        resetAllButton.controlSize = .small

        let quitButton = NSButton(title: "Quit", target: self, action: #selector(handleQuit))
        quitButton.bezelStyle = .rounded
        quitButton.controlSize = .small

        appButtons.addArrangedSubview(resetAllButton)
        appButtons.addArrangedSubview(NSView())
        appButtons.addArrangedSubview(quitButton)
        appStack.addArrangedSubview(appButtons)

        root.addArrangedSubview(appBox)
        root.addArrangedSubview(PanelLayout.makeSeparator())

        let (appearanceBox, appearanceStack) = PanelLayout.makeSectionBox(title: "Global Appearance")
        appearanceStack.addArrangedSubview(PanelLayout.makeSliderRow(
            label: "Size",
            slider: globalSizeSlider,
            valueLabel: globalSizeValueLabel
        ))
        appearanceStack.addArrangedSubview(PanelLayout.makeSliderRow(
            label: "Opacity",
            slider: globalOpacitySlider,
            valueLabel: globalOpacityValueLabel
        ))
        root.addArrangedSubview(appearanceBox)
        root.addArrangedSubview(PanelLayout.makeSeparator())

        let sourceHeader = NSTextField(labelWithString: "Per-Language Workspace")
        sourceHeader.font = .systemFont(ofSize: 12, weight: .semibold)
        root.addArrangedSubview(sourceHeader)
        root.addArrangedSubview(koreanSection.view)
        root.addArrangedSubview(PanelLayout.makeSeparator())
        root.addArrangedSubview(englishSection.view)
        root.addArrangedSubview(PanelLayout.makeSeparator())
        root.addArrangedSubview(unknownSection.view)

        documentView.addSubview(root)
        scrollView.documentView = documentView
        contentView.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            // The stack determines the document height independently of the viewport.
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            root.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 14),
            root.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -16),
            root.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -14),
        ])
    }

    private func wireActions() {
        masterSwitch.target = self
        masterSwitch.action = #selector(masterChanged)

        menuBarSwitch.target = self
        menuBarSwitch.action = #selector(menuBarVisibilityChanged)

        dockIndicatorSwitch.target = self
        dockIndicatorSwitch.action = #selector(dockIndicatorVisibilityChanged)

        alwaysShowSwitch.target = self
        alwaysShowSwitch.action = #selector(alwaysShowChanged)

        shortcutButton.target = self
        shortcutButton.action = #selector(beginShortcutCapture)
        shortcutButton.bezelStyle = .rounded
        shortcutButton.controlSize = .small

        dockIdleSlider.target = self
        dockIdleSlider.action = #selector(dockIdleChanged)
        dockIdleSlider.isContinuous = true

        placementControl.target = self
        placementControl.action = #selector(placementChanged)

        globalSizeSlider.target = self
        globalSizeSlider.action = #selector(globalSizeChanged)
        globalSizeSlider.isContinuous = true

        globalSizeValueLabel.target = self
        globalSizeValueLabel.action = #selector(globalSizeTextChanged)
        globalSizeValueLabel.delegate = self

        globalOpacitySlider.target = self
        globalOpacitySlider.action = #selector(globalOpacityChanged)
        globalOpacitySlider.isContinuous = true

        addDisplayIndicatorButton.target = self
        addDisplayIndicatorButton.action = #selector(addDisplayIndicator)

        removeDisplayIndicatorButton.target = self
        removeDisplayIndicatorButton.action = #selector(removeDisplayIndicator)

        fourCornerPresetButton.target = self
        fourCornerPresetButton.action = #selector(applyFourCornerPreset)

        eightEdgePresetButton.target = self
        eightEdgePresetButton.action = #selector(applyEightEdgePreset)

        openDisplayIndicatorLayoutButton.target = self
        openDisplayIndicatorLayoutButton.action = #selector(openDisplayIndicatorLayout)

        resetDisplayIndicatorsButton.target = self
        resetDisplayIndicatorsButton.action = #selector(resetDisplayIndicators)

        requestAccessibilityButton.target = self
        requestAccessibilityButton.action = #selector(requestAccessibilityAccess)
        installCaretHelperButton.target = self
        installCaretHelperButton.action = #selector(confirmCaretHelperInstall)

        resetAllButton.target = self
        resetAllButton.action = #selector(resetAll)
    }

    private func bindSettings() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshAccessibilityAccess(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: NSApp
        )
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .inputAwarenessSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, notification.object as? SettingsStore === self.settingsStore else { return }
            self.syncUI(from: self.settingsStore.settings)
        }
    }

    private func reloadAssetLibrary() {
        libraryTask.start({ [imageAssetStore] in
            imageAssetStore.listAssets().map {
                UploadedPNGAsset(displayName: $0.displayName, path: $0.url.standardizedFileURL.path)
            }
        }) { [weak self] assets in
            guard let self else { return }
            self.knownAssetPaths = Set(assets.map(\.path))
            for (_, section) in self.sections { section.refreshLibrary(assets) }
            self.effectiveLabel.stringValue = self.effectiveSummary(self.settingsStore.effectiveSettings(for: self.currentSnapshot.state))
        }
    }

    private func syncUI(from settings: AppSettings, reloadLibrary: Bool = false) {
        // Placement drags only affect this panel if the indicator count changes.
        let count = settings.global.displayIndicators.count
        let countText = "Display indicators: \(count)"
        if displayIndicatorCountLabel.stringValue != countText {
            displayIndicatorCountLabel.stringValue = countText
            removeDisplayIndicatorButton.isEnabled = count > 1
        }
        var panelSettings = settings
        panelSettings.global.displayIndicators = []
        let previous = lastPanelSettings
        guard reloadLibrary || panelSettings != previous else { return }
        let refreshAssets = reloadLibrary || previous == nil || InputSourceState.allCases.contains { source in
            guard let path = settings.perSource[source].customImagePath,
                  path != previous?.perSource[source].customImagePath else { return false }
            return !knownAssetPaths.contains(path)
        }
        if refreshAssets { reloadAssetLibrary() }
        guard panelSettings != previous else { return }
        lastPanelSettings = panelSettings
        isSyncingUI = true
        defer { isSyncingUI = false }

        masterSwitch.state = settings.global.masterEnabled ? .on : .off
        menuBarSwitch.state = settings.global.showsMenuBarIcon ? .on : .off
        dockIndicatorSwitch.state = settings.global.showsDockIndicator ? .on : .off
        alwaysShowSwitch.state = settings.global.alwaysShowsDockIndicator ? .on : .off
        if shortcutCaptureMonitor == nil {
            shortcutButton.title = settings.global.alwaysShowToggleShortcut.displayLabel
        }
        dockIdleSlider.maxValue = max(dockIdleSlider.maxValue, settings.global.dockIndicatorIdleSeconds)
        dockIdleSlider.doubleValue = settings.global.dockIndicatorIdleSeconds
        dockIdleValueLabel.stringValue = dockIdleLabel(for: settings.global.dockIndicatorIdleSeconds)
        let followsCaret = settings.global.placementMode == .followCaret
        placementControl.selectedSegment = followsCaret ? 1 : 0
        fixedLayoutControls.isHidden = followsCaret
        if followsCaret { stopCapturingShortcut() }
        updateAccessibilityControls(for: settings.global.placementMode)
        setGlobalSizeControls(to: settings.global.size)
        globalOpacitySlider.doubleValue = min(max(settings.global.opacity, 0), 1)
        globalOpacityValueLabel.stringValue = decimalLabel(for: settings.global.opacity)

        for (source, section) in sections {
            section.sync(settings: settings.perSource[source], global: settings.global)
        }
        effectiveLabel.stringValue = effectiveSummary(settings.resolvedIndicatorSettings(for: currentSnapshot.state))
        if let previous, previous.global.placementMode != settings.global.placementMode {
            adjustWindowToContent(animated: false)
        }
    }

    private var sections: [(InputSourceState, SourceWorkspaceSection)] {
        [(.korean, koreanSection), (.english, englishSection), (.unknown, unknownSection)]
    }

    private func configureLayoutCallbacks() {
        let callback: () -> Void = { [weak self] in
            guard let self else { return }
            self.adjustWindowToContent(animated: true)
        }

        for (source, section) in sections {
            section.onLayoutChanged = callback
            section.onPreviewChanged = { [weak self] in
                guard let self, self.currentSnapshot.state == source else { return }
                self.effectiveLabel.stringValue = self.effectiveSummary(self.settingsStore.effectiveSettings(for: source))
            }
        }
    }

    private func adjustWindowToContent(animated: Bool) {
        guard
            let window,
            let contentView = window.contentView,
            let scrollView = scrollViewRef,
            let rootStack = rootStackRef
        else {
            return
        }

        contentView.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        rootStack.layoutSubtreeIfNeeded()

        let desiredDocumentHeight = rootStack.fittingSize.height + 28
        let currentContentRect = window.contentRect(forFrameRect: window.frame)
        let titleBarHeight = window.frame.height - currentContentRect.height
        let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minContentHeight: CGFloat = 320
        let maxContentHeight = max(minContentHeight, visibleFrame.height * 0.82 - titleBarHeight)
        let desiredHeight = userResizedWindow ? currentContentRect.height : desiredDocumentHeight
        let targetContentHeight = min(max(desiredHeight, minContentHeight), maxContentHeight)

        var targetFrame = window.frame
        let targetContentRect = NSRect(
            x: 0,
            y: 0,
            width: currentContentRect.width,
            height: targetContentHeight
        )
        let frameForContent = window.frameRect(forContentRect: targetContentRect)
        targetFrame.origin.y += targetFrame.height - frameForContent.height
        targetFrame.size.height = frameForContent.height
        targetFrame.origin.y = max(visibleFrame.minY, min(visibleFrame.maxY - targetFrame.height, targetFrame.minY))

        guard targetFrame != window.frame else { return }
        window.setFrame(targetFrame, display: window.isVisible, animate: animated && window.isVisible)
    }

    private func effectiveSummary(_ resolved: ResolvedIndicatorSettings) -> String {
        let global = settingsStore.settings.global
        if !resolved.masterEnabled {
            return "표시가 꺼져 있어. App에서 Show Indicator를 켜."
        }

        if !global.showsDockIndicator && !(global.placementMode == .fixed && global.alwaysShowsDockIndicator) {
            return "표시가 꺼져 있어. App에서 Show Display Indicators를 켜."
        }

        if !resolved.sourceEnabled {
            return "현재 언어의 Show Indicator를 켜."
        }

        if resolved.style == .none {
            return "Style이 None이어서 표시기가 숨겨져 있어."
        }
        if resolved.opacity == 0 { return "투명도가 0%야. Opacity를 높여." }
        if global.placementMode == .followCaret && !hasAccessibilityAccess {
            return "Follow Caret를 사용하려면 손쉬운 사용 권한을 허용해."
        }
        if sections.first(where: { $0.0 == resolved.source })?.1.imageUnavailable == true {
            return "PNG를 읽을 수 없어. 현재 언어의 Custom PNG를 다시 선택해."
        }

        return "\(resolved.style.displayLabel)  \(Int(resolved.size.rounded()))pt  \(Int((resolved.opacity * 100).rounded()))%"
    }

    private func configureGlobalSizeValueField() {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: IndicatorSizePolicy.minimum)
        formatter.usesGroupingSeparator = false

        globalSizeValueLabel.formatter = formatter
        globalSizeValueLabel.isEditable = true
        globalSizeValueLabel.isSelectable = true
        globalSizeValueLabel.isBezeled = true
        globalSizeValueLabel.drawsBackground = true
        globalSizeValueLabel.controlSize = .small
    }

    private func configureDisplayIndicatorButtons() {
        for button in [
            addDisplayIndicatorButton,
            removeDisplayIndicatorButton,
            fourCornerPresetButton,
            eightEdgePresetButton,
            openDisplayIndicatorLayoutButton,
            resetDisplayIndicatorsButton,
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
    }

    private func setGlobalSizeControls(to size: Double) {
        let normalizedSize = IndicatorSizePolicy.normalized(
            size,
            fallback: settingsStore.settings.global.style.fallbackSize
        )
        globalSizeSlider.minValue = IndicatorSizePolicy.minimum
        globalSizeSlider.maxValue = max(IndicatorSizePolicy.sliderMaximum, normalizedSize)
        globalSizeSlider.doubleValue = normalizedSize
        globalSizeValueLabel.stringValue = String(Int(normalizedSize.rounded()))
    }

    private func decimalLabel(for value: Double) -> String {
        String(format: "%.2f", min(max(value, 0), 1))
    }

    private func applyGlobalAppearance(size: Double? = nil, opacity: Double? = nil) {
        settingsStore.update { settings in
            if let size {
                settings.global.size = size
            }

            if let opacity {
                settings.global.opacity = min(max(opacity, 0), 1)
            }

            for source in InputSourceState.allCases {
                var sourceSettings = settings.perSource[source]
                sourceSettings.isOverrideEnabled = true

                if let size {
                    sourceSettings.size = size
                }

                if let opacity {
                    sourceSettings.opacity = min(max(opacity, 0), 1)
                }

                settings.perSource[source] = sourceSettings
            }
        }
    }

    @objc private func masterChanged() {
        guard !isSyncingUI else { return }
        settingsStore.updateGlobal { global in
            global.masterEnabled = self.masterSwitch.state == .on
        }
    }

    @objc private func menuBarVisibilityChanged() {
        guard !isSyncingUI else { return }
        settingsStore.updateGlobal { global in
            global.showsMenuBarIcon = self.menuBarSwitch.state == .on
        }
    }

    @objc private func dockIndicatorVisibilityChanged() {
        guard !isSyncingUI else { return }
        settingsStore.updateGlobal { global in
            global.showsDockIndicator = self.dockIndicatorSwitch.state == .on
            if !global.showsDockIndicator {
                global.alwaysShowsDockIndicator = false
            }
        }
    }

    @objc private func alwaysShowChanged() {
        guard !isSyncingUI else { return }
        settingsStore.updateGlobal { global in
            global.alwaysShowsDockIndicator = self.alwaysShowSwitch.state == .on
            if global.alwaysShowsDockIndicator {
                global.showsDockIndicator = true
            }
        }
    }

    @objc private func dockIdleChanged() {
        guard !isSyncingUI else { return }
        let seconds = dockIdleSlider.doubleValue.rounded()
        dockIdleSlider.doubleValue = seconds
        dockIdleValueLabel.stringValue = dockIdleLabel(for: seconds)
        settingsStore.updateGlobal { global in
            global.dockIndicatorIdleSeconds = seconds
        }
    }

    @objc private func placementChanged() {
        guard !isSyncingUI else { return }
        let mode: IndicatorPlacementMode = placementControl.selectedSegment == 0 ? .fixed : .followCaret
        guard mode != settingsStore.settings.global.placementMode else { return }
        settingsStore.updateGlobal { global in
            global.placementMode = mode
        }
        if mode == .followCaret {
            onSelectFollowCaret?()
        }
    }

    @objc private func globalSizeChanged() {
        guard !isSyncingUI else { return }
        let value = IndicatorSizePolicy.normalized(
            globalSizeSlider.doubleValue.rounded(),
            fallback: settingsStore.settings.global.style.fallbackSize
        )
        setGlobalSizeControls(to: value)
        applyGlobalAppearance(size: value)
    }

    @objc private func globalSizeTextChanged() {
        guard !isSyncingUI else { return }

        let fallbackSize = settingsStore.settings.global.size
        let trimmedValue = globalSizeValueLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawValue = Double(trimmedValue), rawValue.isFinite else {
            setGlobalSizeControls(to: fallbackSize)
            return
        }

        let value = IndicatorSizePolicy.normalized(
            rawValue.rounded(),
            fallback: settingsStore.settings.global.style.fallbackSize
        )
        setGlobalSizeControls(to: value)
        applyGlobalAppearance(size: value)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === globalSizeValueLabel else { return }
        globalSizeTextChanged()
    }

    @objc private func globalOpacityChanged() {
        guard !isSyncingUI else { return }
        let value = min(max(globalOpacitySlider.doubleValue, 0), 1)
        globalOpacityValueLabel.stringValue = decimalLabel(for: value)
        applyGlobalAppearance(opacity: value)
    }

    @objc private func beginShortcutCapture() {
        stopCapturingShortcut()
        shortcutButton.title = "단축키 입력 · Esc 취소"

        shortcutCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handleCaptureEvent(event)
        }
    }

    private func handleCaptureEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDown || event.keyCode == UInt16(kVK_Tab) {
            stopCapturingShortcut()
            return event
        }
        captureShortcut(event)
        return nil
    }

    private func captureShortcut(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            stopCapturingShortcut()
            return
        }
        guard let shortcut = shortcut(from: event) else {
            shortcutButton.title = "보조 키 2개 이상 + 일반 키"
            return
        }
        stopCapturingShortcut()
        guard onRegisterShortcut?(shortcut) != false else {
            setShortcutStatus(shortcutAvailable
                ? "새 단축키를 등록할 수 없어. 기존 단축키를 유지했어. 다른 조합을 선택해."
                : "단축키를 등록할 수 없어. 다른 조합을 선택해.")
            return
        }
        updateShortcutAvailability(true)
        settingsStore.updateGlobal { $0.alwaysShowToggleShortcut = shortcut }
    }

    @objc private func addDisplayIndicator() {
        let screenSize = presetReferenceScreenSize()
        let placement = DisplayIndicatorLayoutWindowController.newPlacement(
            among: settingsStore.settings.global.displayIndicators,
            screenSize: screenSize,
            indicatorSize: currentDisplayIndicatorSize(fittingIn: screenSize)
        )
        settingsStore.updateGlobal { global in
            global.showsDockIndicator = true
            global.displayIndicators.append(placement)
        }
    }

    @objc private func removeDisplayIndicator() {
        settingsStore.updateGlobal { global in
            guard global.displayIndicators.count > 1 else { return }
            global.displayIndicators.removeLast()
        }
    }

    @objc private func applyFourCornerPreset() {
        applyDisplayIndicatorPreset(anchors: DisplayIndicatorEdgeAnchor.fourCorners)
    }

    @objc private func applyEightEdgePreset() {
        applyDisplayIndicatorPreset(anchors: DisplayIndicatorEdgeAnchor.eightEdges)
    }

    private func applyDisplayIndicatorPreset(anchors: [DisplayIndicatorEdgeAnchor]) {
        let referenceScreenSize = presetReferenceScreenSize()
        let indicatorSize = currentDisplayIndicatorSize(fittingIn: referenceScreenSize)

        settingsStore.updateGlobal { global in
            global.showsDockIndicator = true
            global.displayIndicators = DisplayIndicatorPlacement.preset(
                anchors: anchors,
                referenceScreenSize: referenceScreenSize,
                indicatorSize: indicatorSize
            )
        }
    }

    private func presetReferenceScreenSize() -> CGSize {
        let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.frame.size ?? CGSize(width: 1440, height: 900)
    }

    private func currentDisplayIndicatorSize(fittingIn screenSize: CGSize) -> CGSize {
        let resolved = settingsStore.settings.resolvedIndicatorSettings(for: currentSnapshot.state)
        let fitted = HaloView.settings(resolved, fittingIn: screenSize)
        return HaloView.visualSize(for: fitted)
    }

    @objc private func openDisplayIndicatorLayout() {
        onOpenDisplayIndicatorLayout?()
    }

    @objc private func resetDisplayIndicators() {
        settingsStore.updateGlobal { global in
            global.displayIndicators = [.defaultBottomLeft()]
        }
    }

    @objc private func requestAccessibilityAccess() {
        onRequestAccessibilityAccess?()
    }

    @objc private func refreshAccessibilityAccess(_ notification: Notification) {
        refreshAccessibilityStatus()
        if window?.isVisible == true, !libraryTask.isRunning { reloadAssetLibrary() }
    }

    func refreshAccessibilityStatus() {
        let granted = AXIsProcessTrusted()
        guard granted != hasAccessibilityAccess else { return }
        hasAccessibilityAccess = granted
        updateAccessibilityControls(for: settingsStore.settings.global.placementMode)
        effectiveLabel.stringValue = effectiveSummary(settingsStore.effectiveSettings(for: currentSnapshot.state))
    }

    private func updateAccessibilityControls(for mode: IndicatorPlacementMode) {
        let global = settingsStore.settings.global
        if mode == .followCaret {
            accessibilityInfoLabel.stringValue = hasAccessibilityAccess
                ? "손쉬운 사용이 허용되어 커서 위치를 확인할 수 있어."
                : "시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 이 앱을 허용해."
            requestAccessibilityButton.title = "Open Accessibility Settings…"
            requestAccessibilityButton.isHidden = hasAccessibilityAccess
        } else if !settingsStore.effectiveSettings(for: currentSnapshot.state).shouldDisplay ||
                  !(global.showsDockIndicator || global.alwaysShowsDockIndicator) {
            accessibilityInfoLabel.stringValue = "표시기가 꺼져 있을 때는 키보드 활동을 감지하지 않아."
            requestAccessibilityButton.isHidden = true
        } else if global.alwaysShowsDockIndicator || global.dockIndicatorIdleSeconds == 0 {
            accessibilityInfoLabel.stringValue = "표시기를 계속 띄울 때는 키보드 활동을 감지할 필요가 없어."
            requestAccessibilityButton.isHidden = true
        } else {
            accessibilityInfoLabel.stringValue = hasAccessibilityAccess
                ? "손쉬운 사용이 허용되어 다른 앱에서도 키보드 활동을 감지할 수 있어."
                : "다른 앱에서 키보드 활동을 감지하려면 손쉬운 사용 권한이 필요해."
            requestAccessibilityButton.title = "Request Accessibility Access"
            requestAccessibilityButton.isHidden = hasAccessibilityAccess
        }
        updateCaretHelperControls(for: mode)
    }

    func updateCaretHelper(_ state: CaretHelperBridge.State) {
        guard state != caretHelperState else { return }
        caretHelperState = state
        let buttonWasHidden = installCaretHelperButton.isHidden
        let labelWasHidden = caretHelperLabel.isHidden
        updateCaretHelperControls(for: settingsStore.settings.global.placementMode)
        if window?.isVisible == true,
           buttonWasHidden != installCaretHelperButton.isHidden || labelWasHidden != caretHelperLabel.isHidden {
            adjustWindowToContent(animated: false)
        }
    }

    private func updateCaretHelperControls(for mode: IndicatorPlacementMode) {
        caretHelperLabel.isHidden = mode != .followCaret || !hasAccessibilityAccess || caretHelperState == .inactive
        installCaretHelperButton.isHidden = true
        installCaretHelperButton.title = "Install Caret Helper…"
        guard !caretHelperLabel.isHidden else { return }
        switch caretHelperState {
        case .needsInstallation:
            caretHelperLabel.stringValue = "지원하는 편집기의 빈 입력칸에서도 커서를 찾으려면 보조 팔레트를 설치해."
            installCaretHelperButton.isHidden = false
        case .failed(let message):
            caretHelperLabel.stringValue = "\(message) 최신 버전이 설치되어 있으면 파일을 복사하지 않고 다시 연결해."
            installCaretHelperButton.title = "Retry Caret Helper…"
            installCaretHelperButton.isHidden = false
        case .waiting:
            caretHelperLabel.stringValue = "보조 팔레트가 입력칸을 기다리고 있어."
        case .connected:
            caretHelperLabel.stringValue = "보조 팔레트가 연결됐어."
        case .inactive:
            break
        }
    }

    @objc private func confirmCaretHelperInstall() {
        guard let window, !installCaretHelperButton.isHidden else { return }
        let alert = NSAlert()
        if case .failed = caretHelperState {
            alert.messageText = "보조 팔레트 연결을 다시 시도할까?"
            alert.informativeText = "최신 버전이 설치되어 있으면 파일을 복사하지 않고 다시 연결해. 설치나 업데이트가 필요하면 ~/Library/Input Methods에 저장해. 선택한 키보드는 그대로 유지돼."
            alert.addButton(withTitle: "Retry")
        } else {
            alert.messageText = "보조 팔레트를 설치할까?"
            alert.informativeText = "이 Mac의 ~/Library/Input Methods에 보조 팔레트를 설치해. Follow Caret를 쓰는 동안 빈 입력칸의 커서 위치를 앱에 알려 줘. 선택한 키보드는 그대로 유지돼."
            alert.addButton(withTitle: "Install")
        }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn,
                  self.settingsStore.settings.global.placementMode == .followCaret,
                  AXIsProcessTrusted() else { return }
            self.onInstallCaretHelper?()
        }
    }

    @objc private func resetAll() {
        for (_, section) in sections { section.cancelImport() }
        settingsStore.update { settings in
            for source in InputSourceState.allCases {
                settings.perSource[source] = AppSettings.defaultSourceSettings(for: source, global: settings.global)
            }
        }
        for (_, section) in sections { section.restoreBadgeControls() }
    }

    @objc private func handleQuit() {
        onQuit?()
    }

    private func hideDockIconSoon() {
        guard ProcessInfo.processInfo.environment["INPUT_AWARENESS_FORCE_REGULAR"] != "1" else { return }
        DispatchQueue.main.async { [weak self] in
            guard self?.window != nil else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func bringSettingsWindowToFront() {
        guard let window else { return }

        NSApp.activateForSettings()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeKey()
    }

    private func scheduleForegroundPass(after delay: TimeInterval) {
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.window?.isVisible == true, self.window?.isKeyWindow == false else { return }
            self.bringSettingsWindowToFront()
        }
        foregroundWorkItems.append(workItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func cancelForegroundWorkItems() {
        foregroundWorkItems.forEach { $0.cancel() }
        foregroundWorkItems.removeAll()
    }

    private func stopCapturingShortcut() {
        if let shortcutCaptureMonitor {
            NSEvent.removeMonitor(shortcutCaptureMonitor)
            self.shortcutCaptureMonitor = nil
            shortcutButton.title = settingsStore.settings.global.alwaysShowToggleShortcut.displayLabel
        }
    }

    private func shortcut(from event: NSEvent) -> KeyboardShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0

        if flags.contains(.control) {
            modifiers |= UInt32(controlKey)
        }
        if flags.contains(.option) {
            modifiers |= UInt32(optionKey)
        }
        if flags.contains(.shift) {
            modifiers |= UInt32(shiftKey)
        }
        if flags.contains(.command) {
            modifiers |= UInt32(cmdKey)
        }

        let modifierCount = [
            UInt32(controlKey),
            UInt32(optionKey),
            UInt32(shiftKey),
            UInt32(cmdKey),
        ].filter { modifiers & $0 != 0 }.count

        guard modifierCount >= 2 else {
            return nil
        }

        let rawKeyLabel = event.charactersIgnoringModifiers?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard let rawKeyLabel, !rawKeyLabel.isEmpty else {
            return nil
        }

        return KeyboardShortcut(
            keyCode: UInt32(event.keyCode),
            modifiers: modifiers,
            keyLabel: KeyboardShortcut.keyLabel(for: UInt32(event.keyCode), fallback: rawKeyLabel)
        )
    }

    private func dockIdleLabel(for seconds: Double) -> String {
        if seconds <= 0 {
            return "Always"
        }

        return "\(Int(seconds.rounded()))s"
    }
}
