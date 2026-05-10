#!/bin/zsh

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="/tmp/InputAwareness.app"
SRC_DIR="$ROOT_DIR/InputAwareness"
BUNDLE_ID="com.codex.InputAwareness.local"

build_and_run() {
  echo ""
  echo "━━━ Building… ━━━"

  # Kill previous instance
  pkill -f "$APP_PATH/Contents/MacOS/InputAwareness" 2>/dev/null || true
  sleep 0.3

  rm -rf "$APP_PATH"
  mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"

  if swiftc -sdk "$(xcrun --show-sdk-path)" \
    -target arm64-apple-macos13.0 \
    -framework AppKit \
    -framework Carbon \
    "$SRC_DIR/App/main.swift" \
    "$SRC_DIR/App/AppDelegate.swift" \
    "$SRC_DIR/App/StatusItemController.swift" \
    "$SRC_DIR/App/ControlPanelController.swift" \
    "$SRC_DIR/App/DisplayIndicatorLayoutWindowController.swift" \
    "$SRC_DIR/Monitoring/InputSourceMonitor.swift" \
    "$SRC_DIR/Monitoring/UserActivityMonitor.swift" \
    "$SRC_DIR/Overlay/HaloView.swift" \
    "$SRC_DIR/Overlay/OverlayPanel.swift" \
    "$SRC_DIR/Overlay/OverlayCoordinator.swift" \
    "$SRC_DIR/Support/AppSettings.swift" \
    "$SRC_DIR/Support/ImageAssetStore.swift" \
    "$SRC_DIR/Support/SettingsStore.swift" \
    -o "$APP_PATH/Contents/MacOS/InputAwareness" 2>&1; then

    cp "$SRC_DIR/Info.plist" "$APP_PATH/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable InputAwareness" "$APP_PATH/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_PATH/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName InputAwareness" "$APP_PATH/Contents/Info.plist"

    chmod +x "$APP_PATH/Contents/MacOS/InputAwareness"
    codesign --force --deep --sign - "$APP_PATH" 2>/dev/null

    echo "✓ Build OK — launching"
    open -n "$APP_PATH"
  else
    echo "✗ Build failed"
  fi
}

watch_loop() {
  echo "Watching $SRC_DIR for .swift changes…"
  echo "Press Ctrl+C to stop"
  echo ""

  local last_hash=""

  while true; do
    # Hash all swift files to detect changes
    local current_hash
    current_hash=$(find "$SRC_DIR" -name '*.swift' -exec md5 -q {} + 2>/dev/null | md5 -q)

    if [[ "$current_hash" != "$last_hash" && -n "$last_hash" ]]; then
      build_and_run
    fi

    last_hash="$current_hash"
    sleep 1
  done
}

cleanup() {
  echo ""
  echo "Stopping…"
  pkill -f "$APP_PATH/Contents/MacOS/InputAwareness" 2>/dev/null || true
  exit 0
}

trap cleanup INT TERM

# --- entry ---
case "${1:-}" in
  --watch|-w)
    build_and_run
    watch_loop
    ;;
  *)
    build_and_run
    ;;
esac
