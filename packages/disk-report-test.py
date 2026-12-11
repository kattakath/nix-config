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

# sim_runtimes: a tie at the top is broken by the build the SDK chooses (`simctl runtime
# match list`); when that list is unavailable the tie keeps both.
RT_LIST = ('{"A":{"identifier":"A","path":"/S/a.asset/AssetData","platformIdentifier":"p","build":"1A",'
           '"version":"27.2","deletable":true},"B":{"identifier":"B","path":"/S/b.asset/AssetData",'
           '"platformIdentifier":"p","build":"1B","version":"27.2","deletable":true}}')
RT_MATCH = '{"sdk27.2":{"chosenRuntimeBuild":"1A","defaultBuild":"1B","platform":"q"}}'


def sim_stub(match):
    def f(cmd, timeout):
        if cmd[1:4] == ["simctl", "runtime", "match"]:
            return (match, None) if match else ("", "xcrun: exit 1")
        return RT_LIST, None
    return f


m.run = sim_stub(None)
rt = m.sim_runtimes()["runtimes"]
check(rt["a.asset"]["newest"] and rt["b.asset"]["newest"], "gap 3: tie at the top, no match list: both newest")
m.run = sim_stub(RT_MATCH)
rt = m.sim_runtimes()["runtimes"]
check(rt["a.asset"]["newest"] and not rt["b.asset"]["newest"],
      "gap 3: tie broken by the SDK's chosenRuntimeBuild (not defaultBuild)")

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
XCRUN_OK = (["simctl", "runtime", "list"], ["simctl", "runtime", "match", "list"], ["simctl", "list", "devices"])
check(all(any(c[1:1 + len(p)] == p for p in XCRUN_OK) for c in calls if c[0] == "/usr/bin/xcrun"),
      "xcrun: only `simctl runtime list`, `simctl runtime match list`, `simctl list devices`")
check(all(c[1:3] == ["--gc", "--print-dead"] for c in calls if c[0] == "nix-store"), "nix-store: only the dry run")
emitted = [it["cleaner"] for it in rep["items"] if it.get("cleaner")]
check(emitted and not any(e in " ".join(c) for e in emitted for c in calls), "no emitted cleaner appears in any argv")

# ---- 6: accuracy (the rule-gap fixes) ---------------------------------------------------
print("accuracy")
G = 1024 ** 3  # section 5 used 2 GiB units


def tree(rows, total):
    """dua's `aggregate` shape for a single root: (bytes, depth, name) rows + the total."""
    return "\n".join([f"{b} b {'  ' * d}{n}" for b, d, n in rows] + [f"{total} b total"])


def build_with(home, plain, dedup=None, extra=None, args=None):
    """build() over one fake $HOME root; `extra(cmd)` answers the non-dua probes."""
    seen = []

    def f(cmd, timeout):
        seen.append(list(cmd))
        if cmd[0] == m.DUA:
            return (dedup if dedup and "--deduplicate-apfs-clones" in cmd else plain), None
        if extra:
            got = extra(cmd)
            if got is not None:
                return got
        if cmd[:2] == ["docker", "info"]:
            return "colima\n", None
        return "", f"{cmd[0]}: stubbed"
    m.run = f
    m.HOME = home
    m.ROOTS = [home]
    m.CLOUD_ROOTS = []
    a = types.SimpleNamespace(deep=False, min_gib=1.0, redact=False)
    if args:
        a.__dict__.update(args)
    return m.build(a), seen


def by_path(rep):
    return {it["path"]: it for it in rep["items"]}


# gap 1: RECLAIM excludes bytes that are APFS clones counted elsewhere, residuals included
home = tempfile.mkdtemp()
os.makedirs(os.path.join(home, "Library/Caches/app one"))
os.makedirs(os.path.join(home, ".cache/a"))
P = tree([(2 * G, 0, ".cache"), (2 * G, 1, "a"), (4 * G, 0, "Library"), (4 * G, 1, "Caches"),
          (2 * G, 2, "app one")], 6 * G)
D = tree([(G // 2, 0, ".cache"), (G // 2, 1, "a"), (G, 0, "Library"), (G, 1, "Caches"),
          (G // 2, 2, "app one")], G + G // 2)
rep, _ = build_with(home, P, D)
it = by_path(rep)
check(it["~/.cache/a"]["reclaim"] == G // 2, "gap 1: reclaim = size - clones_elsewhere")
res = [x for x in rep["items"] if x["path"] == "~/Library/Caches" and x.get("residual")]
check(len(res) == 1 and res[0].get("clones_elsewhere") == G + G // 2 and res[0]["reclaim"] == G // 2,
      "gap 1: a residual row nets out its own clone share too")

# gap 2: Nix dead-path bytes count an inode only when no live path still links it
store = tempfile.mkdtemp()
for d in ("dead-a", "dead-b", "live-c", ".links"):
    os.makedirs(os.path.join(store, d))


def blob(path, n):
    with open(path, "wb") as fh:
        fh.write(b"x" * n)


blob(f"{store}/dead-a/only", 64 * 1024)         # dead + .links: freed
os.link(f"{store}/dead-a/only", f"{store}/.links/h1")
blob(f"{store}/dead-a/shared-live", 128 * 1024)  # also in a live path: NOT freed
os.link(f"{store}/dead-a/shared-live", f"{store}/live-c/f")
os.link(f"{store}/dead-a/shared-live", f"{store}/.links/h2")
blob(f"{store}/dead-a/shared-dead", 256 * 1024)  # in two dead paths: freed ONCE
os.link(f"{store}/dead-a/shared-dead", f"{store}/dead-b/f")
os.link(f"{store}/dead-a/shared-dead", f"{store}/.links/h3")
blocks = {n: os.lstat(f"{store}/dead-a/{n}").st_blocks * 512 for n in ("only", "shared-live", "shared-dead")}
dirs = sum(os.lstat(f"{store}/{d}").st_blocks * 512 for d in ("dead-a", "dead-b"))
m.STORE = store
m.run = lambda cmd, timeout: (f"{store}/dead-a\n{store}/dead-b\n", None)
nd = m.nix_dead()
check(nd["paths"] == 2 and nd["bytes"] == blocks["only"] + blocks["shared-dead"] + dirs,
      f"gap 2: hard-link aware dead bytes ({nd.get('bytes')} == only + shared-dead once + dirs)")
check(nd.get("shared_with_live") == blocks["shared-live"], "gap 2: bytes still linked from a live path are reported apart")
m.STORE = "/nix/store"

# gap 13: an operator keep list (env var AND ~/.config/disk-report/rules.toml) is never offered
home = tempfile.mkdtemp()
cfg = tempfile.mkdtemp()
for d in ("w/site/backups", "w/other/backups", "Library/Caches/tool/client"):
    os.makedirs(os.path.join(home, d))
os.makedirs(os.path.join(cfg, "disk-report"))
with open(os.path.join(cfg, "disk-report", "rules.toml"), "w") as fh:
    fh.write(f'keep = ["{home}/w/other"]\n')
P = tree([(6 * G, 0, "w"), (2 * G, 1, "site"), (2 * G, 2, "backups"), (2 * G, 1, "other"), (2 * G, 2, "backups"),
          (3 * G, 0, "Library"), (3 * G, 1, "Caches"), (3 * G, 2, "tool"), (G // 2, 3, "client")], 9 * G)
saved = {k: os.environ.get(k) for k in ("DISK_REPORT_KEEP_PATHS", "XDG_CONFIG_HOME")}
rep, _ = build_with(home, P)
check(by_path(rep)["~/w/site/backups"]["cleaner"], "gap 13: without a keep list, a backup dir gets a cleaner")
os.environ["DISK_REPORT_KEEP_PATHS"] = f"{home}/w/site:{home}/Library/Caches/tool/client"
os.environ["XDG_CONFIG_HOME"] = cfg
rep, _ = build_with(home, P)
for k, v in saved.items():
    os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)
it = by_path(rep)
offered =[x["path"] for x in rep["items"] if x.get("cleaner") and x["reclaim"]
           and (x["path"].startswith("~/w/") or x["path"].startswith("~/Library/Caches/tool"))]
check(not offered, f"gap 13: nothing under a kept path is offered ({offered})")
check(it.get("~/w/site", {}).get("risk") == "keep", "gap 13: the env-var path is keep")
check(it.get("~/w/other", {}).get("risk") == "keep", "gap 13: the rules.toml path is keep")
check(it.get("~/Library/Caches/tool/client", {}).get("risk") == "keep",
      "gap 13: a sub-threshold kept path inside a trash-able cache gets its own keep row")

# gap 9: a sub-threshold child with its own rule keeps its class instead of the residual's
home = tempfile.mkdtemp()
for d in (".local/state/nixos", ".local/state/other", ".gradle/caches"):
    os.makedirs(os.path.join(home, d))
P = tree([(3 * G, 0, ".local"), (3 * G, 1, "state"), (G // 2, 2, "nixos"), (G // 4, 2, "other"),
          (2 * G, 0, ".gradle"), (G // 2, 1, "caches")], 5 * G)
rep, _ = build_with(home, P)
it = by_path(rep)
check(it.get("~/.local/state/nixos", {}).get("risk") == "keep" and it["~/.local/state/nixos"].get("below_min"),
      "gap 9: a sub-threshold keep dir is not absorbed into an ask residual")
check(it.get("~/.gradle/caches", {}).get("category") == "cache", "gap 9: a sub-threshold cache keeps its class")
check(sum(x["size"] for x in rep["items"]) == 5 * G, "gap 9: the rows still add up to the walk")

print(f"disk-report-cleaners: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)
