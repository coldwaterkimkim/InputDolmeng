#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/inputdolmeng-core.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc InputAwareness/App/{AppDelegate,ControlPanelController,DisplayIndicatorLayoutWindowController,StatusItemController}.swift \
  InputAwareness/{Monitoring,Overlay,Support}/*.swift InputAwarenessCaretHelper/CaretTransport.swift \
  Tests/Core/main.swift -o "$scratch/verify"
"$scratch/verify"
