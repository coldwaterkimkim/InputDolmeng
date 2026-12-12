#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/inputdolmeng-rendering.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
scratch="$(cd "$scratch" && pwd -P)"
export TMPDIR="$scratch"
swiftc -module-cache-path "$scratch/modules" \
  InputAwareness/Monitoring/InputSourceMonitor.swift \
  InputAwareness/Support/{AppSettings,ImageAssetStore}.swift \
  InputAwareness/Overlay/{HaloView,OverlayPanel,OverlayCoordinator}.swift \
  Tests/Rendering/main.swift -o "$scratch/verify"
"$scratch/verify" "$scratch"
