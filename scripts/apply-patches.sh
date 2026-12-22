#!/usr/bin/env bash
# Apply patches/*.patch to vendor/ghostty. Idempotent: already-applied
# patches are skipped. A patch that no longer applies fails loudly.
#
#   scripts/apply-patches.sh           apply all
#   scripts/apply-patches.sh --reset   discard local changes in vendor/ghostty first
#
# Patches are kept tiny: each only adds a call into Proxica code. See
# docs/UPSTREAM.md for why each one exists.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UPSTREAM="$ROOT/vendor/ghostty"

if [[ "${1:-}" == "--reset" ]]; then
    git -C "$UPSTREAM" checkout -- .
fi

shopt -s nullglob
for patch in "$ROOT"/patches/*.patch; do
    name="$(basename "$patch")"
    if git -C "$UPSTREAM" apply --reverse --check "$patch" 2>/dev/null; then
        echo "==> $name already applied"
    elif git -C "$UPSTREAM" apply --check "$patch" 2>/dev/null; then
        git -C "$UPSTREAM" apply "$patch"
        echo "==> applied $name"
    else
        echo "error: $name does not apply to vendor/ghostty at $(git -C "$UPSTREAM" rev-parse --short HEAD)" >&2
        echo "Files it touches:" >&2
        grep '^+++ b/' "$patch" | sed 's/^+++ b\//  /' >&2
        echo "Refresh it: edit the file in vendor/ghostty, then" >&2
        echo "  git -C vendor/ghostty diff -- <file> > patches/$name" >&2
        exit 1
    fi
done
