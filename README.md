# InputAwareness MVP

Thin AppKit spike for verifying a lightweight display indicator that reflects the current macOS input source.

## Build and Run

```bash
./run_local.sh
```

## Editable Badge Indicators

Preferences can generate custom badge PNGs directly for each input source. The
badge editor supports text, background color, shared text/stroke color, stroke
width, text weight, corner radius, and installed Mac font families. Generated
badges are saved under `~/Library/Application Support/InputAwareness/UploadedPNGs`
and then reused through the existing custom-image indicator path.

The cursor-following indicator path has been removed. Display indicators remain
screen-attached, with user activity monitoring kept only for show/hide timing.

## Fallback build used in this environment

`xcodebuild` may fail if the local Xcode installation has a broken plug-in state. The spike was verified with:

```bash
swiftc -sdk $(xcrun --show-sdk-path) -target arm64-apple-macos13.0 -framework AppKit -framework Carbon \
  InputAwareness/App/main.swift \
  InputAwareness/App/AppDelegate.swift \
  InputAwareness/App/StatusItemController.swift \
  InputAwareness/App/ControlPanelController.swift \
  InputAwareness/App/DisplayIndicatorLayoutWindowController.swift \
  InputAwareness/Monitoring/InputSourceMonitor.swift \
  InputAwareness/Monitoring/UserActivityMonitor.swift \
  InputAwareness/Overlay/HaloView.swift \
  InputAwareness/Overlay/OverlayPanel.swift \
  InputAwareness/Overlay/OverlayCoordinator.swift \
  InputAwareness/Support/AppSettings.swift \
  InputAwareness/Support/ImageAssetStore.swift \
  InputAwareness/Support/SettingsStore.swift \
  -o /tmp/InputAwarenessSpike
```

## Manual checks

- Switch between Korean and English input sources and confirm the display indicator color changes immediately.
- Move across multiple displays and confirm the indicator appears only on the active display.
- Click Finder, Chrome, TextEdit, and Terminal and confirm the overlay does not steal focus or block clicks.
