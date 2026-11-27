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
DERIVED="${DERIVED_DATA_PATH:-$REPO/.build/derived}"
CONFIG="Default"
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --tsan)
            CONFIG="Thread Sanitizer"
            ;;
        *)
            ARGS+=("$arg")
            ;;
    esac
done
cd "$REPO"
exec xcodebuild test \
    -project Tabber.xcodeproj \
    -scheme Tabber \
    -testPlan Tabber \
    -only-test-configuration "$CONFIG" \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="-" \
    DEVELOPMENT_TEAM="" \
    "${ARGS[@]+"${ARGS[@]}"}"
