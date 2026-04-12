#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="/tmp/InputAwareness.app"

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"

swiftc -sdk "$(xcrun --show-sdk-path)" \
  -target arm64-apple-macos13.0 \
  -framework AppKit \
  -framework Carbon \
  "$ROOT_DIR/InputAwareness/App/main.swift" \
  "$ROOT_DIR/InputAwareness/App/AppDelegate.swift" \
  "$ROOT_DIR/InputAwareness/App/StatusItemController.swift" \
  "$ROOT_DIR/InputAwareness/App/ControlPanelController.swift" \
  "$ROOT_DIR/InputAwareness/Monitoring/InputSourceMonitor.swift" \
  "$ROOT_DIR/InputAwareness/Monitoring/PointerActivityMonitor.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/HaloView.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/OverlayPanel.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/OverlayCoordinator.swift" \
  "$ROOT_DIR/InputAwareness/Support/AppSettings.swift" \
  "$ROOT_DIR/InputAwareness/Support/SettingsStore.swift" \
  -o "$APP_PATH/Contents/MacOS/InputAwareness"

cp "$ROOT_DIR/InputAwareness/Info.plist" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable InputAwareness" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.codex.InputAwareness.local" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName InputAwareness" "$APP_PATH/Contents/Info.plist"

chmod +x "$APP_PATH/Contents/MacOS/InputAwareness"
codesign --force --deep --sign - "$APP_PATH"

open -n "$APP_PATH"
