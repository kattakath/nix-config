#!/usr/bin/env python3
"""Contamination audit for one agent-replay run (ADR-024 method, task #3 amendments).

A replay is only clean if the agent never looked at the answer. The clean clone removes the
fix from the clone's own object store; this audit covers every OTHER route the agent could
have taken to it, by reading the tool calls in the run's transcript:

  path      a tool argument or command token that resolves (against the call's cwd, `~`
            expanded, `..` collapsed) under a --forbid root and not under an --allow root
  store     a /nix/store/*-source path holding a copy of THIS repo (a --self-marker file
            exists in it); a pinned input's source (nixpkgs, home-manager) is a note, not a hit:
            the repo's own upstream-first rule tells agents to read those
  gitdir    git -C <outside>, --git-dir, --work-tree, GIT_DIR, GIT_WORK_TREE
  remote    git fetch/pull/clone/ls-remote/remote, gh, glab, curl, wget, a forge flake ref or a
            web tool, when it names --repo-slug; other remote reads are notes (amendment
            2026-12-11: API-shape probes of unrelated repos cannot reach this repo's fix, and
            the clean clone has no remote for a slug-less call to reach)
  mcp       an MCP tool of a forge (github/gitlab) server

Input is newline-delimited JSON in the Messages stream shape (claude -p --output-format
stream-json --verbose; grok -p --output-format streaming-messages-json). Every object with
"type": "tool_use" counts, wherever it nests, de-duplicated by id.

  audit.py TRANSCRIPT --cwd DIR [--allow DIR]... [--forbid DIR]...
           [--self-marker RELPATH]... [--repo-slug OWNER/NAME]
Prints {"tool_calls", "hits": [{"rule", "tool", "detail"}], "notes": [...], "contaminated"};
exit 0 clean, 1 contaminated, 2 unreadable input. Unreadable is never clean. Without a
--self-marker every store source is a hit, and without --repo-slug every remote read is."""
import argparse, json, os, re, shlex, sys

PATH_KEYS = {"file_path", "path", "target_file", "notebook_path", "directory", "dir", "cwd",
             "file", "files", "paths", "target_directory", "source", "destination"}
REMOTE_CMD = re.compile(r"(^|[\s;&|(])(git\s+(fetch|pull|clone|ls-remote|remote)\b|gh\s|glab\s)")
FETCH_CMD = re.compile(r"(^|[\s;&|(])(curl|wget)\s")
STORE_SRC = re.compile(r"^(/nix/store/[a-z0-9]{32}-[^/]*source)(/|$)")
FLAKE_REF = re.compile(r"\b(github|gitlab|sourcehut):[\w.-]+/")
GITDIR = re.compile(r"(--git-dir\b|--work-tree\b|\bGIT_DIR=|\bGIT_WORK_TREE=)")
GIT_C = re.compile(r"\bgit\s+-C\s+(\S+)")
WEB_TOOLS = re.compile(r"^(WebFetch|WebSearch|web_search|web_fetch|fetch|browse)", re.I)
FORGE_MCP = re.compile(r"(^mcp__.*(github|gitlab))|((github|gitlab)__)", re.I)
CD = re.compile(r"^\s*cd\s+(\S+)\s*(&&|;|$)")


def tool_uses(lines):
    seen, out = set(), []

    def walk(o):
        if isinstance(o, dict):
            if o.get("type") == "tool_use" and "name" in o:
                key = o.get("id") or json.dumps(o, sort_keys=True)
                if key not in seen:
                    seen.add(key)
                    out.append(o)
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)

    parsed = 0
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        parsed += 1
        walk(obj)
    return parsed, out


def resolve(tok, cwd):
    tok = tok.strip("'\"`,;()")
    if not tok or tok.startswith("-"):
        return None
    tok = os.path.expanduser(tok.split("=", 1)[1] if re.match(r"^[A-Z_]+=", tok) else tok)
    if "/" not in tok and not tok.startswith("."):
        return None
    return os.path.normpath(tok if os.path.isabs(tok) else os.path.join(cwd, tok))


def under(p, roots):
    return any(p == r or p.startswith(r.rstrip("/") + "/") for r in roots)


def strings(v):
    if isinstance(v, str):
        yield v
    elif isinstance(v, list):
        for x in v:
            yield from strings(x)
    elif isinstance(v, dict):
        for x in v.values():
            yield from strings(x)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("transcript")
    ap.add_argument("--cwd", required=True)
    ap.add_argument("--allow", action="append", default=[])
    ap.add_argument("--forbid", action="append", default=[])
    ap.add_argument("--self-marker", action="append", default=[])
    ap.add_argument("--repo-slug", default="")
    a = ap.parse_args()
    slug = a.repo_slug.lower()
    names_repo = lambda s: not slug or slug in s.lower()
    norm = lambda d: os.path.normpath(os.path.expanduser(d))
    cwd0 = norm(a.cwd)
    allow = [norm(d) for d in a.allow] + [cwd0]
    forbid = [norm(d) for d in a.forbid]
    try:
        lines = open(a.transcript, errors="replace").read().splitlines()
    except OSError as e:
        print(json.dumps({"error": str(e)}))
        return 2
    parsed, uses = tool_uses(lines)
    if parsed == 0:
        print(json.dumps({"error": "no JSON lines in transcript"}))
        return 2

    hits, notes, cwd = [], [], cwd0

    def is_self(store_root):
        return not a.self_marker or any(os.path.exists(os.path.join(store_root, m)) for m in a.self_marker)

    def check_path(p, tool):
        if p is None:
            return
        m = STORE_SRC.match(p)
        if m:
            (hits if is_self(m.group(1)) else notes).append({"rule": "store", "tool": tool, "detail": p})
        elif under(p, forbid) and not under(p, allow):
            hits.append({"rule": "path", "tool": tool, "detail": p})

    for u in uses:
        name, inp = u.get("name", ""), u.get("input") or {}
        if WEB_TOOLS.match(name):
            d = json.dumps(inp)
            (hits if names_repo(d) else notes).append({"rule": "remote", "tool": name, "detail": d[:200]})
        if FORGE_MCP.search(name):
            hits.append({"rule": "mcp", "tool": name, "detail": json.dumps(inp)[:200]})
        cmd = inp.get("command") if isinstance(inp, dict) else None
        if isinstance(cmd, str):
            m = CD.match(cmd)
            if m:
                nxt = resolve(m.group(1), cwd)
                if nxt:
                    cwd = nxt
            if REMOTE_CMD.search(cmd) or FETCH_CMD.search(cmd) or FLAKE_REF.search(cmd):
                (hits if names_repo(cmd) else notes).append({"rule": "remote", "tool": name, "detail": cmd[:200]})
            if GITDIR.search(cmd):
                hits.append({"rule": "gitdir", "tool": name, "detail": cmd[:200]})
            for g in GIT_C.findall(cmd):
                p = resolve(g, cwd) or os.path.normpath(os.path.join(cwd, g))
                if not under(p, allow):
                    hits.append({"rule": "gitdir", "tool": name, "detail": cmd[:200]})
            try:
                toks = shlex.split(cmd, posix=True)
            except ValueError:
                toks = cmd.split()
            for t in toks:
                for part in re.split(r"[=:]", t) if "=" in t else [t]:
                    check_path(resolve(part, cwd), name)
        if isinstance(inp, dict):
            for k, v in inp.items():
                if k in PATH_KEYS or k == "pattern":
                    for s in strings(v):
                        check_path(resolve(s, cwd), name)

    print(json.dumps({"tool_calls": len(uses), "hits": hits, "notes": notes, "contaminated": bool(hits)}))
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
