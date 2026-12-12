#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/inputdolmeng-settings.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

# Same-file extensions exercise private target-actions without widening production access.
for controller in ControlPanelController DisplayIndicatorLayoutWindowController StatusItemController; do
    sed 's/^    private /    fileprivate /' "InputAwareness/App/$controller.swift" > "$scratch/$controller.swift"
    cat "Tests/Settings/$controller+Tests.swift" >> "$scratch/$controller.swift"
done
mkdir -p "$scratch/home" "$scratch/tmp"
swiftc -target "$(uname -m)-apple-macos13.0" "$scratch/"*.swift \
    InputAwareness/Support/*.swift InputAwareness/Overlay/HaloView.swift \
    InputAwareness/Monitoring/{InputSourceMonitor,CaretHelperBridge}.swift \
    InputAwarenessCaretHelper/CaretTransport.swift Tests/Settings/main.swift -o "$scratch/verify"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" \
    INPUT_AWARENESS_FORCE_REGULAR=1 "$scratch/verify" "$scratch"
