"""checks.<system>.disk-report-cleaners: the `cleaner` data is complete and never runs.

Usage: python3 -I disk-report-test.py <built disk-report bin>

Imports the BUILT script (so @dua@ / @rules@ / the retention values are the real ones)
and asserts:
  1. every rule in the shipped rules file is valid, and every non-keep rule has exactly
     one of `cleaner` / `cleaner_null`; keep rules carry neither a cleaner nor a probe;
  2. cleaners use only the {path} / {id} placeholders, never `rm`, `-a`, `--volumes`;
  3. attach_cleaner: keep, residual and unclassified items get null with a reason; a
     path with spaces is shell-quoted; a Docker rule for an engine that is not running,
     and the newest simulator runtime (ties included), get null;
  4. --redact scrubs a hidden path out of a cleaner string;
  5. a whole build() with `run` stubbed: every argv the tool hands a subprocess is on a
     read-only allowlist, so no cleaner string ever reaches one.
"""
import importlib.machinery
import importlib.util
import os
import re
import shlex
import sys
import tempfile
import tomllib
import types

fails = []
quiet_ok = [0]


def check(cond, what, quiet=False):
    """Prints a failure always, a pass unless `quiet` (the per-rule checks just count)."""
    if cond and quiet:
        quiet_ok[0] += 1
        return
    print(("  ok    " if cond else "  FAIL  ") + what)
    if not cond:
        fails.append(what)


loader = importlib.machinery.SourceFileLoader("disk_report", sys.argv[1])
spec = importlib.util.spec_from_loader("disk_report", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

# ---- 1 + 2: the rules file ------------------------------------------------------------
print("rules file")
raw = tomllib.loads(open(m.RULES_FILE, "rb").read().decode())["rule"]
rules = m.shipped_rules()
check(len(rules) == len(raw), f"all {len(raw)} rules load (none dropped as invalid)")
check("@" not in open(m.RULES_FILE).read().split("\n[[rule]]", 1)[1],
      "build-time placeholders are filled (no @ left in any rule)")
for r in rules:
    g, has_c, has_n = r["glob"], "cleaner" in r, "cleaner_null" in r
    if r["risk"] == "keep":
        check(not has_c and "probe" not in r and "engine" not in r, f"keep {g}: no cleaner", True)
        continue
    check(has_c != has_n, f"{r['risk']} {g}: exactly one of cleaner / cleaner_null", True)
    if has_n:
        check(bool(r["cleaner_null"].strip()), f"{g}: the null reason is not empty", True)
    if has_c:
        c = r["cleaner"]
        # Each &&-joined command's own words: `rm` as the command (bare or under sudo) is
        # banned; `bun pm cache rm` is bun's subcommand, not an unlink.
        cmds = [shlex.split(part) for part in c.split("&&")]
        heads = [w[1] if w[:1] == ["sudo"] and len(w) > 1 else w[0] for w in cmds if w]
        flags = [x for w in cmds for x in w]
        check(all(p in ("{path}", "{id}") for p in re.findall(r"\{[^}]*\}", c)),
              f"{g}: placeholders are {{path}} / {{id}} only", True)
        check("rm" not in heads and "rmdir" not in heads and "-a" not in flags and "--volumes" not in flags,
              f"{g}: never rm/rmdir, never -a or --volumes", True)
        check(("{id}" in c) == (r.get("probe") == "simruntime"), f"{g}: {{id}} iff the simruntime probe", True)
print(f"  ok    {quiet_ok[0]} per-rule assertions over {len(rules)} rules")
by_cat = {}
for r in rules:
    if r["risk"] != "keep":
        by_cat.setdefault(r["category"], []).append(r)
check(all(any("cleaner" in r or "cleaner_null" in r for r in rs) for rs in by_cat.values()),
      f"every non-keep category ({len(by_cat)}) has a cleaner or a null reason")
nix = [r for r in rules if r["glob"] == "/nix/store"]
check(len(nix) == 1 and nix[0]["cleaner"].startswith("nh clean all --keep "), "Nix store: the fleet's nh command")

# ---- 3: attach_cleaner ----------------------------------------------------------------
print("attach_cleaner")


def item(path, risk="safe", spec=None, **kw):
    return dict(path=path, size=1, category="cache", risk=risk, note="n", rule="r", spec=spec, **kw)


def attach(it, ctx=None):
    m.attach_cleaner(it, ctx or {"engine": None, "sims": {"runtimes": {}}})
    return it


it = attach(item("/x", risk="keep", spec={"cleaner": "trash {path}"}))
check(it["cleaner"] is None and it["cleaner_null"].startswith("keep"), "keep: null even when the rule names one")
check("spec" not in it, "the internal spec never reaches the report")
it = attach(item("/x", spec={"cleaner": "trash {path}"}, residual=True))
check(it["cleaner"] is None and "residual" in it["cleaner_null"], "residual: null (no single target)")
it = attach(item("/x", spec=None))
check(it["cleaner"] is None and it["cleaner_null"], "unclassified: null with a reason")
it = attach(item("/U/a b/Application Support/c", risk="ask", spec={"cleaner": "trash {path}"}))
check(it["cleaner"] == "trash '/U/a b/Application Support/c'", "a path with spaces is quoted")
check(it["needs_individual_approval"] is True, "ask: needs_individual_approval")
dk = {"cleaner": "docker system prune -f", "engine": "docker-desktop"}
it = attach(item("/d", risk="ask", spec=dk), {"engine": "colima", "sims": {}})
check(it["cleaner"] is None and "colima" in it["cleaner_null"], "Docker rule for an engine not running: null")
it = attach(item("/d", risk="ask", spec=dk), {"engine": "docker-desktop", "sims": {}})
check(it["cleaner"] == "docker system prune -f", "Docker rule for the running engine: its cleaner")
sim = {"cleaner": "/usr/bin/xcrun simctl runtime delete {id}", "probe": "simruntime"}
rows = {"a.asset": {"id": "ID-A", "version": "27.2", "newest": True, "deletable": True},
        "b.asset": {"id": "ID-B", "version": "26.0", "newest": False, "deletable": True}}
ctx = {"engine": None, "sims": {"runtimes": rows}}
check(attach(item("/S/a.asset", "ask", sim), ctx)["cleaner"] is None, "newest runtime: null")
check(attach(item("/S/b.asset", "ask", sim), ctx)["cleaner"] == "/usr/bin/xcrun simctl runtime delete ID-B",
      "older runtime: its id")
check(attach(item("/S/c.asset", "ask", sim), ctx)["cleaner"] is None, "runtime simctl does not list: null")
check(attach(item("/S/b.asset", "ask", sim), {"sims": {"error": "x"}})["cleaner"] is None, "simctl failed: null")

# sim_runtimes: a tie at the top keeps both
m.run = lambda cmd, timeout: ('{"A":{"identifier":"A","path":"/S/a.asset/AssetData","platformIdentifier":"p",'
                              '"version":"27.2","deletable":true},"B":{"identifier":"B","path":"/S/b.asset/AssetData",'
                              '"platformIdentifier":"p","version":"27.2","deletable":true}}', None)
rt = m.sim_runtimes()["runtimes"]
check(rt["a.asset"]["newest"] and rt["b.asset"]["newest"], "two runtimes at the same top version: both newest")

# ---- 4: redact ------------------------------------------------------------------------
print("redact")
hidden = m.HOME + "/Documents/Old Backup"
rep = {"items": [{"path": hidden, "category": "user data", "rule": "x", "note": "n",
                  "cleaner": "trash " + shlex.quote(hidden)}], "cloud": []}
m.redact(rep, [], set())
check("Old Backup" not in rep["items"][0]["cleaner"] and "Documents" not in rep["items"][0]["cleaner"],
      "a hidden path is scrubbed out of its cleaner")

# ---- 5: build() never hands a cleaner to a subprocess -----------------------------------
print("build() argv allowlist")
calls = []
home = tempfile.mkdtemp()
for d in ("Downloads", ".cache/uv", "Library/Caches/app one"):
    os.makedirs(os.path.join(home, d))
G = 2 * 1024 ** 3
TREE = "\n".join([
    # dua's shape: "<bytes> b <2 spaces per level><name>", then the total line
    f"{G} b Downloads", f"{G} b .cache", f"{G} b   uv", f"{G} b Library",
    f"{G} b   Caches", f"{G} b     app one", f"{3 * G} b total",
])


def stub(cmd, timeout):
    calls.append(list(cmd))
    if cmd[0] == m.DUA:
        return TREE, None
    if cmd[:2] == ["docker", "info"]:
        return "colima\n", None
    return "", f"{cmd[0]}: stubbed"


m.run = stub
m.HOME = home
m.ROOTS = [home]
m.CLOUD_ROOTS = []
rep = m.build(types.SimpleNamespace(deep=False, min_gib=1.0, redact=False))
cl = {it["path"]: it["cleaner"] for it in rep["items"]}
check(cl.get("~/Downloads") == "trash " + shlex.quote(home + "/Downloads"), "Downloads: trash <quoted abs path>")
check(cl.get("~/.cache/uv") == "uv cache prune", "uv: its native cleaner (rule order beats ~/.cache/*)")
check(cl.get("~/Library/Caches/app one") == "trash " + shlex.quote(home + "/Library/Caches/app one"),
      "app cache with a space: quoted")
ALLOWED = {m.DUA, "diskutil", "/usr/bin/osascript", "tmutil", "nix-store", "docker", "/usr/bin/xcrun"}
check(all(c[0] in ALLOWED for c in calls), f"every argv[0] is a read-only probe ({len(calls)} calls)")
check(all(c[1:3] in (["system", "df"], ["info", "--format"]) for c in calls if c[0] == "docker"),
      "docker: only `system df` and `info`")
check(all(c[1:4] == ["simctl", "runtime", "list"] for c in calls if c[0] == "/usr/bin/xcrun"),
      "xcrun: only `simctl runtime list`")
check(all(c[1:3] == ["--gc", "--print-dead"] for c in calls if c[0] == "nix-store"), "nix-store: only the dry run")
emitted = [it["cleaner"] for it in rep["items"] if it.get("cleaner")]
check(emitted and not any(e in " ".join(c) for e in emitted for c in calls), "no emitted cleaner appears in any argv")

print(f"disk-report-cleaners: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)
