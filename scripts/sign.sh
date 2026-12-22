#!/usr/bin/env bash
# Sign a built Proxica.app with a Developer ID certificate, inside-out,
# with hardened runtime and a secure timestamp, then verify it.
#
#   scripts/sign.sh [path/to/Proxica.app]
#
# SIGN_IDENTITY: certificate SHA-1 or name. Defaults to the
#   "Developer ID Application: Proxica, Inc." certificate in the keychain.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/Release/Proxica.app}"
ENTITLEMENTS="$ROOT/vendor/ghostty/macos/Ghostty.entitlements"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep 'Developer ID Application: Proxica, Inc.' | head -1 | awk '{print $2}')"
fi
[[ -n "$SIGN_IDENTITY" ]] || { echo "No Developer ID Application certificate found; set SIGN_IDENTITY." >&2; exit 1; }
[[ -d "$APP" ]] || { echo "Not found: $APP (run scripts/build.sh Release first)" >&2; exit 1; }

sign() {
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"
}

echo "==> signing with $SIGN_IDENTITY"

# Sparkle's nested helpers first (XPC services, Autoupdate, Updater.app),
# then the framework itself.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE" ]]; then
    for xpc in "$SPARKLE"/Versions/B/XPCServices/*.xpc; do
        [[ -e "$xpc" ]] && sign "$xpc"
    done
    [[ -e "$SPARKLE/Versions/B/Autoupdate" ]] && sign "$SPARKLE/Versions/B/Autoupdate"
    [[ -e "$SPARKLE/Versions/B/Updater.app" ]] && sign "$SPARKLE/Versions/B/Updater.app"
    sign "$SPARKLE"
fi

# Any other embedded frameworks, dylibs, and plug-ins.
while IFS= read -r -d '' item; do
    sign "$item"
done < <(find "$APP/Contents" \( -name "*.dylib" -o -name "*.framework" -o -name "*.plugin" -o -name "*.appex" \) \
         -not -path "*Sparkle.framework*" -print0)

# The app last, with its entitlements.
sign --entitlements "$ENTITLEMENTS" "$APP"

echo "==> verifying"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E "Identifier|Authority=Developer|TeamIdentifier|Timestamp|flags"
echo "==> signed $APP"
