# InputAwareness MVP

Thin AppKit spike for verifying a pointer-coupled halo that reflects the current macOS input source.

## Build

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project InputAwareness.xcodeproj -scheme InputAwareness -configuration Debug build
```

## Run

```bash
open ~/Library/Developer/Xcode/DerivedData/*/Build/Products/Debug/InputAwareness.app
```

## Fallback build used in this environment

`xcodebuild` may fail if the local Xcode installation has a broken plug-in state. The spike was verified with:

```bash
swiftc -sdk $(xcrun --show-sdk-path) -target arm64-apple-macos13.0 -framework AppKit -framework Carbon \
  InputAwareness/App/main.swift \
  InputAwareness/App/AppDelegate.swift \
  InputAwareness/App/StatusItemController.swift \
  InputAwareness/Monitoring/InputSourceMonitor.swift \
  InputAwareness/Monitoring/PointerActivityMonitor.swift \
  InputAwareness/Overlay/HaloView.swift \
  InputAwareness/Overlay/OverlayPanel.swift \
  InputAwareness/Overlay/OverlayCoordinator.swift \
  -o /tmp/InputAwarenessSpike
```

## Manual checks

- Move the pointer and confirm the halo follows it.
- Switch between Korean and English input sources and confirm the halo color changes even while the pointer is still.
- Click Finder, Chrome, TextEdit, and Terminal and confirm the overlay does not steal focus or block clicks.
