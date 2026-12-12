#!/bin/zsh
# Standalone macOS tests. No AppKit, TCC prompts, installed apps or real input methods.
set -euo pipefail
tests="${0:A:h}"
root="${tests:h:h}"
tmp="$(mktemp -d /private/tmp/InputDolmengTests.XXXXXXXX)"
trap '/usr/bin/find "$tmp" -depth -delete' EXIT
export TMPDIR="$tmp/"
export CLANG_MODULE_CACHE_PATH="$tmp/modules"
cd "$tmp"
mkdir service embedded
identity="${INPUT_AWARENESS_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity="$(/usr/bin/security find-identity -v -p codesigning |
    /usr/bin/awk '/"Apple Development: / { n++; id = $2 } END { if (n == 1) print id }')"
fi
[[ -n "$identity" && "$identity" != - ]] || { print -u2 'Set INPUT_AWARENESS_SIGN_IDENTITY to run signed IPC tests.'; exit 1; }

# Remove system entry points at compile time. All lifecycle, retry, signing,
# staging, rollback and socket logic remains the same as in the product.
sed -e 's/^import AppKit$/import Foundation/' -e 's/^import ApplicationServices$/import CoreGraphics/' -e '/^import Carbon$/d' \
    -e 's|Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Input Methods")|Fixture.embedded|' \
    -e 's|fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods")|Fixture.directory|' \
    "$root/InputAwareness/Monitoring/CaretHelperBridge.swift" > Bridge.swift
sed -e 's/com\.codex\.InputAwareness/org.example.InputDolmengTests/g' \
    -e '/^    static let directoryURL: URL = {$/,/^    }()$/d' \
    -e '/^    static let socketURL/i\
    static let directoryURL = Fixture.socketDirectory
' "$root/InputAwarenessCaretHelper/CaretTransport.swift" > Transport.swift
if grep -E '^import (AppKit|Carbon|ApplicationServices)|homeDirectory|Library/Input Methods|/tmp/InputDolmengCaret|com\.codex\.InputAwareness' Bridge.swift Transport.swift; then
  print -u2 'Isolation guard failed. Review the fixture adapters before running.'
  exit 1
fi
for key in Fixture.embedded Fixture.directory Fixture.socketDirectory; do
  grep -Fq "$key" Bridge.swift Transport.swift || exit 1
done
cp "$tests/main.swift" "$tests/Stubs.swift" .
/usr/bin/xcrun swiftc Bridge.swift Transport.swift Stubs.swift main.swift -o runner
for pair in host:org.example.InputDolmengTests peer:org.example.InputDolmengTests.CaretHelper unknown:org.example.InvalidPeer; do
  cp runner "${pair%%:*}"
  /usr/bin/codesign --force --timestamp=none --sign "$identity" -i "${pair#*:}" "${pair%%:*}"
done
for kind in service embedded; do
  app="$tmp/$kind/InputDolmengCaretHelper.app"
  mkdir -p "$app/Contents/MacOS"
  cp peer "$app/Contents/MacOS/TestPeer"
  /usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
  for pair in CFBundleExecutable:TestPeer CFBundleIdentifier:org.example.InputDolmengTests.CaretHelper \
      CFBundlePackageType:APPL CFBundleName:"$kind" CFBundleVersion:1; do
    /usr/bin/plutil -insert "${pair%%:*}" -string "${pair#*:}" "$app/Contents/Info.plist"
  done
  /usr/bin/codesign --force --timestamp=none --sign "$identity" "$app"
done
./host
# Missing files and unsupported signing must fail before publishing anything.
mkdir checkout
cp -R "$root/InputAwareness" "$root/InputAwarenessCaretHelper" "$root/"*.sh checkout/
mv checkout/InputAwareness/Monitoring/CaretMonitor.swift omitted.swift
for entry in dev.sh run_local.sh; do
  if "./checkout/$entry" --build-only "$tmp/unexpected.app" >build.log 2>&1; then
    print -u2 "Unexpected success with missing input ($entry)"; exit 1
  fi
  grep -q 'CaretMonitor.swift' build.log
  [[ ! -e "$tmp/unexpected.app" ]]
done
if INPUT_AWARENESS_SIGN_IDENTITY=- ./checkout/sign_local_app.sh runner >sign.log 2>&1; then
  print -u2 'Unexpected ad-hoc signing success.'; exit 1
fi
grep -q 'Apple signing team is required' sign.log
print 'PASS missing inputs and signing preflight'

# Run the actual publication transaction with disposable directories and stub
# applications. The harness cannot communicate with Launch Services.
mkdir deploy
sed -n '/^import AppKit$/,/^SWIFT$/p' "$root/run_local.sh" | sed '1s/import AppKit/import Foundation/;$d' > deploy/main.swift
if grep -q '^import AppKit' deploy/main.swift; then exit 1; fi
/usr/bin/xcrun swiftc deploy/main.swift "$tests/Deployment.swift" -o deploy/verify
for scenario in other rollback success; do
  candidate="$tmp/deploy/$scenario/stage/test.app"
  previous="$tmp/deploy/$scenario/test.app"
  mkdir -p "$candidate" "$previous"
  printf new > "$candidate/version"
  printf old > "$previous/version"
  result=0
  deploy/verify "$candidate" "$previous" "$(/usr/bin/stat -f '%d:%i' "$previous")" "$scenario" >scenario.log 2>&1 || result=$?
  case "$scenario" in
    other)
      [[ $result == 1 && "$(<"$previous/version")" == old ]]
      grep -q 'another location' scenario.log
      if grep -q 'requested quit' scenario.log; then exit 1; fi ;;
    rollback)
      [[ $result == 1 && "$(<"$previous/version")" == old ]]
      grep -q 'opened old' scenario.log ;;
    success)
      [[ $result == 0 && "$(<"$previous/version")" == new ]]
      grep -q 'opened new' scenario.log ;;
  esac
  [[ ! -e "${candidate:h}/keep" ]]
done
print 'PASS other copy untouched, atomic host replacement, rollback and relaunch'
