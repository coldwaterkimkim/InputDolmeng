#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-agent}"

case "$MODE" in
  agent)
    APP_DIR="$ROOT_DIR/build/StatusItemSmoke/agent/StatusItemSmokeAgent.app"
    PLIST_PATH="$ROOT_DIR/StatusItemSmoke/Info.agent.plist"
    ;;
  regular)
    APP_DIR="$ROOT_DIR/build/StatusItemSmoke/regular/StatusItemSmokeRegular.app"
    PLIST_PATH="$ROOT_DIR/StatusItemSmoke/Info.regular.plist"
    ;;
  *)
    echo "usage: $0 [agent|regular]" >&2
    exit 1
    ;;
esac

BIN_DIR="$APP_DIR/Contents/MacOS"
mkdir -p "$BIN_DIR"

swiftc \
  -sdk "$(xcrun --show-sdk-path)" \
  -target arm64-apple-macos13.0 \
  -framework AppKit \
  "$ROOT_DIR/StatusItemSmoke/main.swift" \
  "$ROOT_DIR/StatusItemSmoke/AppDelegate.swift" \
  -o "$BIN_DIR/StatusItemSmoke"

cp "$PLIST_PATH" "$APP_DIR/Contents/Info.plist"

echo "$APP_DIR"
