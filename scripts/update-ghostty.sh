#!/usr/bin/env bash
# Move vendor/ghostty to a new upstream ref and rebuild Proxica against it.
#
#   scripts/update-ghostty.sh v1.4.0      pin to a release tag
#   scripts/update-ghostty.sh <commit>    pin to a specific commit
#   scripts/update-ghostty.sh main        latest main (for experiments)
#
# Steps: fetch, checkout, regenerate Proxica.xcodeproj + Info.plist,
# rebuild libghostty, build the app. Any step that fails stops the script
# and prints what changed upstream in the files Proxica depends on.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UPSTREAM="$ROOT/vendor/ghostty"
REF="${1:?usage: update-ghostty.sh <tag|commit|main>}"

cd "$UPSTREAM"
OLD="$(git rev-parse HEAD)"

echo "==> fetching upstream"
git fetch --tags origin

if [[ "$REF" == "main" ]]; then REF="origin/main"; fi
# Drop Proxica's applied patches before moving; they are reapplied below.
git checkout --quiet -- .
git checkout --quiet "$REF"
NEW="$(git rev-parse HEAD)"

if [[ "$OLD" == "$NEW" ]]; then
    echo "==> already at $REF ($NEW)"
else
    echo "==> $OLD -> $NEW ($(git rev-list --count "$OLD..$NEW") commits)"
fi

# Files Proxica generates from or hooks into. Keep in sync with docs/UPSTREAM.md.
WATCHED=(
    macos/Sources/Features/Terminal/TerminalController.swift
    macos/Sources/Features/Terminal/TerminalView.swift
    macos/Ghostty.xcodeproj/project.pbxproj
    macos/Ghostty-Info.plist
    macos/Sources/App/MainMenu.xib
    macos/Sources/App/AppDelegate.swift
    macos/Sources/Features/Splits/SplitTree.swift
    macos/Sources/Ghostty/Surface\ View/SurfaceView.swift
    include/ghostty.h
    build.zig.zon
)

report() {
    echo
    echo "Upstream changes to files Proxica depends on ($OLD..$NEW):" >&2
    for f in "${WATCHED[@]}"; do
        n="$(git -C "$UPSTREAM" log --oneline "$OLD..$NEW" -- "$f" | wc -l | tr -d ' ')"
        if [[ "$n" != "0" ]]; then
            echo "  $f ($n commits)" >&2
            git -C "$UPSTREAM" log --format='      %h %s' "$OLD..$NEW" -- "$f" | head -5 >&2
        fi
    done
    echo "To roll back: git -C vendor/ghostty checkout $OLD && scripts/build.sh" >&2
}
trap 'report' ERR

cd "$ROOT"
echo "==> applying patches"
scripts/apply-patches.sh

echo "==> regenerating Proxica.xcodeproj"
python3 scripts/gen-xcodeproj.py

echo "==> rebuilding libghostty"
rm -rf vendor/ghostty/macos/GhosttyKit.xcframework
scripts/build-lib.sh

echo "==> building Proxica"
scripts/build.sh Debug

trap - ERR
echo
echo "==> Proxica builds against $NEW"
echo "    Commit the bump:  git add vendor/ghostty Proxica.xcodeproj Resources && git commit"
