#!/usr/bin/env python3
"""Builds a demo home directory with invented projects and AI CLI sessions.

Usage: make_home.py <home-dir> [--real-claude <cache-dir>]

Folders, names and transcripts are invented. With --real-claude, the Claude
sessions marked REAL below are real conversations about the demo projects,
so that Claude Code can resume them on camera. They are made once with
`claude -p` (token in CLAUDE_CODE_OAUTH_TOKEN) and kept in <cache-dir>.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import uuid

home = os.path.abspath(sys.argv[1])
cache = os.path.abspath(sys.argv[3]) if len(sys.argv) > 3 and sys.argv[2] == "--real-claude" else None
if os.path.exists(home) and not os.path.exists(f"{home}/.proxica-demo-home"):
    sys.exit(f"{home} exists and is not a demo home: not replacing it")
now = time.time()
MIN, HOUR, DAY = 60, 3600, 86400

# (folder, cli, title, first prompt, age in seconds)
SESSIONS = [
    ("code/acme-web", "claude", "Add dark mode toggle to settings", "add a dark mode toggle to the settings page", 4 * MIN),
    ("code/acme-web", "claude", "Fix flaky checkout test", "the checkout e2e test fails one run in five, find out why", 3 * HOUR),
    ("code/acme-web", "claude", "Migrate forms to server actions", "migrate the signup and login forms to server actions", 2 * DAY),
    ("code/acme-web", "codex", "Speed up image pipeline", "profile the image resize pipeline and make it faster", 26 * MIN),
    ("code/orbit-api", "claude", "Rate limit the public endpoints", "add per-key rate limiting to the public endpoints", 47 * MIN),
    ("code/orbit-api", "claude", "Write OpenAPI spec for v2", "write an OpenAPI spec for the v2 routes", 1 * DAY),
    ("code/orbit-api", "codex", "Postgres connection pool tuning", "tune the postgres pool, we see timeouts under load", 5 * HOUR),
    ("code/orbit-api", "gemini", "Explain the billing module", "walk me through how the billing module works", 3 * DAY),
    ("code/notes-ios", "claude", "Offline sync conflict resolution", "design conflict resolution for offline sync", 90 * MIN),
    ("code/notes-ios", "gemini", "SwiftUI list performance", "the notes list stutters with 5k rows, why?", 8 * HOUR),
    ("code/notes-ios", "codex", "Add share extension", "add a share extension that saves text to a note", 4 * DAY),
    ("work/data-pipeline", "claude", "Backfill September events", "write a backfill job for the september events table", 6 * HOUR),
    ("work/data-pipeline", "gemini", "Parquet schema evolution", "how should we evolve the parquet schema safely?", 5 * DAY),
]

# Claude sessions that are resumed on camera: title -> the question asked
# for real when the session is made.
REAL = {
    "Add dark mode toggle to settings":
        "Where should a dark mode toggle go in this project? Answer in two sentences. Don't change any files.",
    "Rate limit the public endpoints":
        "Which endpoints here are public and need rate limiting? Answer in two sentences. Don't change any files.",
    "Write OpenAPI spec for v2":
        "Which routes would an OpenAPI spec for this API list? Answer in two sentences. Don't change any files.",
    "Offline sync conflict resolution":
        "How would you add offline sync to this app? Answer in two sentences. Don't change any files.",
    "Backfill September events":
        "What does the backfill job do today? Answer in two sentences. Don't change any files.",
}

# Small projects, so that questions about them have answers.
PROJECTS = {
    "code/acme-web": {
        "README.md": "# acme-web\n\nStorefront for Acme: React, TypeScript, Vite.\n",
        "package.json": json.dumps({"name": "acme-web", "private": True, "scripts": {"dev": "vite", "test": "vitest"},
                                    "dependencies": {"react": "^19.0.0", "react-dom": "^19.0.0"}}, indent=2) + "\n",
        "src/App.tsx": """import { Settings } from "./pages/Settings";
import { Checkout } from "./pages/Checkout";

export function App() {
  const page = location.pathname === "/settings" ? <Settings /> : <Checkout />;
  return <main className="app">{page}</main>;
}
""",
        "src/pages/Settings.tsx": """import { useState } from "react";

export function Settings() {
  const [emails, setEmails] = useState(true);
  return (
    <section>
      <h1>Settings</h1>
      <label>
        <input type="checkbox" checked={emails} onChange={(e) => setEmails(e.target.checked)} />
        Order emails
      </label>
    </section>
  );
}
""",
        "src/pages/Checkout.tsx": """export function Checkout() {
  return (
    <section>
      <h1>Checkout</h1>
      <button type="submit">Pay</button>
    </section>
  );
}
""",
        "src/theme.css": ":root {\n  --bg: #ffffff;\n  --fg: #1b1b1f;\n}\n\nbody {\n  background: var(--bg);\n  color: var(--fg);\n}\n",
    },
    "code/orbit-api": {
        "README.md": "# orbit-api\n\nHTTP API for Orbit: FastAPI and Postgres.\n",
        "pyproject.toml": '[project]\nname = "orbit-api"\nversion = "2.3.0"\ndependencies = ["fastapi", "asyncpg"]\n',
        "orbit/main.py": """from fastapi import Depends, FastAPI

from .auth import require_key

app = FastAPI(title="Orbit API")


@app.get("/health")
async def health():
    return {"ok": True}


@app.get("/v2/satellites")
async def satellites(limit: int = 50):
    return {"items": [], "limit": limit}


@app.post("/v2/passes/search")
async def search_passes(query: dict):
    return {"items": []}


@app.get("/v2/account", dependencies=[Depends(require_key)])
async def account():
    return {"plan": "free"}
""",
        "orbit/auth.py": """from fastapi import Header, HTTPException


async def require_key(x_api_key: str = Header(default="")):
    if not x_api_key:
        raise HTTPException(status_code=401, detail="API key required")
""",
    },
    "code/notes-ios": {
        "README.md": "# notes-ios\n\nNotes app for iOS: SwiftUI, offline first.\n",
        "Notes/NotesApp.swift": "import SwiftUI\n\n@main\nstruct NotesApp: App {\n    var body: some Scene {\n        WindowGroup { Text(\"Notes\") }\n    }\n}\n",
    },
    "work/data-pipeline": {
        "README.md": "# data-pipeline\n\nNightly event jobs: Python and Parquet.\n",
        "jobs/backfill.py": "def backfill(month: str) -> int:\n    \"\"\"Reloads one month of events. Returns the row count.\"\"\"\n    return 0\n",
    },
}


def write(path, text, age):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.utime(path, (now - age, now - age))


def lines(records):
    return "".join(json.dumps(r, separators=(",", ":")) + "\n" for r in records)


def iso(age):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(now - age))


def slug(cwd):
    return cwd.replace("/", "-").replace(".", "-")


def claude(cwd, title, prompt, age):
    if cache and title in REAL:
        return real_claude(cwd, title, age)
    sid = str(uuid.uuid4())
    base = {"cwd": cwd, "sessionId": sid, "version": "2.1.0", "entrypoint": "cli", "timestamp": iso(age)}
    records = [
        {**base, "type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": prompt}},
        {**base, "type": "assistant", "uuid": str(uuid.uuid4()),
         "message": {"role": "assistant", "content": [{"type": "text", "text": "Done. Summary of the change follows."}]}},
        {"type": "ai-title", "aiTitle": title, "sessionId": sid},
    ]
    write(f"{home}/.claude/projects/{slug(cwd)}/{sid}.jsonl", lines(records), age)


def real_claude(cwd, title, age):
    """A real conversation, asked once and reused from the cache."""
    key = hashlib.sha256(f"{cwd}\n{REAL[title]}".encode()).hexdigest()[:16]
    found = [f for f in os.listdir(cache) if f.startswith(key + ".")] if os.path.isdir(cache) else []
    if found:
        sid = found[0].split(".")[1]
        with open(f"{cache}/{found[0]}") as f:
            text = f.read()
    else:
        sid = str(uuid.uuid4())
        print(f"asking Claude: {title}")
        subprocess.run(["claude", "-p", REAL[title], "--session-id", sid], cwd=cwd, check=True,
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       env={**os.environ, "HOME": home})
        with open(f"{home}/.claude/projects/{slug(cwd)}/{sid}.jsonl") as f:
            # Listed as a chat someone typed, not as an automated run.
            text = f.read().replace('"entrypoint":"sdk-cli"', '"entrypoint":"cli"')
        os.makedirs(cache, exist_ok=True)
        with open(f"{cache}/{key}.{sid}.jsonl", "w") as f:
            f.write(text)
    text += lines([{"type": "ai-title", "aiTitle": title, "sessionId": sid}])
    write(f"{home}/.claude/projects/{slug(cwd)}/{sid}.jsonl", text, age)


codex_index = []


def codex(cwd, title, prompt, age):
    sid = str(uuid.uuid4())
    t = time.gmtime(now - age)
    stamp = time.strftime("%Y-%m-%dT%H-%M-%S", t)
    records = [
        {"timestamp": iso(age), "type": "session_meta",
         "payload": {"id": sid, "cwd": cwd, "source": "cli", "cli_version": "0.150.0", "timestamp": iso(age)}},
        {"timestamp": iso(age), "type": "event_msg", "payload": {"type": "user_message", "message": prompt}},
        {"timestamp": iso(age), "type": "response_item",
         "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Done."}]}},
    ]
    write(f"{home}/.codex/sessions/{time.strftime('%Y/%m/%d', t)}/rollout-{stamp}-{sid}.jsonl", lines(records), age)
    codex_index.append({"id": sid, "thread_name": title, "updated_at": iso(age)})


def gemini(cwd, title, prompt, age):
    sid = str(uuid.uuid4())
    name = os.path.basename(cwd)
    project = f"{home}/.gemini/tmp/{name}"
    write(f"{project}/.project_root", cwd + "\n", age)
    stamp = time.strftime("%Y-%m-%dT%H-%M", time.gmtime(now - age))
    records = [
        {"sessionId": sid, "projectHash": hashlib.sha256(cwd.encode()).hexdigest(),
         "startTime": iso(age), "lastUpdated": iso(age), "kind": "main"},
        {"id": str(uuid.uuid4()), "type": "user", "timestamp": iso(age), "content": [{"text": prompt}]},
        {"id": str(uuid.uuid4()), "type": "gemini", "timestamp": iso(age), "content": "Here is how it works."},
        {"$set": {"lastUpdated": iso(age), "summary": title}},
    ]
    write(f"{project}/chats/session-{stamp}-{sid[:8]}.jsonl", lines(records), age)


if os.path.exists(home):
    shutil.rmtree(home)
os.makedirs(home, mode=0o700)

for folder, files in PROJECTS.items():
    for name, text in files.items():
        write(f"{home}/{folder}/{name}", text, 30 * DAY)

# Claude Code starts at its prompt: no first-run setup, no "trust this
# folder?" question. The login is not here; see record.sh.
claude_config = {
    "hasCompletedOnboarding": True,
    # A chat started with --dangerously-skip-permissions opens at its
    # prompt, not at the warning that asks to accept that mode.
    "bypassPermissionsModeAccepted": True,
    "theme": "dark",
    "projects": {f"{home}/{folder}": {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}
                 for folder in PROJECTS},
}
write(f"{home}/.claude.json", json.dumps(claude_config, indent=2) + "\n", 0)
write(f"{home}/.claude/settings.json", json.dumps({"skipDangerousModePermissionPrompt": True}, indent=2) + "\n", 0)

for folder, cli, title, prompt, age in SESSIONS:
    {"claude": claude, "codex": codex, "gemini": gemini}[cli](f"{home}/{folder}", title, prompt, age)

write(f"{home}/.codex/session_index.jsonl", lines(codex_index), 0)
# A quiet shell: no personal prompt, aliases, or history in the recording.
# Proxica starts shells through login(1), which sets HOME back to the real
# home. ZDOTDIR survives it, so zsh reads these files, and .zshenv restores
# HOME and puts the demo's CLIs ahead of any others.
zshenv = """export HOME="$ZDOTDIR"
# login(1) also starts new tabs in the real home folder.
[[ "$PWD" == "$HOME"* ]] || cd "$HOME"
[[ -n "$PROXICA_DEMO_BIN" ]] && path=("$PROXICA_DEMO_BIN" $path)
"""
write(f"{home}/.zshenv", zshenv, 0)
# /etc/zprofile rebuilds PATH for login shells, after .zshenv.
write(f"{home}/.zprofile", '[[ -n "$PROXICA_DEMO_BIN" ]] && path=("$PROXICA_DEMO_BIN" $path)\n', 0)
write(f"{home}/.zshrc", "PROMPT='%F{cyan}%1~%f %# '\nunsetopt beep\n# Hide login(1)'s \"Last login\" line.\nprint -n '\\e[2J\\e[3J\\e[H'\n", 0)
write(f"{home}/.hushlogin", "", 0)
# Window state is kept, for the quit and reopen scene; record.sh makes the
# first launch skip what the last run left.
write(f"{home}/Library/Application Support/Proxica/config", "window-position-x = 100\nwindow-position-y = 80\n", 0)
write(f"{home}/.proxica-demo-home", "Generated by scripts/demo/make_home.py. Safe to delete.\n", 0)
print(f"{len(SESSIONS)} sessions in {home}")
