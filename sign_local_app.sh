#!/bin/zsh
# Both ends of the local socket require the same Apple-issued signing team.
set -euo pipefail

bundle=${1:?Usage: sign_local_app.sh path-to-app}
identity="${INPUT_AWARENESS_SIGN_IDENTITY:-}"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
  identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
elif [[ -z "$identity" ]]; then
  identity="$(/usr/bin/security find-identity -v -p codesigning |
    /usr/bin/awk '/"Apple Development: / { count++; identity = $2 } END { if (count == 1) print identity }')"
fi
if [[ -z "$identity" || "$identity" == '-' ]]; then
  print -u2 'An Apple signing team is required for the caret helper. Set INPUT_AWARENESS_SIGN_IDENTITY to the intended Apple Development identity or select a team in Xcode.'
  exit 1
fi

# Reject an unrelated path before --force can replace its existing signature.
[[ -d "$bundle" && ! -L "$bundle" ]] || { print -u2 'Expected a local app bundle.'; exit 1; }
helper_id=com.codex.InputAwareness.CaretHelper
bundle_id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist")"
case "$bundle_id" in
  com.codex.InputAwareness|com.codex.InputAwareness.local|"$helper_id") ;;
  *) print -u2 "Unrecognized bundle identifier: $bundle_id"; exit 1 ;;
esac

/usr/bin/codesign --force --timestamp=none --sign "$identity" "$bundle"
team="$(/usr/bin/codesign -dv "$bundle" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/ { print $2 }')"
[[ "$team" =~ '^[A-Z0-9]+$' ]] || { print -u2 'Missing signing team.'; exit 1; }
verify_identity() {
  /usr/bin/codesign --verify --strict --all-architectures --deep \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\" and identifier \"$2\"" "$1"
}

if [[ "$bundle_id" != "$helper_id" ]]; then
  verify_identity "$bundle/Contents/Library/Input Methods/InputDolmengCaretHelper.app" "$helper_id"
fi
verify_identity "$bundle" "$bundle_id"
