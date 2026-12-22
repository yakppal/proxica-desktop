#!/usr/bin/env bash
# Build Proxica.app.
#
#   scripts/build.sh                 Debug build
#   scripts/build.sh Release         Release build
#   scripts/build.sh Debug --open    build and launch
#
# ARCHS defaults to this Mac's architecture, matching the native
# libghostty build. For a universal app: XCFRAMEWORK_TARGET=universal
# scripts/build-lib.sh, then ARCHS="arm64 x86_64" scripts/build.sh Release.
#
# Output: build/<Configuration>/Proxica.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-Debug}"
OPEN="${2:-}"

cd "$ROOT"

if [[ ! -d vendor/ghostty/macos/GhosttyKit.xcframework ]]; then
    "$ROOT/scripts/build-lib.sh"
fi

# Proxica's small patch queue on top of upstream (idempotent).
"$ROOT/scripts/apply-patches.sh"

# Regenerate the project so it always matches the pinned upstream.
python3 "$ROOT/scripts/gen-xcodeproj.py"

# Clean environment like upstream's build.nu: Homebrew or nvm tools on
# PATH must not leak into the Xcode build.
env -i \
    HOME="$HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    xcodebuild \
        -project Proxica.xcodeproj \
        -scheme Proxica \
        -configuration "$CONFIG" \
        SYMROOT="$ROOT/build" \
        ARCHS="${ARCHS:-$(uname -m)}" \
        ONLY_ACTIVE_ARCH=NO \
        build

APP="$ROOT/build/$CONFIG/Proxica.app"
echo "==> built $APP"

# Release builds carry the analytics keys from .env (gitignored); without
# them, or in Debug, the app sends nothing (Proxica/App/ProxicaAnalytics).
if [[ "$CONFIG" == "Release" ]]; then
    GA_ID="" GA_SECRET=""
    if [[ -f "$ROOT/.env" ]]; then
        GA_ID="$(sed -n 's/^PROXICA_GA_MEASUREMENT_ID=//p' "$ROOT/.env" | tail -1)"
        GA_SECRET="$(sed -n 's/^PROXICA_GA_API_SECRET=//p' "$ROOT/.env" | tail -1)"
    fi
    PLIST="$APP/Contents/Info.plist"
    for key in ProxicaGAMeasurementID ProxicaGAAPISecret; do
        /usr/libexec/PlistBuddy -c "Delete :$key" "$PLIST" >/dev/null 2>&1 || true
    done
    if [[ -n "$GA_ID" && -n "$GA_SECRET" ]]; then
        /usr/libexec/PlistBuddy -c "Add :ProxicaGAMeasurementID string $GA_ID" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :ProxicaGAAPISecret string $GA_SECRET" "$PLIST"
        echo "==> analytics on ($GA_ID)"
    else
        echo "==> analytics off (no PROXICA_GA_* in .env)"
    fi
fi

if [[ "$OPEN" == "--open" ]]; then
    open "$APP"
fi
