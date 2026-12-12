
extension StatusItemController {
    func checkMenu() {
        // Inspect the menu without installing a real status item.
        update(snapshot: korean)
        refreshPlacementTitle()
        precondition(statusMenu.items.contains(overlayModeItem) && overlayModeItem.title.contains("Fixed"))
        precondition(sourceMenuItem.title.contains("두벌식"))
        store.updateGlobal { $0.placementMode = .followCaret }
        refreshPlacementTitle()
        precondition(overlayModeItem.title.contains("Follow Caret"))
        store.updateGlobal { $0.placementMode = .fixed }
        setVisible(false)
        precondition(statusItem == nil)
        print("PASS current placement and input source without installing a status item")
    }
}
