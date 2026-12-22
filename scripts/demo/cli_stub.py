#!/usr/bin/python3
"""Stand-in for claude, codex and gemini in demo recordings.

record.sh links this file as bin/claude, bin/codex and bin/gemini in front of
the real CLIs. It calls no model: it replays the synthetic transcript's prompt
and reports the live state the real CLI would, so Proxica's sidebar shows the
session as busy, then idle.

  claude   writes ~/.claude/sessions/<pid>.json, as Claude Code does
  gemini   is found in the process table; busy while its transcript changes
  codex    is only found as a native binary, so it shows no live state
"""
import atexit
import glob
import json
import os
import signal
import sys
import time
import uuid

cli = os.path.basename(sys.argv[0])
args = sys.argv[1:]
home = os.environ["HOME"]

if "--help" in args or "--version" in args:
    print(f"{cli} 0.0.0 (demo)")
    sys.exit(0)

session_id = None
for flag in ("--resume", "-r", "resume", "--session-id"):
    if flag in args and args.index(flag) + 1 < len(args):
        session_id = args[args.index(flag) + 1]
session_id = session_id or str(uuid.uuid4())

PATTERNS = {
    "claude": f"{home}/.claude/projects/*/{session_id}.jsonl",
    "codex": f"{home}/.codex/sessions/*/*/*/rollout-*-{session_id}.jsonl",
    "gemini": f"{home}/.gemini/tmp/*/chats/session-*-{session_id[:8]}.jsonl",
}
found = glob.glob(PATTERNS.get(cli, ""))
transcript = found[0] if found else None


def first_prompt():
    if not transcript:
        return None
    with open(transcript) as f:
        for line in f:
            rec = json.loads(line)
            if rec.get("type") == "user":  # claude, gemini
                content = rec.get("message", rec).get("content")
                return content if isinstance(content, str) else content[0]["text"]
            payload = rec.get("payload", {})
            if payload.get("type") == "user_message":  # codex
                return payload["message"]
    return None


registry = f"{home}/.claude/sessions/{os.getpid()}.json" if cli == "claude" else None


def set_status(status):
    if registry:
        os.makedirs(os.path.dirname(registry), exist_ok=True)
        with open(registry + ".tmp", "w") as f:
            json.dump({"pid": os.getpid(), "sessionId": session_id, "cwd": os.getcwd(), "status": status,
                       "entrypoint": "cli", "startedAt": int(started * 1000)}, f)
        os.replace(registry + ".tmp", registry)


def touch():
    if not transcript:
        return
    if cli == "gemini":
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
        with open(transcript, "a") as f:
            f.write(json.dumps({"$set": {"lastUpdated": stamp}}) + "\n")
    else:
        os.utime(transcript)


def cleanup():
    if registry and os.path.exists(registry):
        os.remove(registry)


def say(text, style="0"):
    print(f"\033[{style}m{text}\033[0m", flush=True)


def work(steps):
    set_status("busy")
    for step in steps:
        touch()
        time.sleep(0.9)
        say("  " + step, "2")
    touch()
    set_status("idle")


started = time.time()
atexit.register(cleanup)
for sig in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(sig, lambda *_: sys.exit(0))

# Clear the command echo and login(1)'s "Last login" line.
print("\033[2J\033[3J\033[H", end="")
say(f"{cli} · demo session", "2")
prompt = first_prompt()
if prompt:
    say(f"\n> {prompt}\n", "1")
    work(["Reading the project", "Editing 3 files", "Running the tests", "Done: 12 tests passed"])
else:
    set_status("idle")

while True:
    try:
        line = input("\n> ")
    except (EOFError, KeyboardInterrupt):
        break
    if line.strip() in ("exit", "/exit", "quit"):
        break
    if line.strip():
        print()
        work(["Thinking", "Editing 1 file", "Done"])
