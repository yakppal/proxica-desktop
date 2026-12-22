# Tracking upstream Ghostty

Proxica is built from an unmodified Ghostty checkout plus Proxica-only code.

## Layout

| Path | Owner | Notes |
|---|---|---|
| `vendor/ghostty/` | upstream | git submodule, never edited by hand |
| `Proxica/` | Proxica | Swift/ObjC and assets, compiled into the app via a synchronized Xcode group |
| `Resources/Proxica-Info.plist` | generated | derived from upstream `Ghostty-Info.plist` |
| `Proxica.xcodeproj` | generated | derived from upstream `Ghostty.xcodeproj` |
| `scripts/` | Proxica | build, generate, update |

## How Proxica hooks in without patches

- **Project.** `scripts/gen-xcodeproj.py` copies upstream's project, roots its main group at `vendor/ghostty/macos`, adds `Proxica/` as a second synchronized group, and rebrands the app target. The Swift module stays `Ghostty` because upstream XIBs bind classes to that module.
- **Entry point.** `Proxica/App/ProxicaLoader.m` registers for `NSApplicationDidFinishLaunchingNotification` from `+load` and calls `ProxicaBootstrap.run()`. No upstream file calls Proxica.
- **Branding.** Menu titles from upstream XIBs are rewritten at runtime in `ProxicaBranding`. The updater menu item is hidden.
- **Updates.** `Proxica-Info.plist` sets `SUEnableAutomaticChecks = false`, which upstream's `AppDelegate` honors by disabling automatic checks and downloads. `SUPublicEDKey` is an inert key with no private half, so no update, Ghostty's included, can validate. Phase 5 replaces both with Proxica's own feed and key.
- **Dock tile plugin.** Dropped. It reads Ghostty's own defaults domain.

## Patch queue

Applied by `scripts/apply-patches.sh` (run by `build.sh` and `update-ghostty.sh`). Idempotent; a patch that no longer applies stops the build and names the file.

| Patch | Upstream file | Change | Why a runtime hook won't do |
|---|---|---|---|
| `0001-terminal-window-sidebar.patch` | `Features/Terminal/TerminalController.swift` | Wraps the window's SwiftUI root `TerminalView` in `ProxicaWindowContent`, which adds the session sidebar | The root view is built inline; re-hosting `contentView` at runtime breaks upstream's `terminalViewContainer` lookup and would fail silently on layout changes |
| `0002-proxica-config-file.patch` | `App/AppDelegate.swift` | Loads Terminal.app's SF Mono for this process (`FontCatalog.registerTerminalAppFonts()`), then creates the terminal app with `ProxicaConfigFile.prepare()` as its config path | Upstream only honors `GHOSTTY_CONFIG_PATH` in Debug builds; Release builds always load Ghostty's own config files. An env var would also leak into user shells |
| `0003-window-keeps-app-appearance.patch` | `Features/Terminal/TerminalController.swift` | Passes the focused surface's derived config through `ProxicaWindowStyle.windowAppearance` in `syncAppearance(_:)` | Upstream styles the window (titlebar, tab bar, background, transparency) from the focused surface's config; a folder's appearance must stay inside the terminal area |
| `0004-status-views.patch` | `Features/Terminal/ErrorView.swift`, `Features/Terminal/TerminalView.swift`, `Ghostty/Surface View/SurfaceView.swift` | Error screens show `ProxicaErrorIcon` instead of the Ghostty ghost (and say "restart Proxica"); the startup state shows `ProxicaLoadingView` (a spinner) instead of a bare "Loading" label | The views are private SwiftUI bodies with the image name inline; the ghost comes from upstream's asset catalog, which also holds images upstream still needs |
| `0005-grab-handle-chip.patch` | `Ghostty/Surface View/SurfaceGrabHandle.swift` | The pane drag handle draws `ProxicaGrabHandleChip` (a capsule with a background) instead of a bare 30% ellipsis | The ellipsis is private SwiftUI inside the handle view; it was nearly invisible on most terminal themes |
| `0006-window-chrome-keeps-app-color.patch` | `Features/Terminal/Window Styles/TerminalWindow.swift` | `preferredBackgroundColor` skips a surface when `ProxicaWindowStyle.keepsAppChrome` says so, falling back to the app-wide color | 0003 alone is not enough: the titlebar styles (transparent, tabs) paint the titlebar and tab bar and pick light/dark from `preferredBackgroundColor`, which reads the surface's own config directly |
| `0007-no-ghost-placeholder-title.patch` | `Features/Terminal/BaseTerminalController.swift`, `Ghostty/Surface View/SurfaceView_AppKit.swift`, `Features/Terminal/Window Styles/*.xib` | Windows start with an empty title, and the "no title yet" fallbacks use `ProxicaTabTitles.placeholder` (empty) instead of `"👻"` | `ProxicaTabTitles` could only rewrite the title after the tab bar had drawn it, so every new tab flashed the ghost |
| `0008-quit-asks-to-reopen.patch` | `App/AppDelegate.swift`, `Features/Terminal/TerminalRestorable.swift` | `applicationShouldTerminate` asks `ProxicaQuit.confirm` first (one dialog: running-program warning plus a "Reopen tabs and sessions" checkbox); window restoration returns no window when `ProxicaQuit.skipsRestore` | AppKit captures window state before `applicationShouldTerminate` runs, so a "don't reopen" answer can only be honored by the next launch's restoration, which upstream does inline |

Add a patch only when a runtime hook is impossible, keep it to a call into Proxica code, and list it here. Because patches modify the submodule's working tree, `git status` in pxdesktop shows `vendor/ghostty` as modified content; that is expected.

## Hooks used without patches

- Surface ids survive Ghostty's window restoration, so Proxica stores surface id -> session links in `UserDefaults` (`proxica.surfaceSessions`) and resumes restored tabs by sending Ghostty's `text:` binding action (raw pty input, not paste).
- `ProxicaDictation.swift` overrides `Ghostty.SurfaceView.setAccessibilityValue(_:)` (ignoring writes) so the surface's AXValue reports settable. Voice Control only enables dictation for elements with a settable AXValue; the words still arrive through `setMarkedText`/`insertText`. Drop it if upstream fixes [discussion #8717](https://github.com/ghostty-org/ghostty/discussions/8717).
- `TerminalController.all`, `surfaceTree`, `surfaceModel.ttyName/foregroundPID`, `focusSurface`, and `newTab/newWindow(withBaseConfig:)` are internal upstream APIs Proxica calls directly. Watch them on updates.

## Updating

```bash
scripts/update-ghostty.sh v1.4.0     # or a commit, or main
```

The script fetches, checks out the ref, regenerates the project and Info.plist, rebuilds libghostty, and builds the app. On failure it lists upstream commits that touched the files Proxica depends on, and prints the rollback command.

`gen-xcodeproj.py` fails loudly when an anchor it relies on disappears (for example the app target is renamed). Fix the script, not upstream.

## Known upstream branding left in place

- Config: Proxica uses its own file, `~/Library/Application Support/Proxica/config`, imported once from Ghostty's config on first launch. Settings… opens Proxica Settings; the Appearance tab edits a managed block at the end of that file.
- About shows Proxica's standard About panel with the Ghostty MIT credit; the Ghostty Help link is hidden.
- `TERM_PROGRAM=ghostty` and the `ghostty` executable name inside the bundle, required by shell integration.

## Toolchain

- Zig: the exact `minimum_zig_version` from `vendor/ghostty/build.zig.zon`, installed from the official tarball into `~/.local/zig/<version>/`. No Homebrew. `scripts/build-lib.sh` prints the install commands when it is missing.
- Xcode 26 with the macOS 26 SDK and Metal toolchain.
