#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="울트라돌멩의 인풋소스인디케이터"
APP_PATH="${TMPDIR:-/tmp}/$APP_NAME.app"
LEGACY_APP_PATH="/tmp/InputAwareness.app"
ICON_PATH="$ROOT_DIR/InputAwareness/Resources/AppIcon.icns"

killall InputAwareness 2>/dev/null || true
pkill -f "$APP_PATH/Contents/MacOS/InputAwareness" 2>/dev/null || true
pkill -f "$LEGACY_APP_PATH/Contents/MacOS/InputAwareness" 2>/dev/null || true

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
  "$ROOT_DIR/InputAwareness/App/DisplayIndicatorLayoutWindowController.swift" \
  "$ROOT_DIR/InputAwareness/Monitoring/InputSourceMonitor.swift" \
  "$ROOT_DIR/InputAwareness/Monitoring/UserActivityMonitor.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/HaloView.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/OverlayPanel.swift" \
  "$ROOT_DIR/InputAwareness/Overlay/OverlayCoordinator.swift" \
  "$ROOT_DIR/InputAwareness/Support/AppSettings.swift" \
  "$ROOT_DIR/InputAwareness/Support/ImageAssetStore.swift" \
  "$ROOT_DIR/InputAwareness/Support/SettingsStore.swift" \
  -o "$APP_PATH/Contents/MacOS/InputAwareness"

cp "$ROOT_DIR/InputAwareness/Info.plist" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable InputAwareness" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.codex.InputAwareness.local" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$APP_PATH/Contents/Info.plist"

if [[ -f "$ICON_PATH" ]]; then
  cp "$ICON_PATH" "$APP_PATH/Contents/Resources/AppIcon.icns"
fi

chmod +x "$APP_PATH/Contents/MacOS/InputAwareness"
xattr -cr "$APP_PATH"
codesign --force --deep --sign - "$APP_PATH"

open -n "$APP_PATH"
