#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/InputDolmeng-Caret.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -warnings-as-errors \
  "$root/InputAwareness/Monitoring/CaretMonitor.swift" \
  "$root/Tests/Caret/main.swift" -o "$work/resolve"
"$work/resolve" "$work"
