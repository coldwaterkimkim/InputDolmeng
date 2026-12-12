#!/bin/zsh
set -euo pipefail
root="${0:A:h}"
case "${1:-}" in
  --watch|-w) shift ;;
  --build-only|--target|--help|-h) exec "$root/run_local.sh" "$@" ;;
  '') exec "$root/run_local.sh" ;;
  *) print -u2 'Usage: dev.sh [--watch | --build-only [path.app] | --target path.app]'; exit 2 ;;
esac
(( $# == 0 )) || { print -u2 'Usage: dev.sh --watch'; exit 2; }

# Watch mode shares the one-shot compiler, signing and verified replacement path.
# A failed rebuild leaves the last working app running.
source_digest() {
  /usr/bin/find "$root/InputAwareness" "$root/InputAwarenessCaretHelper" \
    -type f \( -name '*.swift' -o -name '*.plist' -o -name '*.icns' \) \
    -exec /sbin/md5 {} + | LC_ALL=C /usr/bin/sort | /sbin/md5 -q
}
last="$(source_digest)"
"$root/run_local.sh"
print 'Watching input indicator and helper sources. Press Ctrl+C to stop watching.'
while sleep 1; do
  current="$(source_digest)"
  if [[ "$current" != "$last" ]]; then
    last="$current"
    "$root/run_local.sh" || print -u2 'Rebuild failed.'
  fi
done
