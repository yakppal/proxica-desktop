#!/usr/bin/env bash
# Package a signed Proxica.app into a signed, laid-out DMG.
#
#   scripts/package-dmg.sh [path/to/Proxica.app]
#
# Window design: "A · Quiet light" on the Proxica design canvas. The
# background comes from scripts/make-dmg-background.swift (1x + 2x in one
# TIFF); Finder places the two icons over it at fixed positions.
#
# Output, one per version (dist/ is gitignored and never cleaned by builds):
#   dist/<version>/Proxica-<version>.dmg
#   dist/<version>/Proxica-<version>.dSYM.zip   symbols for crash reports
# Each package replaces the previous one for its version. Uses the same
# SIGN_IDENTITY as scripts/sign.sh.
# Notarize afterwards with scripts/notarize.sh.
# Needs permission for the terminal to control Finder (asked once).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/Release/Proxica.app}"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
OUT_DIR="$ROOT/dist/$VERSION"
DMG="$OUT_DIR/Proxica-$VERSION.dmg"
DSYM="$APP.dSYM"
DSYM_ZIP="$OUT_DIR/Proxica-$VERSION.dSYM.zip"
VOLNAME="Proxica"

mkdir -p "$OUT_DIR"

# Layout, in the background image's points (680 x 412).
WIN_W=680
WIN_H=412
TITLEBAR=28
APP_POS="186, 182"
APPS_POS="494, 182"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep 'Developer ID Application: Proxica, Inc.' | head -1 | awk '{print $2}')"
fi

WORK="$(mktemp -d)"
cleanup() {
    [[ -n "${MOUNT_DEV:-}" ]] && hdiutil detach -quiet "$MOUNT_DEV" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# A volume with the same name would make Finder address the wrong disk.
# macOS mounts extra same-named disks as "/Volumes/Proxica 1", "... 2":
# eject them all, by device.
while read -r dev; do
    hdiutil detach -quiet "$dev" || hdiutil detach -force -quiet "$dev"
done < <(mount | awk -v v="$VOLNAME" 'index($0, " on /Volumes/" v " (") || match($0, " on /Volumes/" v " [0-9]+ \\(") { print $1 }')

echo "==> staging"
SRC="$WORK/src"
mkdir -p "$SRC/.background"
ditto "$APP" "$SRC/Proxica.app"
ln -s /Applications "$SRC/Applications"
swift "$ROOT/scripts/make-dmg-background.swift" "$WORK/bg" "$VERSION" >/dev/null
tiffutil -cathidpicheck "$WORK/bg/background.png" "$WORK/bg/background@2x.png" -out "$SRC/.background/background.tiff" >/dev/null
cp "$APP/Contents/Resources/Proxica.icns" "$SRC/.VolumeIcon.icns"

echo "==> building writable image"
RW="$WORK/rw.dmg"
hdiutil create -volname "$VOLNAME" -srcfolder "$SRC" -fs HFS+ -format UDRW -ov -quiet "$RW"
MOUNT_DEV="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1}')"
MOUNT_DIR="/Volumes/$VOLNAME"
SetFile -a C "$MOUNT_DIR"

echo "==> laying out the Finder window"
# Finder can lag behind the mount; wait until it can address the disk.
for _ in $(seq 1 20); do
    [[ "$(osascript -e "tell application \"Finder\" to exists disk \"$VOLNAME\"")" == "true" ]] && break
    sleep 0.5
done
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLNAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 200 + $WIN_W, 120 + $WIN_H + $TITLEBAR}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set shows item info of opts to false
        set shows icon preview of opts to true
        set background picture of opts to file ".background:background.tiff"
        set position of item "Proxica.app" of container window to {$APP_POS}
        set position of item "Applications" of container window to {$APPS_POS}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT

# Finder writes .DS_Store asynchronously; wait for it before detaching.
for _ in $(seq 1 20); do
    [[ -f "$MOUNT_DIR/.DS_Store" ]] && break
    sleep 0.5
done
[[ -f "$MOUNT_DIR/.DS_Store" ]] || { echo "Finder did not save the window layout" >&2; exit 1; }
chmod -Rf go-w "$MOUNT_DIR" || true
sync
hdiutil detach -quiet "$MOUNT_DEV"
MOUNT_DEV=""

echo "==> compressing"
rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -quiet -o "$DMG"

if [[ -n "$SIGN_IDENTITY" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
    codesign --verify --verbose=2 "$DMG"
fi

# The release binary is stripped, so its dSYM is the only way to read crash
# reports from this build. Keep it next to the DMG, but only if it matches.
if [[ -d "$DSYM" ]]; then
    app_uuid="$(dwarfdump --uuid "$APP/Contents/MacOS/ghostty" | awk '{print $2}')"
    dsym_uuid="$(dwarfdump --uuid "$DSYM" | awk '{print $2}')"
    if [[ "$app_uuid" == "$dsym_uuid" ]]; then
        rm -f "$DSYM_ZIP"
        ditto -c -k --keepParent "$DSYM" "$DSYM_ZIP"
        echo "==> $DSYM_ZIP"
    else
        echo "warning: $DSYM does not match the app binary; symbols not archived" >&2
    fi
else
    echo "warning: no dSYM at $DSYM; symbols not archived" >&2
fi
echo "==> $DMG"
