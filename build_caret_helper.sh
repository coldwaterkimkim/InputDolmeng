#!/bin/zsh
# Build only. Installation and enabling the palette belong to the host app.
set -euo pipefail

root_dir="${0:A:h}"
output="${1:?Usage: build_caret_helper.sh /path/to/InputDolmengCaretHelper.app}"
[[ "${output:t}" == InputDolmengCaretHelper.app ]] || { print -u2 'Expected InputDolmengCaretHelper.app'; exit 2; }
[[ ! -L "$output" ]] || { print -u2 'Refusing a symbolic link as a build destination.'; exit 2; }
case "${output:A:h}" in
  "${HOME:A}/Library/Input Methods"|'/Library/Input Methods'|'/System/Library/Input Methods')
    print -u2 'Build to a staging directory. Installation belongs to the host app.'
    exit 2 ;;
esac
mkdir -p "${output:h}"
stage="$(mktemp -d "${output:h}/.inputdolmeng-palette.XXXXXX")"
published=false
cleanup_stage() {
  if [[ "$published" == false && -d "$stage/previous.app" ]]; then
    if [[ -e "$output" || -L "$output" ]] || ! mv "$stage/previous.app" "$output"; then
      print -u2 "Previous helper retained in $stage"
      return 1
    fi
  fi
  /usr/bin/find "$stage" -depth -delete
}
trap cleanup_stage EXIT
bundle="$stage/InputDolmengCaretHelper.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$root_dir/InputAwarenessCaretHelper/Info.plist" "$bundle/Contents/Info.plist"
cp "$root_dir/InputAwareness/Resources/AppIcon.icns" "$bundle/Contents/Resources/AppIcon.icns"

architectures="${ARCHS:-$(uname -m)}"
slices=()
for architecture in ${=architectures}; do
  /usr/bin/xcrun swiftc -O -target "${architecture}-apple-macos13.0" \
    -framework InputMethodKit -framework Carbon -framework Security \
    "$root_dir/InputAwarenessCaretHelper/CaretTransport.swift" \
    "$root_dir/InputAwarenessCaretHelper/main.swift" \
    -o "$stage/helper-$architecture"
  slices+=("$stage/helper-$architecture")
done
/usr/bin/lipo -create "${slices[@]}" -output "$bundle/Contents/MacOS/InputDolmengCaretHelper"
"$root_dir/sign_local_app.sh" "$bundle"

if [[ -e "$output" ]]; then
  [[ -d "$output" && -O "$output" && ! -L "$output" ]] || { print -u2 'Invalid existing helper target'; exit 2; }
  old_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$output/Contents/Info.plist")"
  [[ "$old_id" == 'com.codex.InputAwareness.CaretHelper' ]] || { print -u2 'Unrecognized output bundle'; exit 2; }
  mv "$output" "$stage/previous.app"
fi
[[ ! -e "$output" && ! -L "$output" ]] || { print -u2 'Helper output changed during the build.'; exit 1; }
mv "$bundle" "$output"
published=true
