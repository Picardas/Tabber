#!/bin/bash
# Sets up the unit-test harness in ${HARNESS_DIR:-<repo>/.build/harness}: Package.swift, Sources/, Tests/ and
# Tools/fixtures/recorded symlinks, and swift's .build. Nothing is generated in Tools/. It points the harness at a source folder:
#   link.sh [folder with Tabber/, Shared/ and TabberTests/]     default: the repository holding this script
# Then: cd "$OUT" && swift test (or Tools/test-unit.sh, which does both).
# The test target's module is Tabber/Model, Shared, and TabberSettings/SettingsModel.swift.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$(dirname "$HERE")")"
SRC="$(cd "${1:-$REPO}" && pwd)"
OUT="${HARNESS_DIR:-$REPO/.build/harness}"

APP_ONLY=(
    BundleSecurityAndHelpersTests
    DockGlassTests
    SwitcherControllerHandBackTests
    SystemSeamsTests
)

for name in "${APP_ONLY[@]}"; do
    if [ ! -f "$SRC/TabberTests/${name}.swift" ]; then
        echo "link.sh: missing APP_ONLY test file: $SRC/TabberTests/${name}.swift" >&2
        exit 1
    fi
done

is_app_only() {
    local target="$1"
    for excluded in "${APP_ONLY[@]}"; do
        if [ "$excluded" = "$target" ]; then
            return 0
        fi
    done
    return 1
}

mkdir -p "$OUT"
cp "$HERE/Package.swift" "$OUT/Package.swift"
rm -rf "$OUT/Sources/Tabber"
mkdir -p "$OUT/Sources/Tabber"
ln -sfn "$SRC/Tabber/Model" "$OUT/Sources/Tabber/Model"
ln -sfn "$SRC/Shared" "$OUT/Sources/Tabber/Shared"
ln -sfn "$SRC/TabberSettings/SettingsModel.swift" "$OUT/Sources/Tabber/SettingsModel.swift"

rm -rf "$OUT/Tests"
mkdir -p "$OUT/Tests/TabberTests"
for file in "$SRC/TabberTests/"*.swift; do
    [ -e "$file" ] || continue
    base="$(basename "$file" .swift)"
    if is_app_only "$base"; then
        continue
    fi
    ln -sfn "$file" "$OUT/Tests/TabberTests/$(basename "$file")"
done

# The recorded sessions, where RecordedSession looks for them, walking up from its own file.
# Xcode's test host may not have the source tree available, so there those tests are skipped when unreadable.
mkdir -p "$OUT/Tools/fixtures"
ln -sfn "$SRC/Tools/fixtures/recorded" "$OUT/Tools/fixtures/recorded"
echo "Harness in $OUT, linked to $SRC. Run: cd \"$OUT\" && swift test"
