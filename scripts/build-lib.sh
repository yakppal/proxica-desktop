#!/usr/bin/env bash
# Build GhosttyKit.xcframework and the bundled resources (terminfo, shell
# integration, themes) from vendor/ghostty, without building Ghostty.app.
#
# Output lands where the Xcode project expects it:
#   vendor/ghostty/macos/GhosttyKit.xcframework
#   vendor/ghostty/zig-out/share/...
#
# Zig comes from the official tarball, not Homebrew. Override with ZIG=.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UPSTREAM="$ROOT/vendor/ghostty"

required="$(sed -nE 's/.*minimum_zig_version = "([^"]+)".*/\1/p' "$UPSTREAM/build.zig.zon")"
ZIG="${ZIG:-$HOME/.local/zig/$required/zig}"

if [[ ! -x "$ZIG" ]]; then
    cat >&2 <<EOF
Zig $required not found at $ZIG

Install the official build (no Homebrew):
  mkdir -p ~/.local/zig && cd ~/.local/zig
  curl -fLO https://ziglang.org/download/$required/zig-aarch64-macos-$required.tar.xz
  tar xf zig-aarch64-macos-$required.tar.xz && mv zig-aarch64-macos-$required $required
  rm zig-aarch64-macos-$required.tar.xz

Or point ZIG=/path/to/zig at an existing $required binary.
EOF
    exit 1
fi

have="$("$ZIG" version)"
if [[ "$have" != "$required" ]]; then
    echo "Zig $required required by vendor/ghostty, found $have at $ZIG" >&2
    exit 1
fi

# Optimize=ReleaseFast for the library even when the app is Debug; a Debug
# libghostty is very slow to render. Pass OPTIMIZE=Debug to override.
OPTIMIZE="${OPTIMIZE:-ReleaseFast}"
# native = this Mac's arch only (fast local builds). Release DMGs use
# XCFRAMEWORK_TARGET=universal for arm64 + x86_64.
XCFRAMEWORK_TARGET="${XCFRAMEWORK_TARGET:-native}"

echo "==> zig build (libghostty, $OPTIMIZE, $XCFRAMEWORK_TARGET) with $ZIG"
cd "$UPSTREAM"
"$ZIG" build \
    -Demit-macos-app=false \
    -Dxcframework-target="$XCFRAMEWORK_TARGET" \
    -Doptimize="$OPTIMIZE"

test -d "$UPSTREAM/macos/GhosttyKit.xcframework" || {
    echo "GhosttyKit.xcframework was not produced" >&2
    exit 1
}
echo "==> ok: $UPSTREAM/macos/GhosttyKit.xcframework"
