#!/bin/zsh
set -euo pipefail
root="${0:A:h}"

# Watch mode shares the one-shot compiler, signing and verified replacement path.
# A failed rebuild leaves the last working app running.
# Track names and nanosecond change times in the shell. Reading the entire
# .icns and every source every second is unnecessary even on a warm cache.
zmodload zsh/stat
source_stamp() {
  local -a files=("$root"/InputAwareness{,CaretHelper}/**/*.(swift|plist|icns)(.N)) entries
  (( ${#files} )) || return 1
  zstat -n -A entries -F '%s.%N' +ctime "${files[@]}" || return 1
  REPLY="${(F)entries}"
}
case "${1:-}" in
  --watch|-w) shift ;;
  --source-stamp) source_stamp; print -r -- "$REPLY"; exit 0 ;;
  --build-only|--target|--help|-h) exec "$root/run_local.sh" "$@" ;;
  '') exec "$root/run_local.sh" ;;
  *) print -u2 'Usage: dev.sh [--watch | --build-only [path.app] | --target path.app]'; exit 2 ;;
esac
(( $# == 0 )) || { print -u2 'Usage: dev.sh --watch'; exit 2; }

last=''
print 'Watching input indicator and helper sources. Press Ctrl+C to stop watching.'
while true; do
  # An editor may replace a file between listing it and reading its metadata.
  if source_stamp && [[ "$REPLY" != "$last" ]]; then
    last="$REPLY"
    INPUT_AWARENESS_WATCH_STAMP="$last" "$root/run_local.sh" || {
      if (( $? == 75 )); then last=''; else print -u2 'Rebuild failed. Watching for changes.'; fi
    }
  fi
  sleep 1 || break
done
