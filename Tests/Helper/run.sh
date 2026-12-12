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
cp -R embedded/InputDolmengCaretHelper.app unrelated.app
/usr/bin/codesign --force --timestamp=none --sign - unrelated.app
cp unrelated.app/Contents/MacOS/TestPeer original-peer
if ./checkout/sign_local_app.sh unrelated.app >sign.log 2>&1; then exit 1; fi
grep -q 'Unrecognized bundle identifier' sign.log
cmp original-peer unrelated.app/Contents/MacOS/TestPeer
print 'PASS missing inputs, signing preflight and preservation of unrelated signatures'

# Simulate an interrupted helper publication both with and without another
# build taking the destination. The backup belongs to this build alone.
sed -n '/^published=false$/,/^trap cleanup_stage EXIT$/p' checkout/build_caret_helper.sh > recover.zsh
for situation in empty occupied; do
  stage="$tmp/$situation/stage"
  output="$tmp/$situation/output.app"
  mkdir -p "$stage/previous.app"
  echo old > "$stage/previous.app/version"
  if [[ "$situation" == occupied ]]; then
    mkdir "$output"
    echo other > "$output/version"
  fi
  (source recover.zsh; exit 1) >recover.log 2>&1 || true
  if [[ "$situation" == occupied ]]; then
    [[ "$(<"$output/version")" == other && "$(<"$stage/previous.app/version")" == old ]]
    grep -q 'Previous helper retained' recover.log
  else
    [[ "$(<"$output/version")" == old && ! -e "$stage" ]]
  fi
done
print 'PASS interrupted helper build restores the previous app or keeps it beside a changed destination'

# Exercise the metadata reader in isolation.
sed -n '/^zmodload zsh\/stat$/,/^}$/p' checkout/dev.sh > watcher.zsh
(
  root="$tmp/checkout"
  source "$tmp/watcher.zsh"
  source_stamp
  initial="$REPLY"
  file="$root/InputAwareness/Monitoring/Probe.swift"
  printf old > "$file"
  source_stamp
  first="$REPLY"
  printf new > "$file"
  source_stamp
  [[ "$first" != "$initial" && "$REPLY" != "$first" ]]
  mv "$file" "$tmp/omitted-probe.swift"
  source_stamp
  [[ "$REPLY" == "$initial" ]]
)
print 'PASS watcher detects added, same-size rewritten and removed inputs'

# Simulate a compile failure during the first save and another save between
# compilation and signing. Keep the real pre-publication gate, without AppKit.
sed -i '' -e 's/^while true; do$/for pass in 1 2 3 4; do/' -e '/^  sleep 1 || break$/d' checkout/dev.sh
grep -q '^for pass in ' checkout/dev.sh
echo first > checkout/InputAwareness/watch.swift
cat > checkout/run_local.sh <<'WATCH'
#!/bin/zsh
set -eu
root="${0:A:h}"
source_file="$root/InputAwareness/watch.swift"
version="$(<"$source_file")"
case "$version" in
  first) echo second > "$source_file"; exit 1 ;;
  second) echo final > "$source_file" ;;
esac
WATCH
sed -n '/^if .*INPUT_AWARENESS_WATCH_STAMP/,/^fi$/p' "$root/run_local.sh" >> checkout/run_local.sh
echo 'echo "$version" >> "$root/published"' >> checkout/run_local.sh
./checkout/dev.sh --watch >watch.log 2>&1
grep -q 'Sources changed' watch.log
[[ "$(<checkout/published)" == final ]]
print 'PASS watcher survives first failure and publishes only the final save'

# Run the actual publication transaction with disposable directories and stub
# applications. The harness cannot communicate with Launch Services.
mkdir deploy
sed -n '/^import AppKit$/,/^SWIFT$/p' "$root/run_local.sh" | sed \
  -e '1s/import AppKit/import Foundation/' \
  -e 's|FileManager.default.temporaryDirectory|URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)|g' \
  -e '$d' > deploy/main.swift
if grep -Eq '^import AppKit|FileManager.default.temporaryDirectory' deploy/main.swift; then exit 1; fi
/usr/bin/xcrun swiftc deploy/main.swift "$tests/Deployment.swift" -o deploy/verify
/usr/bin/codesign --force --timestamp=none --sign "$identity" -i org.example.InputDolmengTests.Deploy deploy/verify
for scenario in other moved rollback early-exit changed moved-before-rollback success hold contention; do
  candidate="$tmp/deploy/$scenario/stage/test.app"
  previous="$tmp/deploy/$scenario/test.app"
  mkdir -p "$candidate" "$previous"
  printf new > "$candidate/version"
  printf old > "$previous/version"
  if [[ "$scenario" == hold ]]; then
    deploy/verify "$candidate" "$previous" "$(/usr/bin/stat -f '%d:%i' "$previous")" hold >hold.log 2>&1 &
    held_pid=$!
    for attempt in {1..120}; do
      [[ -f "$tmp/deploy/hold/ready" ]] && break
      sleep 0.02
    done
    [[ -f "$tmp/deploy/hold/ready" ]]
    continue
  fi
  result=0
  deploy/verify "$candidate" "$previous" "$(/usr/bin/stat -f '%d:%i' "$previous")" "$scenario" >scenario.log 2>&1 || result=$?
  case "$scenario" in
    other)
      [[ $result == 1 && "$(<"$previous/version")" == old ]]
      grep -q 'another location' scenario.log
      if grep -q 'requested quit' scenario.log; then exit 1; fi ;;
    moved)
      [[ $result == 1 && "$(<"$previous/version")" == other && "$(<"$previous.original/version")" == old ]]
      grep -q 'changed during verification' scenario.log
      if grep -q 'requested quit' scenario.log; then exit 1; fi ;;
    rollback|early-exit)
      [[ $result == 1 && "$(<"$previous/version")" == old ]]
      grep -q 'opened old' scenario.log ;;
    changed|moved-before-rollback)
      [[ $result == 1 && "$(<"$previous/version")" == other && "$(<"$candidate/version")" == old ]]
      [[ -f "${candidate:h}/keep" ]]
      continue ;;
    contention)
      touch "$tmp/deploy/hold/release"
      wait "$held_pid"
      [[ $result == 1 && "$(<"$previous/version")" == old ]]
      grep -q 'update is in progress' scenario.log
      if grep -q 'requested quit' scenario.log; then exit 1; fi ;;
    success)
      [[ $result == 0 && "$(<"$previous/version")" == new ]]
      grep -q 'opened new' scenario.log ;;
  esac
  [[ ! -e "${candidate:h}/keep" ]]
done
print 'PASS concurrent launch exclusion, other copy untouched, early exit, backup preservation and relaunch'
