
extension ControlPanelController {
    func checkControls() {
        waitForSettings { !libraryTask.isRunning }
        precondition(globalOpacitySlider.accessibilityLabel() == "Global Opacity")
        for (_, section) in sections {
            precondition(section.sizeSlider.accessibilityLabel() == "\(section.titleText) Size")
            precondition(section.sizeValueLabel.accessibilityLabel() == "\(section.titleText) Size in points")
            precondition(section.badgeTextField.accessibilityLabel() == "\(section.titleText) Badge Text")
            precondition(section.badgeTextField.focusRingType != .none)
        }
        update(snapshot: korean)
        precondition(statusLabel.stringValue.contains("두벌식") && !koreanSection.activeTag.isHidden)
        hasAccessibilityAccess = true
        placementControl.selectedSegment = 1
        sendTestAction(placementControl)
        precondition(effectiveLabel.stringValue.contains("Show Display Indicators"))
        precondition(!store.settings.global.showsDockIndicator && fixedLayoutControls.isHidden)
        dockIndicatorSwitch.performClick(nil)
        precondition(store.settings.global.showsDockIndicator && effectiveLabel.stringValue.contains("18pt"))
        updateCaretHelper(.failed("Connection failed."))
        precondition(!installCaretHelperButton.isHidden && installCaretHelperButton.title.contains("Retry"))
        precondition(caretHelperLabel.stringValue.contains("복사하지 않고"))
        updateCaretHelper(.needsInstallation)
        precondition(installCaretHelperButton.title.contains("Install"))
        hasAccessibilityAccess = false
        updateAccessibilityControls(for: .followCaret)
        precondition(installCaretHelperButton.isHidden && !requestAccessibilityButton.isHidden)
        hasAccessibilityAccess = true
        placementControl.selectedSegment = 0
        sendTestAction(placementControl)
        precondition(requestAccessibilityButton.isHidden && !fixedLayoutControls.isHidden)
        hasAccessibilityAccess = false
        store.updateGlobal { $0.dockIndicatorIdleSeconds = 0 }
        precondition(requestAccessibilityButton.isHidden && accessibilityInfoLabel.stringValue.contains("계속"))
        store.updateGlobal { $0.dockIndicatorIdleSeconds = 5; $0.alwaysShowsDockIndicator = true }
        precondition(requestAccessibilityButton.isHidden)
        store.updateGlobal { $0.alwaysShowsDockIndicator = false }
        precondition(!requestAccessibilityButton.isHidden)
        store.updateOverride(for: .english) { $0.isEnabled = false }
        update(snapshot: english)
        precondition(requestAccessibilityButton.isHidden)
        update(snapshot: korean)
        precondition(!requestAccessibilityButton.isHidden)
        store.updateOverride(for: .english) { $0.isEnabled = true }

        store.updateGlobal { $0.dockIndicatorIdleSeconds = 90 }
        precondition(dockIdleSlider.doubleValue == 90 && dockIdleValueLabel.stringValue == "90s")
        globalSizeValueLabel.stringValue = "29"
        sendTestAction(globalSizeValueLabel)
        precondition(globalSizeSlider.doubleValue == 29 && koreanSection.sizeSlider.doubleValue == 29)
        globalOpacitySlider.doubleValue = 0
        sendTestAction(globalOpacitySlider)
        precondition(effectiveLabel.stringValue.contains("0%"))
        globalOpacitySlider.doubleValue = 1
        sendTestAction(globalOpacitySlider)

        let original = store.settings.global.alwaysShowToggleShortcut
        func key(_ keyCode: Int) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: window!.windowNumber, context: nil, characters: "",
                             charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode))!
        }
        shortcutButton.performClick(nil)
        precondition(handleCaptureEvent(key(kVK_ANSI_K)) == nil && shortcutCaptureMonitor != nil)
        let tab = key(kVK_Tab)
        precondition(handleCaptureEvent(tab) === tab && shortcutCaptureMonitor == nil)
        shortcutButton.performClick(nil)
        precondition(handleCaptureEvent(key(kVK_Escape)) == nil && shortcutCaptureMonitor == nil)
        shortcutButton.performClick(nil)
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        precondition(shortcutCaptureMonitor == nil && shortcutButton.title == original.displayLabel)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option,.control],
                                     timestamp: 0, windowNumber: window!.windowNumber, context: nil,
                                     characters: "k", charactersIgnoringModifiers: "k", isARepeat: false,
                                     keyCode: UInt16(kVK_ANSI_K))!
        updateShortcutAvailability(false)
        precondition(!shortcutStatusLabel.isHidden)
        updateShortcutAvailability(true)
        onRegisterShortcut = { _ in false }
        shortcutButton.performClick(nil)
        captureShortcut(event)
        precondition(store.settings.global.alwaysShowToggleShortcut == original)
        precondition(shortcutButton.title == original.displayLabel && !shortcutStatusLabel.isHidden)
        onRegisterShortcut = { _ in
            precondition(store.settings.global.alwaysShowToggleShortcut == original)
            return true
        }
        shortcutButton.performClick(nil)
        captureShortcut(event)
        precondition(shortcutStatusLabel.isHidden && shortcutButton.title == "Control+Option+K")
        precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
        let writes = defaults.writes
        var attempts = 0
        onRegisterShortcut = { _ in
            attempts += 1
            return attempts.isMultiple(of: 2)
        }
        for i in 1...12 {
            sendTestAction(shortcutButton)
            captureShortcut(event)
            precondition(shortcutCaptureMonitor == nil && shortcutStatusLabel.isHidden == i.isMultiple(of: 2))
            precondition(shortcutButton.title == "Control+Option+K" && defaults.writes == writes)
        }
        onRegisterShortcut = nil
        print("PASS display gates, helper retry, idle slider, shortcut failure and success")
    }

    func checkBadges() throws {
        let k = koreanSection
        k.disclosureButton.performClick(nil)
        k.badgeTextField.stringValue = "나비"
        sendTestAction(k.badgeTextField)
        k.badgeCornerRadiusSlider.doubleValue = 12
        sendTestAction(k.badgeCornerRadiusSlider)
        k.badgeBackgroundWell.color = .systemYellow
        sendTestAction(k.badgeBackgroundWell)
        let draft = k.currentBadgeDraft()
        let preview = k.badgePreviewImageView.image
        let reads = files.directoryReads
        precondition(reads > 0)
        k.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: k.badgeTextField))
        hasAccessibilityAccess = !AXIsProcessTrusted()
        refreshAccessibilityStatus()
        refreshAccessibilityStatus()
        precondition(requestAccessibilityButton.isHidden == AXIsProcessTrusted())
        precondition(!libraryTask.isRunning)
        for i in 1...10 {
            globalOpacitySlider.doubleValue = 1 - Double(i) / 100
            sendTestAction(globalOpacitySlider)
        }
        englishSection.sizeSlider.doubleValue = 115
        sendTestAction(englishSection.sizeSlider)
        update(snapshot: english)
        update(snapshot: korean)
        precondition(k.currentBadgeDraft() == draft && k.badgePreviewImageView.image === preview)
        precondition(reads == files.directoryReads)
        k.generateBadgeButton.performClick(nil)
        let first = store.settings.perSource.korean.customImagePath!
        precondition(k.previewImageView.image != nil && store.settings.perSource.korean.generatedBadge == draft)
        k.badgeTextField.stringValue = "ABCDEFGHIJKLM"
        sendTestAction(k.badgeTextField)
        precondition(!k.generateBadgeButton.isEnabled && !k.badgeLengthHint.isHidden)
        k.badgeTextField.stringValue = "가나다라마바사아자차카타"
        sendTestAction(k.badgeTextField)
        precondition(k.generateBadgeButton.isEnabled && k.badgeLengthHint.isHidden)
        k.generateBadgeButton.performClick(nil)
        precondition(store.settings.perSource.korean.generatedBadge?.text == "가나다라마바사아자차카타")

        let secondPanel = ControlPanelController(settingsStore: store, imageAssetStore: assets)
        let other = secondPanel.koreanSection
        waitForSettings { !libraryTask.isRunning && !secondPanel.libraryTask.isRunning }
        let firstItem = other.assetPopup.itemArray.first { $0.representedObject as? String == first }!
        secondPanel.reloadAssetLibrary()
        waitForSettings { !secondPanel.libraryTask.isRunning }
        precondition(other.assetPopup.itemArray.contains { $0 === firstItem })
        other.assetPopup.select(other.assetPopup.itemArray.first { $0.representedObject as? String == first }!)
        sendTestAction(other.assetPopup)
        waitForSettings { !other.importTask.isRunning && !other.recipeTask.isRunning && !k.recipeTask.isRunning }
        precondition(store.settings.perSource.korean.customImagePath == first)
        precondition(other.currentBadgeDraft() == draft && k.currentBadgeDraft() == draft)
        precondition(other.currentUploadedAssets.count == 2)
        let snapshot = store.settings
        let bad = sandbox.appendingPathComponent("bad.png")
        try Data("not a PNG".utf8).write(to: bad)
        k.importPNG(from: bad)
        waitForSettings { !k.importTask.isRunning }
        precondition(store.settings == snapshot && k.assetPathLabel.stringValue.contains("실패"))
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(image.bitmapData!, 0, image.bytesPerRow * image.pixelsHigh)
        try image.representation(using: .png, properties: [:])!.write(to: bad)
        k.importPNG(from: bad)
        waitForSettings { !k.importTask.isRunning }
        precondition(store.settings == snapshot && k.assetPathLabel.stringValue.contains("투명"))
        store.updateOverride(for: .unknown) { $0.style = .customImage; $0.customImagePath = bad.path }
        update(snapshot: .unknown)
        waitForSettings { !libraryTask.isRunning && !unknownSection.previewTask.isRunning }
        precondition(unknownSection.imageUnavailable && effectiveLabel.stringValue.contains("PNG"))
        try Data(contentsOf: URL(fileURLWithPath: first)).write(to: bad, options: .atomic)
        reloadAssetLibrary()
        waitForSettings { !libraryTask.isRunning && !unknownSection.previewTask.isRunning }
        precondition(!unknownSection.imageUnavailable && unknownSection.previewImageView.image != nil)
        precondition(!effectiveLabel.stringValue.contains("PNG를 읽을 수 없어"))
        precondition(k.currentBadgeDraft() == draft)
        update(snapshot: korean)
        let sourceURL = URL(fileURLWithPath: first)
        let old = sourceURL.deletingLastPathComponent().appendingPathComponent("editable-badge-korean-123-한.png")
        try FileManager.default.copyItem(at: sourceURL, to: old)
        syncUI(from: store.settings, reloadLibrary: true)
        waitForSettings { !libraryTask.isRunning }
        k.assetPopup.select(k.assetPopup.itemArray.first { $0.representedObject as? String == old.path }!)
        sendTestAction(k.assetPopup)
        waitForSettings { !k.importTask.isRunning }
        precondition(k.currentBadgeDraft().text == "한")
        let legacy = GeneratedIndicatorBadgeSettings(text: "이전", strokeWidth: 7, cornerRadius: 13)
        try JSONEncoder().encode(legacy).write(to: old.appendingPathExtension("json"))
        k.importPNG(from: old)
        waitForSettings { !k.importTask.isRunning }
        precondition(k.currentBadgeDraft() == legacy)
        k.clearButton.performClick(nil)
        precondition(store.settings.perSource.korean.customImagePath == nil && k.currentSettings.generatedBadge == nil)
        print("PASS drafts, independent recipes, old PNG selection, invalid/transparent images and 12-character limit")
    }

    func checkBadgeRecipes() throws {
        let k = koreanSection
        func settle() {
            waitForSettings { !libraryTask.isRunning && !k.recipeTask.isRunning &&
                !k.previewTask.isRunning && !k.importTask.isRunning }
        }
        let barrier = SettingsAssetTask()
        func finishBackgroundWork() {
            let done = DispatchSemaphore(value: 0)
            barrier.start({ done.signal() }) { _ in }
            precondition(done.wait(timeout: .now() + 2) == .success)
        }
        let defaultBadge = GeneratedIndicatorBadgeSettings.defaultForSource(.korean)
        k.badgeTextField.stringValue = "연결/확인"
        k.badgeBackgroundWell.color = .systemGreen
        k.badgeCornerRadiusSlider.doubleValue = 9
        sendTestAction(k.badgeTextField)
        let draft = k.currentBadgeDraft()
        sendTestAction(k.generateBadgeButton)
        precondition(k.recipe?.isCurrent == true && !k.recipeTask.isRunning,
                     "Use the files just published without a second read")
        settle()
        let url = URL(fileURLWithPath: store.settings.perSource.korean.customImagePath!)
        let metadataURL = url.appendingPathExtension("json")
        let png = try Data(contentsOf: url)
        let metadata = try Data(contentsOf: metadataURL)
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        precondition(k.currentBadgeDraft() == draft && k.recipe?.badge == draft)
        let initialWrites = defaults.writes

        // Same file length and mtime, but different bytes. A stamp alone cannot validate the recipe.
        var changed = png
        changed[changed.count / 2] ^= 1
        try changed.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        reloadAssetLibrary()
        settle()
        precondition(k.recipe != nil && k.recipe?.badge == nil && k.currentBadgeDraft() == defaultBadge)

        // A valid external image is still usable. It must not borrow the saved text or colors.
        let replacement = try assets.generateBadgePNG(.init(text: "교체"), source: .korean)
        let replacementData = try Data(contentsOf: replacement.url)
        try replacementData.write(to: url, options: .atomic)
        reloadAssetLibrary()
        settle()
        precondition(k.previewImageView.image != nil && k.currentBadgeDraft() == defaultBadge)
        precondition(k.assetPathLabel.stringValue.contains("이미지만"))
        let reopened = ControlPanelController(settingsStore: store, imageAssetStore: assets)
        let other = reopened.koreanSection
        waitForSettings { !reopened.libraryTask.isRunning && !other.recipeTask.isRunning && !other.previewTask.isRunning }
        precondition(other.currentBadgeDraft() == defaultBadge && other.previewImageView.image != nil)
        precondition(defaults.writes == initialWrites)
        k.importPNG(from: url)
        settle()
        precondition(store.settings.perSource.korean.generatedBadge == nil)
        precondition(store.settings.perSource.korean.customImagePath == url.path)

        // Do not fall back to the filename or an old defaults entry for a v2 badge.
        try png.write(to: url, options: .atomic)
        try FileManager.default.removeItem(at: metadataURL)
        reloadAssetLibrary()
        settle()
        precondition(k.currentBadgeDraft() == defaultBadge)
        var altered = try JSONSerialization.jsonObject(with: metadata) as! [String: Any]
        var changedBadge = altered["badge"] as! [String: Any]
        changedBadge["text"] = "다른 문구"
        altered["badge"] = changedBadge
        try JSONSerialization.data(withJSONObject: altered).write(to: metadataURL)
        reloadAssetLibrary()
        settle()
        precondition(k.recipe?.badge == nil && k.currentBadgeDraft() == defaultBadge)
        try metadata.write(to: metadataURL, options: .atomic)
        reloadAssetLibrary()
        settle()
        precondition(k.currentBadgeDraft() == draft)

        // Delay delivery on main until a new draft is present or a window has closed.
        try metadata.write(to: metadataURL, options: .atomic)
        k.refreshBadgeRecipe()
        precondition(k.recipeTask.isRunning && !k.generateBadgeButton.isEnabled)
        let closing = ControlPanelController(settingsStore: store, imageAssetStore: assets)
        finishBackgroundWork()
        k.badgeTextField.stringValue = "새 초안"
        sendTestAction(k.badgeTextField)
        precondition(k.generateBadgeButton.isEnabled)
        closing.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: closing.window))
        waitForSettings { !barrier.isRunning }
        precondition(k.currentBadgeDraft().text == "새 초안" && k.recipe?.badge == draft)
        precondition(closing.koreanSection.recipe == nil && !closing.koreanSection.recipeTask.isRunning)

        // The files can change after a background selection was verified but before acceptance.
        k.importPNG(from: url)
        finishBackgroundWork()
        try replacementData.write(to: url, options: .atomic)
        waitForSettings { !barrier.isRunning }
        precondition(store.settings.perSource.korean.generatedBadge == nil && k.assetPathLabel.stringValue.contains("실패"))
        precondition(k.currentBadgeDraft().text == "새 초안")
        sendTestAction(k.generateBadgeButton)
        settle()
        precondition(store.settings.perSource.korean.customImagePath != url.path)
        let remainingImage = try Data(contentsOf: url)
        let remainingMetadata = try Data(contentsOf: metadataURL)
        precondition(remainingImage == replacementData && remainingMetadata == metadata)
        sendTestAction(k.clearButton)
        print("PASS linked badge, stale/corrupt/missing metadata, reopen, replacement, new draft, close and no overwrite")
    }

    func checkAsyncResults() throws {
        let k = koreanSection
        let source = try assets.generateBadgePNG(.init(text: "늦음"), source: .korean)
        let latest = try assets.generateBadgePNG(.init(text: "최신"), source: .korean)
        let before = store.settings
        let barrier = SettingsAssetTask()
        // Wait on the serial file queue, keeping its completion queued on main until after cancellation.
        func queueResult(_ section: SourceWorkspaceSection) {
            section.importPNG(from: source.url)
            let done = DispatchSemaphore(value: 0)
            barrier.start({ done.signal() }) { _ in }
            precondition(done.wait(timeout: .now() + 2) == .success)
            precondition(section.importTask.isRunning && section.uploadButton.title == "Cancel")
        }
        queueResult(k)
        sendTestAction(k.uploadButton)
        waitForSettings { !barrier.isRunning }
        precondition(!k.importTask.isRunning && store.settings == before)
        queueResult(k)
        sendTestAction(k.resetButton)
        waitForSettings { !barrier.isRunning }
        precondition(k.currentSettings.customImagePath == nil)
        let afterReset = store.settings
        queueResult(k)
        k.badgeTextField.stringValue = "초안 유지"
        sendTestAction(k.badgeTextField)
        waitForSettings { !barrier.isRunning }
        precondition(store.settings == afterReset && k.badgeTextField.stringValue == "초안 유지")
        queueResult(k)
        let writes = defaults.writes
        k.importPNG(from: latest.url)
        waitForSettings { !k.importTask.isRunning && !libraryTask.isRunning }
        precondition(k.currentBadgeDraft().text == "최신" && defaults.writes == writes + 1)
        let closing = ControlPanelController(settingsStore: store, imageAssetStore: assets)
        queueResult(closing.koreanSection)
        closing.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: closing.window))
        waitForSettings { !barrier.isRunning }
        precondition(!closing.libraryTask.isRunning && !closing.koreanSection.importTask.isRunning)
        precondition(k.currentBadgeDraft().text == "최신" && defaults.writes == writes + 1)
        k.clearButton.performClick(nil)
        print("PASS cancel, reset, edit, supersede and close after PNG validation finishes but before the UI callback")
    }

    func checkLayout() {
        eightEdgePresetButton.performClick(nil)
        let k = koreanSection
        k.badgeTextField.stringValue = "초안"
        sendTestAction(k.badgeTextField)
        let image = k.badgePreviewImageView.image
        waitForSettings { !libraryTask.isRunning }
        let reads = files.directoryReads
        DisplayIndicatorLayoutWindowController.checkDragging()
        precondition(files.directoryReads == reads && k.badgePreviewImageView.image === image)
        precondition(k.badgeTextField.stringValue == "초안")
        addDisplayIndicatorButton.performClick(nil)
        addDisplayIndicatorButton.performClick(nil)
        let last = store.settings.global.displayIndicators.suffix(2)
        precondition(last.first!.originX < 0 && last.last!.originX >= 0)
        precondition(last.last!.referenceScreenSize != nil)
        precondition(store.settings.global.displayIndicators.count == 10)
        let placements = store.settings.global.displayIndicators
        for mode in [1, 0] {
            placementControl.selectedSegment = mode
            sendTestAction(placementControl)
            precondition(store.settings.global.displayIndicators == placements)
        }
        print("PASS no asset refresh during drag, separate new indicators, fixed layout roundtrip")
    }

    func checkReset() {
        store.updateGlobal { $0.showsMenuBarIcon = false; $0.placementMode = .followCaret }
        let before = store.settings.global
        resetAllButton.performClick(nil)
        precondition(store.settings.global == before)
        for (source, section) in sections {
            precondition(store.settings.perSource[source] == AppSettings.defaultSourceSettings(for: source, global: before))
            precondition(section.currentBadgeDraft().text == GeneratedIndicatorBadgeSettings.defaultForSource(source).text)
        }
        precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
        print("PASS reset only language settings and reload")
    }

    func checkScrolling() {
        store.updateGlobal { $0.placementMode = .fixed }
        for (_, section) in sections where section.detailStack.isHidden { section.disclosureButton.performClick(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        adjustWindowToContent(animated: false)
        window!.contentView!.layoutSubtreeIfNeeded()
        let sc = scrollViewRef!, doc = documentViewRef!
        let limit = (window!.screen ?? NSScreen.main)!.visibleFrame.height * 0.82
        precondition(window!.frame.height <= limit + 1)
        // Force a compact viewport even on displays tall enough to fit all sections.
        window!.setContentSize(NSSize(width: 570, height: 450))
        windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        let compactHeight = window!.frame.height
        syncUI(from: store.settings, reloadLibrary: true)
        waitForSettings { !libraryTask.isRunning }
        adjustWindowToContent(animated: false)
        precondition(window!.frame.height == compactHeight)
        window!.contentView!.layoutSubtreeIfNeeded()
        precondition(sc.hasVerticalScroller && sc.contentView.bounds.height <= 451 && doc.frame.height > sc.contentView.bounds.height)
        // AppKit can animate wheel movement asynchronously, even in an offscreen window.
        func waitForControl(_ view: NSView) {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while !sc.documentVisibleRect.contains(doc.convert(view.bounds, from: view)) {
                precondition(ProcessInfo.processInfo.systemUptime < deadline,
                             "Expected \(doc.convert(view.bounds, from: view)) in \(sc.documentVisibleRect)")
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        }
        func scroll(_ delta: Int32, to target: NSView) {
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: delta, wheel2: 0, wheel3: 0)!
            sc.scrollWheel(with: NSEvent(cgEvent: wheel)!)
            waitForControl(target)
        }

        _ = statusLabel.scrollToVisible(statusLabel.bounds)
        waitForControl(statusLabel)
        let top = sc.documentVisibleRect.minY
        scroll(-5000, to: unknownSection.resetButton)
        let moved = abs(sc.documentVisibleRect.minY - top)
        precondition(moved > 200)
        scroll(5000, to: statusLabel)
        print("PASS wheel top → bottom → top, moved", moved)
    }
}
