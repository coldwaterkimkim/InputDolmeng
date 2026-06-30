# InputDolmeng / InputAwareness

InputDolmeng is a local macOS utility prototype that makes the current keyboard
input source visible on screen.

It started as an AppKit spike named `InputAwareness`, focused on reducing the
small but repeated friction of losing track of whether the Mac is currently in a
Korean or English input mode.

## What It Does

- Monitors the current macOS input source
- Shows a lightweight display indicator for the active input mode
- Lets the user customize generated badge images for each input source
- Supports multiple screen-attached indicators with corner and edge presets
- Keeps indicators visually aligned when display size or indicator size changes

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

Display indicator placement supports edge presets in Preferences: 4 corners and
8 edges. Preset indicators store an edge anchor so corners remain flush to the
screen bounds and middle-edge indicators remain centered even when display size
or indicator size changes. Manually dragging a preset indicator converts that
indicator back to a custom free-positioned placement.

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
- Move across multiple displays and confirm the same indicator layout appears on every connected display.
- Move focus between displays with different resolutions and confirm edge-aligned indicators stay attached to each display edge.
- Stack displays vertically in macOS display arrangement and confirm bottom-edge indicators do not spill into the lower display.
- In Preferences, apply 4 Corners and 8 Edges presets and confirm corner indicators are flush while edge-middle indicators are centered.
- Use Remove One repeatedly and confirm the display indicator count drops one at a time until one indicator remains.
- Click Finder, Chrome, TextEdit, and Terminal and confirm the overlay does not steal focus or block clicks.
