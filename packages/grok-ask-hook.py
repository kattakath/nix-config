"""grok-ask-hook <connector|paths> — Grok PreToolUse ask hooks (ADR-025 C3b/C3c).

Why: under permission_mode=always-approve, Grok's `[permission] ask` rules never prompt, but a
hook's `ask` does (10-hooks.md). These two hooks carry Claude's connector-verb and path asks
across as hook asks.

  connector  every call the matcher selected asks (the matcher holds the verbs).
  paths      ask when the call's file matches a glob of the rendered list: an Edit glob on an
             edit tool, a Read glob on a read tool (Claude's own split); else `{}`.

Payload keys measured on Grok 1.0.92 (2026-12-10): read_file names its file in `target_file`,
write/search_replace in `file_path`; `path` is the Cursor-preset spelling. `~` expands from the
account database, never $HOME (an env var is a switch whoever launches grok can flip).

Modes: observe logs the would-be decision to $XDG_STATE_HOME/grok-guard/ask.jsonl (tool name
and decision only, never the path) and prints `{}`, exit 0 whatever happens. enforce prints the
decision; a hook that cannot decide (unreadable stdin, missing or empty path list) exits 2 and
never prints `{}`. The seams GROK_ASK_MODE and GROK_ASK_PATHS are read only in a test build.
"""
import datetime, json, os, pwd, re, sys

MODE, PATHS, SEAMS = "@mode@", "@paths@", "@seams@" == "1"
if SEAMS:
    MODE = os.environ.get("GROK_ASK_MODE", MODE)
    PATHS = os.environ.get("GROK_ASK_PATHS", PATHS)

READ_TOOLS = {"read_file", "Read", "hashline_read"}
EDIT_TOOLS = {"search_replace", "write", "Write", "Edit", "MultiEdit", "hashline_edit",
              "StrReplace", "EditNotebook", "NotebookEdit"}
PATH_KEYS = ("file_path", "target_file", "path", "target_notebook", "notebook_path")


def log(hook, decision, tool):
    try:
        d = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local/state"), "grok-guard")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "ask.jsonl"), "a") as f:
            f.write(json.dumps({"ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                                "mode": MODE, "hook": hook, "decision": decision, "tool": tool}) + "\n")
    except OSError:
        pass


def ask(reason):
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "ask",
                                   "permissionDecisionReason": reason}}


def glob_re(glob, home):
    g = home + glob[1:] if glob.startswith("~/") else glob
    out, i = "", 0
    while i < len(g):
        if g.startswith("**", i):
            out, i = out + ".*", i + 2
        elif g[i] == "*":
            out, i = out + "[^/]*", i + 1
        elif g[i] == "?":
            out, i = out + "[^/]", i + 1
        else:
            out, i = out + re.escape(g[i]), i + 1
    return re.compile(out + r"\Z")


def decide(hook, ev):
    tool = ev.get("tool_name") or ev.get("toolName") or ""
    if hook == "connector":
        verb = tool.rsplit("__", 1)[-1]
        return tool, ask(f"{verb} is an outward or destructive connector action")
    if hook != "paths":
        raise ValueError(f"unknown hook mode {hook!r}")
    rules = json.load(open(PATHS))
    if not rules:
        raise ValueError("empty path list")
    ti = ev.get("tool_input") or ev.get("toolInput") or {}
    raw = next((ti[k] for k in PATH_KEYS if isinstance(ti.get(k), str) and ti[k]), None)
    if raw is None:
        return tool, {}
    home = pwd.getpwuid(os.getuid()).pw_dir
    p = home + raw[1:] if raw == "~" or raw.startswith("~/") else raw
    if not os.path.isabs(p):
        p = os.path.join(ev.get("cwd") or os.getcwd(), p)
    cands = {os.path.normpath(p), os.path.realpath(p)}
    kinds = {"Read"} if tool in READ_TOOLS else {"Edit"} if tool in EDIT_TOOLS else {"Read", "Edit"}
    for r in rules:
        if r["tool"] in kinds and any(glob_re(r["glob"], home).match(c) for c in cands):
            return tool, ask(f"{r['tool']}({r['glob']}) is an ask rule")
    return tool, {}


def main():
    hook = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        ev = json.load(sys.stdin)
        if not isinstance(ev, dict):
            raise ValueError("payload is not an object")
        tool, out = decide(hook, ev)
    except Exception as e:  # noqa: BLE001 — any failure must be loud in enforce, silent in observe
        if MODE == "observe":
            log(hook, "crash", "")
            print("{}")
            return 0
        print(f"grok-ask-hook {hook}: cannot decide ({e}); failing closed", file=sys.stderr)
        return 2
    decision = out.get("hookSpecificOutput", {}).get("permissionDecision", "none")
    log(hook, decision, tool)
    print(json.dumps(out) if MODE == "enforce" else "{}")
    return 0


sys.exit(main())
