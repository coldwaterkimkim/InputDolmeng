
extension DisplayIndicatorLayoutWindowController {
    static func checkDragging() {
        var input = korean
        let controller = DisplayIndicatorLayoutWindowController(
            targetScreenFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
            settingsStore: store, currentSnapshotProvider: { input }
        )
        let initial = store.settings.global.displayIndicators
        let token = controller.tokenViews[initial[1].id]!
        let canvas = controller.previewCanvas
        let window = controller.window!
        window.contentView!.layoutSubtreeIfNeeded()
        func event(_ type: NSEvent.EventType, _ origin: CGPoint, dx: CGFloat = 0, dy: CGFloat = 0) -> NSEvent {
            let point = canvas.convert(CGPoint(x: origin.x + dx, y: origin.y + dy), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let start = CGPoint(x: token.frame.midX, y: token.frame.midY)
        let down = event(.leftMouseDown, start)
        precondition(window.contentView!.hitTest(down.locationInWindow) === token)
        let before = defaults.writes
        func key(_ code: Int, shift: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                         modifierFlags: shift ? [.shift] : [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            token.keyDown(with: event)
        }
        precondition(token.accessibilityLabel() == "표시기 2" && token.accessibilityPerformPress())
        token.mouseDown(with: down)
        precondition(window.firstResponder === token)
        key(kVK_UpArrow)
        token.mouseDragged(with: event(.leftMouseDragged, start, dx: 0.75))
        token.mouseUp(with: event(.leftMouseUp, start))
        precondition(store.settings.global.displayIndicators == initial && defaults.writes == before)
        store.updateOverride(for: .korean) { $0.size = 11 }
        let scale = controller.previewScale
        precondition(abs(token.frame.midY - (canvas.bounds.height - scale * 5.5)) < 0.01)
        input = english
        controller.inputSourceDidChange()
        precondition(abs(token.frame.midY - (canvas.bounds.height - scale * 57.5)) < 0.01)
        input = korean
        controller.inputSourceDidChange()
        let updated = CGPoint(x: token.frame.midX, y: token.frame.midY)
        let writes = defaults.writes
        token.mouseDown(with: event(.leftMouseDown, updated))
        for offset in 1...120 {
            token.mouseDragged(with: event(.leftMouseDragged, updated, dx: CGFloat(offset), dy: -55))
        }
        precondition(defaults.writes == writes)
        token.mouseUp(with: event(.leftMouseUp, updated, dx: 120, dy: -55))
        let moved = store.settings.global.displayIndicators
        precondition(moved[1].edgeAnchor == nil && moved[1].originY < 820)
        precondition(moved.enumerated().allSatisfy { $0.offset == 1 || $0.element == initial[$0.offset] })
        precondition(defaults.writes == writes + 1 && SettingsStore(userDefaults: defaults).settings == store.settings)
        key(kVK_RightArrow)
        key(kVK_DownArrow, shift: true)
        let nudged = store.settings.global.displayIndicators[1]
        precondition(nudged.originX == moved[1].originX + 1 && nudged.originY == moved[1].originY - 10)
        precondition(SettingsStore(userDefaults: defaults).settings == store.settings)
        window.recalculateKeyViewLoop()
        key(kVK_Tab)
        precondition(window.firstResponder !== token)
        window.selectPreviousKeyView(nil)
        precondition(window.firstResponder === token)
        let large = newPlacement(
            among: [.centeredDefault()], screenSize: CGSize(width: 1440, height: 900),
            indicatorSize: CGSize(width: 850, height: 850)
        )
        precondition(abs(large.originX - 295) * scale > 34 || abs(large.originY - 25) * scale > 34)
        print("PASS click, jitter, resize, input source, 120 drag events with one write, 1pt and 10pt keyboard moves")
    }
}
