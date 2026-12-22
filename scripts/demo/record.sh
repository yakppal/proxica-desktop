#!/usr/bin/env bash
# Record the sidebar demo video with scripted actions in a demo home.
#
#   scripts/demo/record.sh             record build/demo/proxica-demo.mp4
#   scripts/demo/record.sh --dry-run   run the actions without recording
#
# Proxica runs on a generated home folder (make_home.py), so the sidebar
# shows invented folders and sessions only. Claude Code runs for real, with
# the token in ~/.config/proxica-demo/claude-token (from `claude
# setup-token`): a login can't be saved in the demo home, which has no
# keychain. codex and gemini are stand-ins (cli_stub.py) and are not opened.
#
# Use a Debug build: a Release build keeps its store key in the Keychain and
# stalls on a "keychain cannot be found" dialog in the demo home.
#
# The demo home does not cover preferences: the app reads and writes the
# Debug build's own (com.yakppal.proxica.debug). They are saved before the
# run and put back after it.
#
# SPEED=1.4 scripts/demo/record.sh plays the finished video that much faster.
#
# SCENE picks what is filmed:
#   full      folder options, four sessions into a 2x2 grid, quit and reopen
#             (build/demo/proxica-demo.mp4)
#   restore   the grid is built off camera; only quit and reopen are filmed
#             (build/demo/proxica-restore.mp4)
#
# The terminal that runs this needs, in System Settings › Privacy & Security:
#   Accessibility                       to find and click controls
#   Screen & System Audio Recording     to record
# Keep your hands off the mouse and keyboard while it runs (about a minute).
#
# Needs: cliclick, ffmpeg (brew install cliclick ffmpeg), claude.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && cd .. && pwd)"
DEMO="$ROOT/scripts/demo"
OUT="$ROOT/build/demo"
APP="${APP:-$ROOT/build/Debug/Proxica.app}"
# Outside your home folder, so no tooltip or path on screen names you.
DEMO_HOME="${DEMO_HOME:-/Users/Shared/proxica-demo/home}"
TOKEN_FILE="${TOKEN_FILE:-$HOME/.config/proxica-demo/claude-token}"
# Window rectangle on the main display, in points. Tall enough for the
# options editor, which hangs 800 points below the tab bar.
X="${X:-100}" Y="${Y:-80}" W="${W:-1360}" H="${H:-850}"
# Each folder's theme, set before the recording starts: four backgrounds
# that can't be mistaken for each other (light, navy, grey-purple, brick).
# The label is the folder's row in the Claude Code card.
FOLDERS=(
    "~/code/acme-web, 3 sessions|Catppuccin Latte"
    "~/code/orbit-api, 2 sessions|Aardvark Blue"
    "~/code/notes-ios, 1 sessions|Dracula"
    "~/work/data-pipeline, 1 sessions|Red Sands"
)
PREFS=com.yakppal.proxica.debug
SPEED="${SPEED:-1}"
SCENE="${SCENE:-full}"
case "$SCENE" in
    full) NAME=proxica-demo ;;
    restore) NAME=proxica-restore ;;
    *) echo "SCENE is full or restore" >&2; exit 2 ;;
esac
SECONDS_MAX=150
DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

for tool in cliclick ffmpeg claude; do
    command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done
[[ -x "$APP/Contents/MacOS/ghostty" ]] || { echo "no app at $APP (run scripts/build.sh)" >&2; exit 1; }
[[ -s "$TOKEN_FILE" ]] || { echo "no Claude token at $TOKEN_FILE (run claude setup-token)" >&2; exit 1; }
CLAUDE_CODE_OAUTH_TOKEN="$(tr -d '[:space:]' <"$TOKEN_FILE")"
export CLAUDE_CODE_OAUTH_TOKEN

mkdir -p "$OUT/bin"
AX="$OUT/ax"
if [[ ! -x "$AX" || "$DEMO/ax.swift" -nt "$AX" ]]; then
    swiftc -O "$DEMO/ax.swift" -o "$AX"
fi
PRESS="$OUT/press"
if [[ ! -x "$PRESS" || "$DEMO/press.swift" -nt "$PRESS" ]]; then
    swiftc -O "$DEMO/press.swift" -o "$PRESS"
fi
BACKDROP="$OUT/backdrop"
if [[ ! -x "$BACKDROP" || "$DEMO/backdrop.swift" -nt "$BACKDROP" ]]; then
    swiftc -O "$DEMO/backdrop.swift" -o "$BACKDROP"
fi
ln -sf "$(command -v claude)" "$OUT/bin/claude"
for cli in codex gemini; do
    ln -sf "$DEMO/cli_stub.py" "$OUT/bin/$cli"
done
chmod +x "$DEMO/cli_stub.py"

if [[ $DRY_RUN == 0 ]]; then
    rm -f "$OUT/probe.png"
    screencapture -x -R0,0,8,8 "$OUT/probe.png" 2>/dev/null || true
    [[ -s "$OUT/probe.png" ]] || { echo "no Screen Recording permission for this terminal" >&2; exit 1; }
    rm -f "$OUT/probe.png"
fi

python3 "$DEMO/make_home.py" "$DEMO_HOME" --real-claude "$OUT/cache"

defaults export "$PREFS" "$OUT/prefs-before.plist"
# Start with one plain window, not the tabs of the last run, and with
# "Reopen tabs and sessions" unticked in the quit dialog.
defaults write "$PREFS" proxica.skipRestoreOnce -bool true
defaults write "$PREFS" proxica.resumeOnRestore -bool false

# Starts Proxica on the demo home. Its pid goes to a file as well: the app
# is started again on camera, from inside the subshell the actions run in.
launch() {
    env -i \
        CFFIXED_USER_HOME="$DEMO_HOME" HOME="$DEMO_HOME" \
        USER="$USER" LOGNAME="$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 \
        PROXICA_DEMO_BIN="$OUT/bin" ZDOTDIR="$DEMO_HOME" \
        CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN" \
        PROXICA_DEMO_RESTORE_SECONDS=2.5 \
        PATH="$OUT/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        "$APP/Contents/MacOS/ghostty" >>"$OUT/app.log" 2>&1 &
    PID=$!
    echo "$PID" >"$OUT/app.pid"
}

: >"$OUT/app.log"
launch
RECORDER=""
# Black behind the window: its rounded corners would show the desktop, and
# so would the whole rectangle while the app is closed.
"$BACKDROP" "$X" "$Y" "$W" "$H" &
BACKDROP_PID=$!
cleanup() {
    local app i
    app="$(cat "$OUT/app.pid")"
    [[ -n "$RECORDER" ]] && kill -INT "$RECORDER" 2>/dev/null || true
    # Force-closed: a normal quit shows Proxica's quit dialog and waits. It
    # also writes the app's preferences over the ones put back below.
    kill -9 "$app" 2>/dev/null || true
    kill "$BACKDROP_PID" 2>/dev/null || true
    for ((i = 0; i < 20; i++)); do
        kill -0 "$app" 2>/dev/null || break
        sleep 0.1
    done
    defaults import "$PREFS" "$OUT/prefs-before.plist"
}
trap cleanup EXIT

# MARK: Helpers

# Waits until a control with this title or label is on screen.
wait_for() {
    local i
    for ((i = 0; i < ${2:-20} * 2; i++)); do
        "$AX" find "$PID" "$1" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    echo "timed out waiting for: $1" >&2
    return 1
}

# Waits until the session's status dot says busy or idle.
wait_status() {
    local i tree
    for ((i = 0; i < ${3:-30} * 2; i++)); do
        # Read whole, then searched: grep -q would end the pipe early.
        tree="$("$AX" dump "$PID")"
        grep -F "$1" <<<"$tree" | grep -E "AXButton \[[^]]*\] $2 \|" >/dev/null && return 0
        sleep 0.5
    done
    echo "timed out waiting for $1 to be $2" >&2
    return 1
}

# True while the demo window fills the recorded rectangle with nothing over
# it. Anything else would put the real desktop in the video.
in_frame() {
    [[ "$("$AX" frame "$PID")" == "$X $Y $W $H" ]] || { echo "the window is not at $X $Y $W $H" >&2; return 1; }
    "$AX" covered "$PID"
}

# Centre of the control with this title or label.
at() {
    local x y w h
    read -r x y w h < <("$AX" find "$PID" "$1")
    echo "$((x + w / 2)),$((y + h / 2))"
}

hover() { cliclick -e 400 "m:$(at "$1")"; }

click() {
    local p
    p="$(at "$1")"
    cliclick -e 300 "m:$p" w:100
    "$PRESS" "${p%,*}" "${p#*,}"
}

# Park the pointer over the terminal: resting on a row raises its tooltip.
rest() { cliclick -e 300 "m:$((X + 860)),$((Y + 520))"; }

# Clicks the switch on the row of this option. The switch has no label of
# its own.
click_toggle() {
    local x y w h p
    read -r x y w h < <("$AX" toggle "$PID" "$1")
    p="$((x + w / 2)),$((y + h / 2))"
    cliclick -e 300 "m:$p" w:100
    "$PRESS" "${p%,*}" "${p#*,}"
}

tab_count() { "$AX" tabs "$PID" | wc -l | tr -d ' '; }

# Session rows open on a double click, in a new tab. Then waits until the
# sidebar lists the session as running: that moves its folder to the top,
# and a click during the move would land on another row.
open_session() {
    local p before try i
    before="$(tab_count)"
    for try in 1 2; do
        p="$(at "$1")"
        cliclick -e 300 "m:$p" w:100
        "$PRESS" "${p%,*}" "${p#*,}" 2
        for ((i = 0; i < 8; i++)); do
            [[ "$(tab_count)" -gt "$before" ]] && break 2
            sleep 0.3
        done
        echo "double click $try opened nothing: $1" >&2
    done
    [[ "$(tab_count)" -gt "$before" ]] || { echo "no tab opened for: $1" >&2; return 1; }
    wait_status "$1" "(busy|idle)" 15
}

# Off camera: opens a session without the pointer, as VoiceOver would.
open_session_quietly() {
    local before i
    before="$(tab_count)"
    "$AX" perform "$PID" "$1" AXPress
    for ((i = 0; i < 20; i++)); do
        [[ "$(tab_count)" -gt "$before" ]] && break
        sleep 0.3
    done
    [[ "$(tab_count)" -gt "$before" ]] || { echo "no tab opened for: $1" >&2; return 1; }
    wait_status "$1" "(busy|idle)" 15
}

# Waits until this many Claude Code sessions are busy.
wait_busy() {
    local i tree
    for ((i = 0; i < ${2:-30} * 2; i++)); do
        tree="$("$AX" dump "$PID")"
        grep -E "Claude Code, .* sessions, $1 busy" <<<"$tree" >/dev/null && return 0
        sleep 0.5
    done
    echo "timed out waiting for $1 busy sessions" >&2
    return 1
}

# Sends the typed prompt. The Return comes from System Events: the terminal
# does not take cliclick's key press for one. Claude Code treats a Return
# that follows typing too closely as part of a paste, so wait first.
submit() {
    sleep 1
    osascript -e 'tell application "System Events" to key code 36'
    wait_busy 1 10
}

# A search field has no label of its own: it sits right of its magnifier.
click_search() {
    local x y w h
    read -r x y w h < <("$AX" find "$PID" "Search")
    cliclick -e 400 "m:$((x + 80)),$((y + h / 2))" w:150
    "$PRESS" "$((x + 80))" "$((y + h / 2))"
}

type_slowly() {
    local text="$1" i
    for ((i = 0; i < ${#text}; i++)); do
        cliclick "t:${text:i:1}" w:45
    done
}

# Starts a new chat with the button on the folder's row, which shows while
# the pointer is over the row.
new_chat() {
    local before i
    before="$(tab_count)"
    hover "$1"
    sleep 0.3
    click "$2"
    for ((i = 0; i < 10; i++)); do
        [[ "$(tab_count)" -gt "$before" ]] && break
        sleep 0.3
    done
    [[ "$(tab_count)" -gt "$before" ]] || { echo "no tab opened by: $2" >&2; return 1; }
    wait_status "New chat" "(busy|idle)" 15
}

# Drags a tab, named by its title or by its position (1 = leftmost), onto
# the terminal area, where it becomes a
# split. The target is a point of that area in percent,
# from its top left: the pane under it splits on the side nearest the point.
drag_tab_to_split() {
    local try before
    before="$(tab_count)"
    for try in 1 2; do
        drag_tab_once "$@"
        sleep 0.4
        # Split: the tab has left the tab bar.
        [[ "$(tab_count)" -lt "$before" ]] && return 0
        echo "drag $try left the tab in the tab bar: $1" >&2
    done
    return 1
}

drag_tab_once() {
    local x y w h title
    if [[ "$1" =~ ^[0-9]+$ ]]; then
        read -r x y w h title < <("$AX" tabs "$PID" | sed -n "${1}p")
    else
        read -r x y w h title < <("$AX" tabs "$PID" | grep -F "$1")
    fi
    [[ -n "$x" ]] || { echo "no tab: $1" >&2; return 1; }
    local fx=$((x + w / 2)) fy=$((y + h / 2))
    local tx=$((PANE_X + PANE_W * $2 / 100)) ty=$((PANE_Y + PANE_H * $3 / 100))
    cliclick -e 300 "m:$fx,$fy" w:150 "dd:$fx,$fy" w:250
    # A small move within the tab first: macOS starts a tab drag only once
    # the pointer has moved with the button down.
    cliclick "dm:$((fx + 4)),$fy" w:80 "dm:$((fx + 8)),$((fy + 2))" w:120
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        cliclick "dm:$((fx + (tx - fx) * i / 10)),$((fy + (ty - fy) * i / 10))" w:50
    done
    # Hold over the target: the split side is picked while hovering.
    cliclick "dm:$((tx + 2)),$ty" w:300 "dm:$tx,$ty" w:400 "du:$tx,$ty"
}

# MARK: Setup, off camera

wait_for "Rate limit the public endpoints" 20
"$AX" window "$PID" "$X" "$Y" "$W" "$H"
sleep 1

# CLIs running elsewhere on this Mac are found through the process table
# and would be listed with their real folders.
if "$AX" dump "$PID" | grep -F -e "/Users/$USER" -e "$HOME" >"$OUT/leak.txt"; then
    echo "the sidebar shows real paths (see $OUT/leak.txt): quit the CLIs running in them" >&2
    exit 1
fi
rm -f "$OUT/leak.txt"

# Every folder has its theme when the video starts. Through accessibility
# alone: no pointer, no keys.
for entry in "${FOLDERS[@]}"; do
    folder="${entry%%|*}" theme="${entry##*|}"
    "$AX" perform "$PID" "$folder" "Edit Claude Code options"
    wait_for "Appearance"
    "$AX" perform "$PID" "Appearance" AXPress
    wait_for "Choose Theme…"
    "$AX" perform "$PID" "Choose Theme…" AXPress
    wait_for "Use for This Folder"
    "$AX" field "$PID" "$theme"
    wait_for "Theme $theme"
    "$AX" perform "$PID" "Theme $theme" AXPress
    sleep 0.5
    "$AX" perform "$PID" "Use for This Folder" AXPress
    sleep 1
    "$AX" perform "$PID" "Save" AXPress
    sleep 1
done

# The setup may have moved the window, and other apps may have come forward.
"$AX" window "$PID" "$X" "$Y" "$W" "$H"
in_frame

# An inactive window ignores the first double click: click the terminal first.
cliclick "c:$((X + 860)),$((Y + 520))"
sleep 0.5
in_frame

# MARK: Actions, on camera

# Folder options: how this folder's sessions are started.
scene_options() {
    hover "~/code/acme-web, 3 sessions"
    sleep 0.3
    click "Claude Code options for ~/code/acme-web"
    wait_for "Accept edits"
    sleep 0.8
    click "Accept edits"
    sleep 0.4
    click "opus"
    sleep 0.6
    click "Permissions"
    wait_for "Skip all permission prompts"
    sleep 0.4
    click_toggle "Skip all permission prompts"
    sleep 1
    click "Save"
    sleep 0.6
}

# Four sessions, four folders, each in its folder's theme, dragged into a
# 2x2 grid. With "new", the first is a new chat started from the folder's
# row; otherwise all four are from the history, so every pane has a
# conversation to bring back.
scene_grid() {
    local first open=open_session
    if [[ "$1" == new ]]; then
        new_chat "~/code/acme-web, 3 sessions" "New Claude Code chat in ~/code/acme-web"
        first=2
    else
        # Off camera, so the pointer is not needed.
        open=open_session_quietly
        $open "Add dark mode toggle to settings"
        first="Add dark mode toggle to settings"
    fi
    $open "Write OpenAPI spec for v2"
    $open "Offline sync conflict resolution"
    $open "Backfill September events"
    sleep 0.5
    # The drags need the window in front.
    "$AX" window "$PID" "$X" "$Y" "$W" "$H"

    # Measured now: once it is split, the terminal area has no label to
    # find it by.
    read -r PANE_X PANE_Y PANE_W PANE_H < <("$AX" find "$PID" "Terminal pane")

    # Drag three tabs onto the terminal: four panes, four themes. The
    # window shows the last tab, which takes the others in. A new chat has
    # no title of its own: it is the tab after the shell.
    drag_tab_to_split "Offline sync conflict resolution" 90 50
    sleep 0.5
    drag_tab_to_split "Write OpenAPI spec for v2" 25 90
    sleep 0.5
    drag_tab_to_split "$first" 75 90
    rest
}

# Quit, asking for the tabs back, then open again: the panes come back and
# their sessions resume.
scene_quit_restore() {
    # When the quit starts, for cutting a clip of just this part.
    now >"$OUT/quit-start"
    # Through the app's own menu, by pid: a Command-Q would go to whichever
    # app is in front.
    osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to click menu item \"Quit Proxica\" of menu 1 of menu bar item 2 of menu bar 1" >/dev/null
    local box="Reopen tabs and sessions when Proxica opens again" i
    wait_for "$box"
    sleep 0.8
    # A click can be taken by the app coming forward: check each one.
    for i in 1 2 3; do
        click "$box"
        sleep 0.5
        [[ "$("$AX" value "$PID" "$box")" == 1 ]] && break
    done
    [[ "$("$AX" value "$PID" "$box")" == 1 ]] || { echo "could not tick: $box" >&2; return 1; }
    sleep 0.3
    click "Quit"
    # Black over everything until the app is back: whatever macOS brings
    # forward when it quits stays hidden. After the dialog has faded, or it
    # would show over the black.
    sleep 0.3
    kill -USR1 "$BACKDROP_PID"
    for ((i = 0; i < 20; i++)); do
        kill -0 "$PID" 2>/dev/null || break
        # The dialog still up: the click did not reach it.
        if ((i == 4)) && "$AX" find "$PID" "$box" >/dev/null 2>&1; then
            "$AX" perform "$PID" "Quit" AXPress
        fi
        sleep 0.5
    done
    # Never two copies at once: they would share the demo home.
    kill -0 "$PID" 2>/dev/null && { echo "Proxica did not quit" >&2; return 1; }
    sleep 0.6

    launch
    # As soon as the window is there, so that the restore overlay is seen.
    # Started from a script, the app does not come to the front on its own.
    for ((i = 0; i < 40; i++)); do
        "$AX" frame "$PID" >/dev/null 2>&1 && break
        sleep 0.1
    done
    "$AX" window "$PID" "$X" "$Y" "$W" "$H"
    kill -USR2 "$BACKDROP_PID"
    "$AX" window "$PID" "$X" "$Y" "$W" "$H"
    in_frame
    # A fixed hold: the overlay is over within a second or two and the
    # sessions draw soon after; the sidebar's status lags behind them.
    sleep 5
}

# What is filmed. Setup that SCENE keeps off camera runs before it.
shots() {
    sleep 1
    if [[ "$SCENE" == full ]]; then
        scene_options
        scene_grid new
        sleep 2
        scene_quit_restore "New chat" "Write OpenAPI spec for v2" "Offline sync conflict resolution" "Backfill September events"
    else
        scene_quit_restore "Add dark mode toggle to settings" "Write OpenAPI spec for v2" \
            "Offline sync conflict resolution" "Backfill September events"
    fi
}

now() { python3 -c 'import time; print(time.time())'; }

# Runs the actions with every command traced to run.log, then adds what
# they left behind. In a subshell, so that a failed step ends the actions
# but not the script.
LOG="$OUT/run.log"
FAILED=0
run_shots() {
    (set -x; shots) 2>"$LOG" &
    wait $! || FAILED=1
    PID="$(cat "$OUT/app.pid")"
    {
        echo "--- failed: $FAILED"
        echo "--- window: $("$AX" frame "$PID" 2>&1)"
        echo "--- tabs:"
        "$AX" tabs "$PID" 2>&1
        echo "--- windows and panes:"
        "$AX" dump "$PID" 2>&1 | grep -E "^AXWindow|Terminal pane|Terminal content|sessions, [0-9]+ busy" | cut -c1-150
    } >>"$LOG"
}

if [[ "$SCENE" == restore ]]; then
    # Off camera: the grid the video opens on, and the sessions settled.
    scene_grid history
    for title in "Add dark mode toggle to settings" "Write OpenAPI spec for v2" \
        "Offline sync conflict resolution" "Backfill September events"; do
        wait_status "$title" idle 40
    done
    in_frame
fi

if [[ $DRY_RUN == 1 ]]; then
    run_shots
    [[ $FAILED == 0 ]] || { echo "a step failed: see $LOG" >&2; exit 1; }
    echo "dry run finished"
    exit 0
fi

RAW="$OUT/$NAME.mov"
rm -f "$RAW"
screencapture -v -x -k -V "$SECONDS_MAX" -R"$X,$Y,$W,$H" "$RAW" &
RECORDER=$!
sleep 1
rm -f "$OUT/quit-start"
START=$(now)
run_shots
LENGTH=$(python3 -c "print(round($(now) - $START, 2))")
kill -INT "$RECORDER" 2>/dev/null || true
wait "$RECORDER" 2>/dev/null || true
RECORDER=""
[[ -s "$RAW" ]] || { echo "no recording was written" >&2; exit 1; }
if ! in_frame; then
    rm -f "$RAW"
    echo "the recording showed more than the demo window: deleted it" >&2
    exit 1
fi

ffmpeg -y -loglevel error -i "$RAW" -ss 1 -t "$LENGTH" \
    -vf "setpts=PTS/$SPEED,fps=30,scale=trunc(iw/2)*2:trunc(ih/2)*2" \
    -c:v libx264 -crf 20 -pix_fmt yuv420p -an -movflags +faststart \
    "$OUT/$NAME.mp4"
echo "==> $OUT/$NAME.mp4 (${LENGTH}s)"

# The full demo also yields its quit and restore on their own, from a
# second before the quit.
if [[ "$SCENE" == full && -s "$OUT/quit-start" ]]; then
    from=$(python3 -c "print(max(0, round($(cat "$OUT/quit-start") - $START - 1, 2)))")
    ffmpeg -y -loglevel error -ss "$from" -i "$OUT/$NAME.mp4" \
        -c:v libx264 -crf 20 -pix_fmt yuv420p -an -movflags +faststart \
        "$OUT/proxica-quit-restore.mp4"
    echo "==> $OUT/proxica-quit-restore.mp4 (from ${from}s of the full demo)"
fi
[[ $FAILED == 0 ]] || { echo "a step failed: the video is incomplete, see $LOG" >&2; exit 1; }
