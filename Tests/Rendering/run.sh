#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/inputdolmeng-rendering.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
scratch="$(cd "$scratch" && pwd -P)"
export TMPDIR="$scratch"
mkdir "$scratch/home"
swiftc -target "$(uname -m)-apple-macos13.0" -module-cache-path "$scratch/modules" \
  InputAwareness/Monitoring/InputSourceMonitor.swift \
  InputAwareness/Support/{AppSettings,ImageAssetStore}.swift \
  InputAwareness/Overlay/{HaloView,OverlayPanel,OverlayCoordinator}.swift \
  Tests/Rendering/*.swift -o "$scratch/verify"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" "$scratch/verify" "$scratch"
