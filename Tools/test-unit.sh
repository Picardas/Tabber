#!/bin/bash
set -euo pipefail
if [ -z "${DEVELOPER_DIR:-}" ]; then
    active_dev_dir="$(xcode-select -p 2>/dev/null || true)"
    case "$active_dev_dir" in
        *.app/Contents/Developer) ;;
        *)
            if [ -d /Applications/Xcode.app/Contents/Developer ]; then
                export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
            fi
            ;;
    esac
fi
REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${HARNESS_DIR:-$REPO/.build/harness}"
HARNESS_DIR="$OUT" "$REPO/Tools/harness/link.sh" "$REPO"
exec swift test --package-path "$OUT" "$@"
