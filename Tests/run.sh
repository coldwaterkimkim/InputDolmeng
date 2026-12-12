#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
for suite in Core Caret Settings Rendering Helper; do
    printf '\n== %s ==\n' "$suite"
    "./$suite/run.sh"
done
