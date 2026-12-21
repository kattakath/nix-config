"""grok-sandbox-install — validate and install Grok's ~/.grok/sandbox.toml (ADR-025 phase 2).

  grok-sandbox-install validate FILE
  grok-sandbox-install install --grok BIN --profile NAME --target PATH CANDIDATE
  grok-sandbox-install session --grok BIN --profile NAME   (the session smoke alone; P23)

Why validate: Grok treats an unknown profile key, or a file that does not parse, as an error
that makes it IGNORE THE WHOLE sandbox.toml (18-sandbox.md § Custom Profiles), so a typo would
silently drop every deny. The keys allowed are the documented profile fields; a `//` is refused
because Grok refuses an empty path segment in a deny entry and would not start.

Why install this way: the file must be a plain file (Grok reads it from ~/.grok), and the old one
must survive any failure. The candidate is validated, then swapped in by an atomic rename, then
`grok --sandbox NAME inspect --json` proves Grok applies it: inspect resolves and applies the
kernel profile (`ProfileApplied … enforced:true`) and exits 1 on an unknown or broken one,
signed out and with no model call (measured 2026-12-11, 1.0.92). It replaced `-p "echo ok"`
because /etc/grok/requirements.toml pins the profile (ADR-025 phase 3): a fresh Mac is not yet
signed in, a model smoke fails, the new file is removed, and with the pin naming a missing
profile even `grok login` refuses to start, a lock-out with no way back but a rollback.
Exit 0 is not enough: the JSON must still list ~/.grok/config.toml's user layer (when that
file exists) and no hookLoadErrors (`loads_own_files`).
Inspect passing is not enough either: Grok 1.0.116 refused EVERY session ("a config file did
not load, so whether the config names a sandbox … is not known") over one unreadable config
file, while inspect still passed. So `session_starts` then opens a real session, model-free:
`grok --sandbox NAME agent stdio`, JSON-RPC `initialize` + `session/new`, no prompt. Signed out,
Grok answers "Authentication required" (measured 1.0.92): that is a WARNING, never a failure,
for the lock-out reason above. Any other failure, or no reply in time, fails the smoke. The
empty session is removed with `grok sessions delete` (best effort).
A failing smoke renames the old file back and exits 1, which aborts activation. It still runs
ONLY when the bytes change, so a Grok version bump alone never reaches it: P23 in
scripts/grok-guard-smoke.sh runs the session smoke by itself. It runs from a fresh empty folder
so no project config joins in.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import tomllib
import urllib.parse

ALLOWED = {"extends", "restrict_network", "read_only", "read_write", "workspace_write", "deny"}
LISTS = {"read_only", "read_write", "deny"}
BOOLS = {"restrict_network", "workspace_write"}
SMOKE_TIMEOUT = 300
# The test suite shortens it; a real session/new answered in about a second (1.0.92).
SESSION_TIMEOUT = int(os.environ.get("GROK_SANDBOX_INSTALL_SESSION_TIMEOUT") or 120)
SIGNED_OUT = re.compile(r"authentication required|not signed in", re.I)


def problems(raw):
    """Every reason Grok would ignore or refuse this file; empty when it is fine."""
    try:
        doc = tomllib.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, tomllib.TOMLDecodeError) as e:
        return [f"does not parse as TOML: {e}"]
    out = [f"unknown top-level key {k!r} (only 'profiles')" for k in doc if k != "profiles"]
    profiles = doc.get("profiles")
    if not isinstance(profiles, dict) or not profiles:
        return out + ["no [profiles.<name>] table"]
    for name, prof in profiles.items():
        if not isinstance(prof, dict):
            out.append(f"profile {name!r} is not a table")
            continue
        for k, v in prof.items():
            if k not in ALLOWED:
                out.append(f"profile {name!r}: unknown key {k!r} (allowed: {', '.join(sorted(ALLOWED))})")
            elif k in LISTS and not (isinstance(v, list) and all(isinstance(x, str) and x for x in v)):
                out.append(f"profile {name!r}: {k} must be a list of non-empty strings")
            elif k in BOOLS and not isinstance(v, bool):
                out.append(f"profile {name!r}: {k} must be a boolean")
            elif k == "extends" and not isinstance(v, str):
                out.append(f"profile {name!r}: extends must be a string")
        for x in prof.get("deny", []) if isinstance(prof.get("deny"), list) else []:
            if isinstance(x, str) and "//" in x:
                out.append(f"profile {name!r}: deny entry {x!r} has a // (empty path segment)")
    return out


def die(msg):
    print(f"grok-sandbox-install: {msg}", file=sys.stderr)
    sys.exit(1)


def validate(path):
    errs = problems(open(path, "rb").read())
    if errs:
        die(f"{path} is not a valid Grok sandbox file:\n  " + "\n  ".join(errs))


def loads_own_files(stdout, user_config):
    """(ok, reason) from `inspect --json`: Grok must still read its own config and hooks.

    Inspect exits 0 even when the profile blinds Grok to them (a `deny` on config.toml drops
    the user layer; one on hooks/ fails hook loading with EPERM; measured 2026-12-11, 1.0.92).
    Trust is NOT judged: the smoke runs in a fresh, never-trusted folder, where
    `projectTrusted` is false either way.
    """
    try:
        doc = json.loads(stdout)
        layers = doc["configSources"]["layers"]
    except (ValueError, KeyError, TypeError) as e:
        return False, f"inspect --json printed no usable report ({e}): {stdout.strip()[-300:]}"
    if os.path.isfile(user_config):
        want = os.path.realpath(user_config)
        if not any(l.get("role") == "user" and os.path.realpath(l.get("path", "")) == want for l in layers):
            return False, f"inspect lists no user config layer for {user_config}: Grok cannot read it under this profile"
    errs = doc.get("hookLoadErrors") or []
    if errs:
        return False, "inspect reports hookLoadErrors:\n  " + "\n  ".join(map(str, errs))
    return True, ""


def session_starts(grok, profile, work, home):
    """('ok'|'warn'|'fail', detail): can Grok start a session under PROFILE? No model call.

    `agent stdio` speaks ACP (JSON-RPC lines): `initialize`, then `session/new` with the empty
    folder WORK as cwd and no MCP servers. Checked in this order: a config that "did not load"
    fails; a signed-out reply warns; any other error, no reply or the timeout fails.
    """
    cwd = os.path.realpath(work)
    try:
        p = subprocess.Popen(
            [grok, "--sandbox", profile, "agent", "stdio"], cwd=cwd, text=True, start_new_session=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
    except OSError as e:
        return "fail", f"could not start `grok agent stdio`: {e}"
    err = []
    threading.Thread(target=lambda: err.extend(p.stderr), daemon=True).start()
    expired = threading.Event()

    def signal_group(sig):
        try:
            os.killpg(p.pid, sig)
        except OSError:
            pass

    def expire():
        expired.set()
        signal_group(signal.SIGKILL)

    def reply_to(i):
        for line in p.stdout:
            try:
                m = json.loads(line)
            except ValueError:
                continue
            if isinstance(m, dict) and m.get("id") == i and ("result" in m or "error" in m):
                return m
        return None

    timer = threading.Timer(SESSION_TIMEOUT, expire)
    timer.start()
    reply, step = None, None
    try:
        for i, step, params in (
            (1, "initialize", {"protocolVersion": 1, "clientCapabilities": {}}),
            (2, "session/new", {"cwd": cwd, "mcpServers": []}),
        ):
            try:
                p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": step, "params": params}) + "\n")
                p.stdin.flush()
            except OSError:
                reply = None
                break
            reply = reply_to(i)
            if not reply or "error" in reply:
                break
    finally:
        timer.cancel()
        try:
            p.stdin.close()
        except OSError:
            pass
        # The whole group, then SIGKILL: `agent stdio` outlived a SIGTERM for 10 s (measured, 1.0.92).
        signal_group(signal.SIGTERM)
        try:
            p.wait(5)
        except subprocess.TimeoutExpired:
            signal_group(signal.SIGKILL)
            p.wait()

    tail = " | ".join("".join(err).strip().splitlines()[-3:])[-400:]
    sid = (reply or {}).get("result", {}).get("sessionId") if step == "session/new" else None
    # A signed-out session/new still leaves a session folder (measured 1.0.92): sweep every path.
    forget_sessions(grok, sid, cwd, home)
    if expired.is_set():
        return "fail", f"{step}: no reply in {SESSION_TIMEOUT}s, timed out. {tail}".strip()
    if sid:
        return "ok", f"session {sid} started"
    said = json.dumps(reply["error"]) if reply and "error" in reply else "no reply"
    detail = f"{step}: {said}" + (f"; stderr: {tail}" if tail else "")
    # The reply only: Grok also LOGS harmless "… did not load; skipping …" lines on stderr, and a
    # signed-out start carrying one must stay a warning. No reply at all fails below anyway.
    if "did not load" in said:
        return "fail", detail
    e = (reply or {}).get("error") or {}
    if SIGNED_OUT.search(f"{e.get('message', '')} {e.get('data', '')}"):
        return "warn", detail
    return "fail", detail


def forget_sessions(grok, sid, cwd, home):
    """Best effort: drop the smoke's sessions and their per-folder directory; never fails the smoke.

    Grok keys session folders by the URL-encoded cwd, and CWD is the smoke's own fresh folder, so
    every session under it is the smoke's. `grok sessions delete` leaves the emptied folder behind.
    """
    folder = os.path.join(home, "sessions", urllib.parse.quote(cwd, safe=""))
    try:
        ids = set(os.listdir(folder))
    except OSError:
        ids = set()
    for s in sorted(ids | ({sid} if sid else set())):
        try:
            r = subprocess.run([grok, "sessions", "delete", s], cwd=cwd, capture_output=True, text=True, timeout=30)
            if r.returncode != 0:
                print(f"grok-sandbox-install: note: `grok sessions delete {s}` exited {r.returncode}", file=sys.stderr)
        except (OSError, subprocess.TimeoutExpired) as e:
            print(f"grok-sandbox-install: note: could not delete smoke session {s}: {e}", file=sys.stderr)
    try:
        os.rmdir(folder)
    except OSError:
        pass


def install(grok, profile, target, candidate):
    new = open(candidate, "rb").read()
    errs = problems(new)
    if errs:
        die(f"rendered profile is invalid, {target} left as it was:\n  " + "\n  ".join(errs))
    old = None
    if os.path.isfile(target) and not os.path.islink(target):
        old = open(target, "rb").read()
    if old == new:
        return
    tdir = os.path.dirname(target)
    os.makedirs(tdir, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".sandbox.toml.", dir=tdir)
    with os.fdopen(fd, "wb") as f:
        f.write(new)
    os.chmod(tmp, 0o644)
    backup = None
    if os.path.lexists(target):
        fd, backup = tempfile.mkstemp(prefix=".sandbox.toml.prev.", dir=tdir)
        os.close(fd)
        os.replace(target, backup)
    os.replace(tmp, target)

    work = tempfile.mkdtemp(prefix="grok-sandbox-smoke.")
    try:
        r = subprocess.run(
            [grok, "--sandbox", profile, "inspect", "--json"],
            cwd=work, capture_output=True, text=True, timeout=SMOKE_TIMEOUT,
        )
        ok, detail = r.returncode == 0, (r.stderr or r.stdout).strip()[-800:]
        if ok:
            ok, detail = loads_own_files(r.stdout, os.path.join(tdir, "config.toml"))
        if ok:
            verdict, said = session_starts(grok, profile, work, tdir)
            if verdict == "warn":
                print(
                    f"grok-sandbox-install: warning: no session check (Grok is signed out; run `grok login`, "
                    f"then scripts/grok-guard-smoke.sh --probes P23): {said}",
                    file=sys.stderr,
                )
            ok, detail = verdict != "fail", said
    except (OSError, subprocess.TimeoutExpired) as e:
        ok, detail = False, str(e)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    if ok:
        if backup:
            os.unlink(backup)
        print(f"grok-sandbox-install: installed {target}; `grok --sandbox {profile}` applies it and starts a session")
        return
    if backup:
        os.replace(backup, target)
    else:
        os.unlink(target)
    die(
        f"the `grok --sandbox {profile}` smoke (inspect --json, then an agent stdio session) failed with "
        f"the new profile, so {target} was restored to its previous content and activation stops. "
        f"Grok said:\n  {detail or '(nothing)'}"
    )


def session(grok, profile):
    """The session smoke alone, for P23: prints `ok|warn|fail <detail>`; exit 0, 2 or 1."""
    home = os.environ.get("GROK_HOME") or os.path.expanduser("~/.grok")
    work = tempfile.mkdtemp(prefix="grok-session-smoke.")
    try:
        verdict, detail = session_starts(grok, profile, work, home)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(verdict, detail)
    sys.exit({"ok": 0, "warn": 2}.get(verdict, 1))


def main(argv):
    if len(argv) == 2 and argv[0] == "validate":
        validate(argv[1])
        return
    if argv and argv[0] == "install":
        opts, rest = {}, argv[1:]
        while len(rest) > 1 and rest[0] in ("--grok", "--profile", "--target"):
            opts[rest[0]], rest = rest[1], rest[2:]
        if len(rest) == 1 and len(opts) == 3:
            install(opts["--grok"], opts["--profile"], opts["--target"], rest[0])
            return
    if argv[:1] == ["session"] and len(argv) == 5 and argv[1] == "--grok" and argv[3] == "--profile":
        session(argv[2], argv[4])
    die(
        "usage: grok-sandbox-install validate FILE | install --grok BIN --profile NAME --target PATH CANDIDATE"
        " | session --grok BIN --profile NAME"
    )


main(sys.argv[1:])
