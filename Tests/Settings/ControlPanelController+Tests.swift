
extension ControlPanelController {
    func checkControls() {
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
        precondition(caretHelperLabel.stringValue.contains("without copying"))
        updateCaretHelper(.needsInstallation)
        precondition(installCaretHelperButton.title.contains("Install"))
        hasAccessibilityAccess = false
        updateAccessibilityControls(for: .followCaret)
        precondition(installCaretHelperButton.isHidden && !requestAccessibilityButton.isHidden)
        hasAccessibilityAccess = true
        placementControl.selectedSegment = 0
        sendTestAction(placementControl)
        precondition(requestAccessibilityButton.isHidden && !fixedLayoutControls.isHidden)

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
        other.assetPopup.select(other.assetPopup.itemArray.first { $0.representedObject as? String == first }!)
        sendTestAction(other.assetPopup)
        precondition(store.settings.perSource.korean.customImagePath == first)
        precondition(other.currentBadgeDraft() == draft && k.currentBadgeDraft() == draft)
        precondition(assets.listAssets().count == 2)
        let snapshot = store.settings
        let bad = sandbox.appendingPathComponent("bad.png")
        try Data("not a PNG".utf8).write(to: bad)
        k.importPNG(from: bad)
        precondition(store.settings == snapshot && k.assetPathLabel.stringValue.contains("실패"))
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(image.bitmapData!, 0, image.bytesPerRow * image.pixelsHigh)
        try image.representation(using: .png, properties: [:])!.write(to: bad)
        k.importPNG(from: bad)
        precondition(store.settings == snapshot && k.assetPathLabel.stringValue.contains("투명"))
        store.updateOverride(for: .unknown) { $0.style = .customImage; $0.customImagePath = bad.path }
        update(snapshot: .unknown)
        precondition(unknownSection.imageUnavailable && effectiveLabel.stringValue.contains("PNG"))
        update(snapshot: korean)
        let old = try assets.generateBadgePNG(.init(text: "한"), source: .korean)
        syncUI(from: store.settings, reloadLibrary: true)
        k.assetPopup.select(k.assetPopup.itemArray.first { $0.representedObject as? String == old.path }!)
        sendTestAction(k.assetPopup)
        precondition(k.currentBadgeDraft().text == "한")
        k.clearButton.performClick(nil)
        precondition(store.settings.perSource.korean.customImagePath == nil && k.currentSettings.generatedBadge == nil)
        print("PASS drafts, independent recipes, old PNG selection, invalid/transparent images and 12-character limit")
    }

    func checkLayout() {
        eightEdgePresetButton.performClick(nil)
        let k = koreanSection
        k.badgeTextField.stringValue = "초안"
        sendTestAction(k.badgeTextField)
        let image = k.badgePreviewImageView.image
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
