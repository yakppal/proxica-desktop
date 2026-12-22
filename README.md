# Proxica

A macOS terminal for AI coding CLIs. Proxica finds your Claude Code, Codex,
Gemini CLI, Qwen Code, Kimi, Qoder, and CodeBuddy sessions, lists them in a
sidebar with their live status, and opens or resumes them in native tabs.

Proxica is built on [Ghostty](https://github.com/ghostty-org/ghostty): the
terminal engine and window handling are Ghostty's, included unmodified as a
submodule with a few small patches. The session sidebar, folder options,
appearance editor, and everything else described here are Proxica's.

## Features

- **Session sidebar.** Sessions grouped by CLI and folder, read from each
  CLI's own files (`~/.claude`, `~/.codex`, `~/.gemini`, ...), with live
  busy/idle state, search, favorites, archive, and rename. Chats started from
  Proxica are listed even before their first prompt.
- **Open or resume in one click.** Focuses the tab a session is already in,
  resumes it otherwise, or re-attaches it in tmux.
- **Folder options.** Every flag each CLI supports (read from its `--help`),
  set per CLI and per folder, with an All-folders default. New chats and
  resumes use them.
- **Appearance.** Font, size, theme, cursor, and padding per folder or for
  everything; a theme gallery of every Ghostty theme plus your own themes.
- **Tabs and splits.** Drag a tab onto a terminal to split it, onto another
  window's tabs to join it, or out of the window to detach it.
- **Renamed folders.** When a project folder is renamed, its sessions and
  options follow it.

## Requirements

- macOS on Apple silicon (developed and tested on macOS 26)
- Xcode 26 with the Metal toolchain
  (`xcodebuild -downloadComponent MetalToolchain`)
- Zig at the exact version Ghostty requires. `scripts/build-lib.sh` prints the
  commands to install it from the official tarball into `~/.local/zig`.

## Building

```bash
git clone --recursive <this repository>
cd proxica-desktop
scripts/build.sh Debug        # builds libghostty, applies patches, builds the app
open build/Debug/Proxica.app
```

`scripts/build.sh Release` builds a release app. `scripts/sign.sh`,
`scripts/package-dmg.sh`, and `scripts/notarize.sh` sign it with a Developer ID
certificate, package a DMG, and notarize it; set `SIGN_IDENTITY` to your own
certificate. The version comes from the `VERSION` file. The package lands at
`dist/<version>/Proxica-<version>.dmg`, with the matching symbols (`.dSYM.zip`)
beside it, and each rebuild replaces it; bump `BUILD` for every package you ship.

Run the tests (session discovery, options, store) with:

```bash
swift test
```

## How it fits on Ghostty

- `vendor/ghostty` is the Ghostty repository at a pinned commit; it is never
  edited by hand.
- `patches/` holds a few small patches, each only a call into Proxica code,
  applied by `scripts/apply-patches.sh`. `docs/UPSTREAM.md` explains each one
  and how to update Ghostty.
- `scripts/gen-xcodeproj.py` generates `Proxica.xcodeproj` and the Info.plist
  from Ghostty's project.
- `Proxica/` is Proxica's own code: `Core/` (session discovery, the SQLite
  index, CLI options; no UI, testable with `swift test`), `Sessions/`,
  `Sidebar/`, `Tabs/`, and `App/`.

## License

Proxica is released under the [MIT License](LICENSE). Ghostty and the other
components it includes keep their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
