"""grok-sandbox-install — validate and install Grok's ~/.grok/sandbox.toml (ADR-025 phase 2).

  grok-sandbox-install validate FILE
  grok-sandbox-install install --grok BIN --profile NAME --target PATH CANDIDATE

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
A failing smoke renames the old file back and exits 1, which aborts activation. It still runs
ONLY when the bytes change. It runs from a fresh empty folder so no project config joins in.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import tomllib

ALLOWED = {"extends", "restrict_network", "read_only", "read_write", "workspace_write", "deny"}
LISTS = {"read_only", "read_write", "deny"}
BOOLS = {"restrict_network", "workspace_write"}
SMOKE_TIMEOUT = 300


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
    except (OSError, subprocess.TimeoutExpired) as e:
        ok, detail = False, str(e)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    if ok:
        if backup:
            os.unlink(backup)
        print(f"grok-sandbox-install: installed {target}; `grok --sandbox {profile} inspect` applies it")
        return
    if backup:
        os.replace(backup, target)
    else:
        os.unlink(target)
    die(
        f"`grok --sandbox {profile} inspect --json` failed with the new profile, so {target} was "
        f"restored to its previous content and activation stops. Grok said:\n  {detail or '(nothing)'}"
    )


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
    die("usage: grok-sandbox-install validate FILE | install --grok BIN --profile NAME --target PATH CANDIDATE")


main(sys.argv[1:])
