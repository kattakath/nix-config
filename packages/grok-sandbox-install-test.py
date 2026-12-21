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
  session-start-ok                after inspect, `agent stdio` gets initialize + session/new; the session is deleted
  session-did-not-load-fails      session/new says a config file did not load (1.0.116): restore, exit 1
  session-auth-warns              session/new says Authentication required (signed out): install, warn, exit 0
  session-auth-with-log-noise-warns  the same, with a logged "did not load" line on stderr: still a warning
  session-other-error-fails       any other session/new error: restore, exit 1
  session-timeout-fails           no reply within the timeout: kill it, restore, exit 1
The stub prints $STUB_JSON (a file) when set, else a healthy inspect naming the target's config.toml;
under `agent stdio` it answers per $STUB_SESSION (ok, noload, auth, other, hang).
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
# `agent stdio` speaks JSON-RPC on stdin; $STUB_SESSION picks the session/new reply. The error
# texts are Grok's own: 1.0.116's refusal (strings of the binary) and the signed-out reply
# (measured on 1.0.92 in a throwaway GROK_HOME).
stub = write(
    "grok",
    f"#!{sys.executable} -I\n"
    "import json, os, sys, time\n"
    f"open({calls!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
    "if sys.argv[-2:] == ['agent', 'stdio']:\n"
    "    mode = os.environ.get('STUB_SESSION', 'ok')\n"
    "    sys.stderr.write(os.environ.get('STUB_STDERR', ''))\n"
    "    sys.stderr.flush()\n"
    "    errs = {'noload': {'code': -32603, 'message': \"Couldn't start session: a config file did not load, so whether the config names a sandbox ([agent_host.sandbox]) is not known and nothing is started: mend the file\"},\n"
    "            'auth': {'code': -32000, 'message': 'Authentication required', 'data': 'no auth method id provided'},\n"
    "            'other': {'code': -32603, 'message': 'something else broke'}}\n"
    "    for line in sys.stdin:\n"
    "        m = json.loads(line)\n"
    f"        open({calls!r}, 'a').write('rpc ' + json.dumps(m) + '\\n')\n"
    "        if mode == 'hang':\n"
    "            time.sleep(600)\n"
    "        if m['method'] == 'initialize':\n"
    "            r = {'result': {'protocolVersion': 1}}\n"
    "        elif mode == 'ok':\n"
    "            r = {'result': {'sessionId': 's-stub'}}\n"
    "        else:\n"
    "            r = {'error': errs[mode]}\n"
    "        print(json.dumps({'jsonrpc': '2.0', 'id': m['id'], **r}), flush=True)\n"
    "    sys.exit(0)\n"
    "if 'sessions' in sys.argv:\n"
    "    sys.exit(0)\n"
    f"sys.stdout.write(open(os.environ.get('STUB_JSON') or {healthy!r}).read())\n"
    "sys.exit(int(os.environ.get('STUB_EXIT', '0')))\n",
)
os.chmod(stub, 0o755)


def body(p):
    return open(p).read() if os.path.exists(p) else None


def lines():
    return open(calls).read().splitlines() if os.path.exists(calls) else []


def ncalls():
    """Smoke runs, counted by their `inspect` call (one per smoke)."""
    return sum(1 for l in lines() if l.split()[2:] == ["inspect", "--json"])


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
argv = lines()[0].split() if lines() else []
check(
    argv[2:] == ["inspect", "--json"] and not any("-p" in l.split() for l in lines()),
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

# Session start (Grok 1.0.116 refused EVERY session over one unreadable config file while
# inspect still passed): after inspect, `agent stdio` must answer initialize + session/new.
open(user_cfg, "w").close()
seq = iter(range(100))


def session_case(mode, **extra):
    """Install a fresh candidate under STUB_SESSION=mode; returns (result, old body, new body, rpc+argv lines)."""
    old = body(target)
    new = good.replace("/run/agenix", f"/run/agenix-{next(seq)}")
    n = len(lines())
    r = inst(write(f"sess-{mode}.toml", new), dict(os.environ, STUB_EXIT="0", STUB_SESSION=mode, **extra))
    return r, old, new, lines()[n:]


r, old, new, got = session_case("ok")
agent = [l for l in got if l.split()[-2:] == ["agent", "stdio"]]
rpc = [json.loads(l[4:]) for l in got if l.startswith("rpc ")]
sess = [m["params"] for m in rpc if m.get("method") == "session/new"]
check(
    r.returncode == 0 and body(target) == new
    and agent and agent[0].split()[:2] == ["--sandbox", "fleet-guard"] and "-p" not in agent[0].split()
    and [m.get("method") for m in rpc] == ["initialize", "session/new"]
    and rpc[0]["params"].get("protocolVersion") == 1
    and sess and os.path.isabs(sess[0].get("cwd", "")) and sess[0].get("mcpServers") == []
    and any(l.split()[-3:] == ["sessions", "delete", "s-stub"] for l in got),
    f"session-start-ok (rc {r.returncode}, calls {got}) {r.stderr.strip()[-200:]}",
)

r, old, new, got = session_case("noload")
check(
    r.returncode != 0 and body(target) == old and "did not load" in r.stderr,
    f"session-did-not-load-fails (rc {r.returncode}) {r.stderr.strip()[-200:]}",
)

# A fresh Mac is signed out: aborting there would remove the profile the /etc pin names and
# lock `grok login` out (ADR-025 phase 3), so sign-in is a warning, never a failure.
r, old, new, got = session_case("auth")
check(
    r.returncode == 0 and body(target) == new and "warning" in r.stderr and "Authentication required" in r.stderr,
    f"session-auth-warns (rc {r.returncode}) {r.stderr.strip()[-200:]}",
)

# Grok LOGS harmless "did not load" lines too (strings of 1.0.92: "config.toml did not load;
# skipping …"); only the session/new reply may turn sign-in into a failure.
r, old, new, got = session_case("auth", STUB_STDERR="WARN config.toml did not load; skipping the local auto-GC opt-in\n")
check(
    r.returncode == 0 and body(target) == new and "warning" in r.stderr,
    f"session-auth-with-log-noise-warns (rc {r.returncode}) {r.stderr.strip()[-200:]}",
)

r, old, new, got = session_case("other")
check(
    r.returncode != 0 and body(target) == old and "something else broke" in r.stderr,
    f"session-other-error-fails (rc {r.returncode}) {r.stderr.strip()[-200:]}",
)

r, old, new, got = session_case("hang", GROK_SANDBOX_INSTALL_SESSION_TIMEOUT="3")
check(
    r.returncode != 0 and body(target) == old and "timed out" in r.stderr,
    f"session-timeout-fails (rc {r.returncode}) {r.stderr.strip()[-200:]}",
)

tdir = os.path.dirname(target)
leftovers = [n for n in (os.listdir(tdir) if os.path.isdir(tdir) else []) if n not in ("sandbox.toml", "config.toml")]
check(not leftovers, f"no temp or backup files left beside the target: {leftovers}")

if fails:
    print(f"{len(fails)} failing case(s)", file=sys.stderr)
    sys.exit(1)
print("grok-sandbox-install: all cases pass")
