#!/usr/bin/env bash
# Notarize and staple a signed Proxica DMG so Gatekeeper accepts it after
# download.
#
#   scripts/notarize.sh [path/to/Proxica.dmg]
#
# Credentials, either:
#   .env (gitignored, see .env.example): NOTARY_APPLE_ID, NOTARY_PASSWORD
#       (an app-specific password), NOTARY_TEAM_ID
#   or a keychain profile, stored once with
#       xcrun notarytool store-credentials proxica \
#           --apple-id <your Apple ID> --team-id X98MWPUZMW
#   NOTARY_PROFILE overrides the profile name (default: proxica).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DMG="${1:-$(ls -t "$ROOT"/dist/*/Proxica-*.dmg | head -1)}"
PROFILE="${NOTARY_PROFILE:-proxica}"

if [[ -f "$ROOT/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "$ROOT/.env"
    set +a
fi
if [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]; then
    AUTH=(--apple-id "$NOTARY_APPLE_ID" --password "$NOTARY_PASSWORD" --team-id "${NOTARY_TEAM_ID:-X98MWPUZMW}")
else
    AUTH=(--keychain-profile "$PROFILE")
fi

echo "==> submitting $DMG (this usually takes a few minutes)"
xcrun notarytool submit "$DMG" "${AUTH[@]}" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
echo "==> notarized and stapled $DMG"
