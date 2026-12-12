"""checks.<system>.grok-managed-config: the sandbox installer validates, and installs safely.

Usage: python3 -I grok-sandbox-install-test.py <built grok-sandbox-install bin> <rendered sandbox.toml>

Drives the BUILT installer (the one home.activation.grokSandbox runs) with a stub `grok`, so no
case makes a model call. Each case is named; any failure exits 1.
  validate-rejects-unknown-key    a profile key Grok does not know (Grok would ignore the WHOLE file)
  validate-rejects-unparseable    not TOML
  validate-rejects-double-slash   a `//` in a deny entry (an empty segment: Grok refuses to start)
  validate-accepts-rendered-file  the file Nix rendered for this host
  install-new-runs-smoke          a new file is installed and smoke-tested once
  install-smoke-is-model-free     the smoke is `--sandbox NAME inspect --json`: no sign-in, no model
  install-unchanged-no-smoke      same bytes again: no smoke, even when offline
  install-smoke-fail-keeps-old    a failing smoke restores the previous file and exits non-zero
  install-invalid-keeps-old       an invalid candidate never reaches the target or the smoke
  smoke-no-user-layer-fails       inspect exits 0 but drops ~/.grok/config.toml's layer: restore, exit 1
  smoke-hook-load-error-fails     inspect exits 0 but reports hookLoadErrors: restore, exit 1
  smoke-unparseable-fails         inspect exits 0 with no JSON: restore, exit 1
  smoke-no-config-file-ok         no config.toml (a fresh Mac): no user layer is expected
The stub prints $STUB_JSON (a file) when set, else a healthy inspect naming the target's config.toml.
"""
import json
import os
import subprocess
import sys
import tempfile

installer, rendered = sys.argv[1], sys.argv[2]
fails = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        fails.append(what)


tmp = tempfile.mkdtemp()


def write(name, text):
    p = os.path.join(tmp, name)
    with open(p, "w") as f:
        f.write(text)
    return p


def run(*args, env=None):
    return subprocess.run([installer, *args], capture_output=True, text=True, env=env)


good = '[profiles.fleet-guard]\nextends = "devbox"\ndeny = ["/run/agenix", "~/.aws/sso/cache"]\n'

r = run("validate", write("unknown.toml", good + "bogus = true\n"))
check(r.returncode != 0 and "bogus" in r.stderr, "validate-rejects-unknown-key")

r = run("validate", write("unparseable.toml", "[profiles.fleet-guard\n"))
check(r.returncode != 0, "validate-rejects-unparseable")

r = run("validate", write("slash.toml", '[profiles.fleet-guard]\nextends = "devbox"\ndeny = ["//run/agenix"]\n'))
check(r.returncode != 0 and "//" in r.stderr, "validate-rejects-double-slash")

r = run("validate", rendered)
check(r.returncode == 0, "validate-accepts-rendered-file " + r.stderr.strip())

# A stub grok: counts its calls in a file, and exits with $STUB_EXIT (default 0).
calls = os.path.join(tmp, "calls")
target = os.path.join(tmp, "home", ".grok", "sandbox.toml")
user_cfg = os.path.join(os.path.dirname(target), "config.toml")
os.makedirs(os.path.dirname(target))
open(user_cfg, "w").close()
layers = lambda *user: {"layers": [{"role": "system-managed", "path": "/etc/grok/managed_config.toml"}]
                        + [{"role": "user", "path": p} for p in user]}
healthy = write("healthy.json", json.dumps({"configSources": layers(user_cfg), "hooks": []}))
stub = write(
    "grok",
    f"#!{sys.executable} -I\n"
    "import os, sys\n"
    f"open({calls!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
    f"sys.stdout.write(open(os.environ.get('STUB_JSON') or {healthy!r}).read())\n"
    "sys.exit(int(os.environ.get('STUB_EXIT', '0')))\n",
)
os.chmod(stub, 0o755)


def body(p):
    return open(p).read() if os.path.exists(p) else None


def ncalls():
    return len(open(calls).read().splitlines()) if os.path.exists(calls) else 0


cand1 = write("cand1.toml", good)
cand2 = write("cand2.toml", good.replace("/run/agenix", "/run/agenix.d"))
env_ok = dict(os.environ, STUB_EXIT="0")
env_fail = dict(os.environ, STUB_EXIT="1")
inst = lambda cand, env: run("install", "--grok", stub, "--profile", "fleet-guard", "--target", target, cand, env=env)

r = inst(cand1, env_ok)
check(
    r.returncode == 0 and body(target) == good and ncalls() == 1
    and "--sandbox fleet-guard" in (body(calls) or "") and not os.path.islink(target),
    f"install-new-runs-smoke (rc {r.returncode}, calls {ncalls()}) {r.stderr.strip()}",
)
# The smoke must work signed out and make no model call: under the requirements.toml profile
# pin, a smoke that needs sign-in locks a fresh Mac out of `grok login` (ADR-025 phase 3).
argv = (body(calls) or "").split()
check(
    argv[2:] == ["inspect", "--json"] and "-p" not in argv,
    f"install-smoke-is-model-free (smoke argv: {argv})",
)

r = inst(cand1, env_fail)
check(r.returncode == 0 and ncalls() == 1, f"install-unchanged-no-smoke (rc {r.returncode}, calls {ncalls()})")

r = inst(cand2, env_fail)
check(
    r.returncode != 0 and body(target) == good and ncalls() == 2,
    f"install-smoke-fail-keeps-old (rc {r.returncode}, calls {ncalls()})",
)

r = inst(write("bad.toml", good + "bogus = 1\n"), env_ok)
check(
    r.returncode != 0 and body(target) == good and ncalls() == 2,
    f"install-invalid-keeps-old (rc {r.returncode}, calls {ncalls()})",
)

# Inspect exits 0 even when the profile blinds Grok to its own config, trust or hooks (a `deny`
# on them, measured 2026-12-11): the smoke must read the JSON, not only the exit code.
for name, doc in [
    ("smoke-no-user-layer-fails", {"configSources": layers(), "hooks": []}),
    ("smoke-hook-load-error-fails", {"configSources": layers(user_cfg),
                                     "hookLoadErrors": ["failed to read hook file ~/.grok/hooks: Operation not permitted (os error 1)"]}),
    ("smoke-unparseable-fails", None),
]:
    n = ncalls()
    bad = write(name + ".json", json.dumps(doc) if doc else "not json\n")
    r = inst(cand2, dict(os.environ, STUB_EXIT="0", STUB_JSON=bad))
    check(
        r.returncode != 0 and body(target) == good and ncalls() == n + 1,
        f"{name} (rc {r.returncode}, calls {ncalls() - n}) {r.stderr.strip()[-160:]}",
    )

os.unlink(user_cfg)
r = inst(cand2, dict(os.environ, STUB_EXIT="0", STUB_JSON=write("nouser.json", json.dumps({"configSources": layers()}))))
check(r.returncode == 0 and body(target) == open(cand2).read(), f"smoke-no-config-file-ok (rc {r.returncode}) {r.stderr.strip()}")

tdir = os.path.dirname(target)
leftovers = [n for n in (os.listdir(tdir) if os.path.isdir(tdir) else []) if n != "sandbox.toml"]
check(not leftovers, f"no temp or backup files left beside the target: {leftovers}")

if fails:
    print(f"{len(fails)} failing case(s)", file=sys.stderr)
    sys.exit(1)
print("grok-sandbox-install: all cases pass")
