"""checks.<system>.disk-report-cleaners: the `cleaner` data is complete and never runs.

Usage: python3 -I disk-report-test.py <built disk-report bin>

Imports the BUILT script (so @dua@ / @rules@ / the retention values are the real ones)
and asserts:
  1. every rule in the shipped rules file is valid, and every non-keep rule has exactly
     one of `cleaner` / `cleaner_null`; keep rules carry neither a cleaner nor a probe;
  2. cleaners use only the {path} / {id} placeholders, never `rm`, `-a`, `--volumes`;
  3. attach_cleaner: keep, residual and unclassified items get null with a reason; a
     path with spaces is shell-quoted; a Docker rule for an engine that is not running,
     and the newest simulator runtime, get null; a version tie breaks on the SDK's
     chosen build, and stands (both kept) without it;
  4. --redact scrubs a hidden path out of a cleaner string;
  5. a whole build() with `run` stubbed: every argv the tool hands a subprocess is on a
     read-only allowlist, so no cleaner string ever reaches one;
  6. accuracy: RECLAIM nets out clones, Nix dead bytes are hard-link aware, a
     sub-threshold rule match keeps its class, the operator keep list covers descendants;
  7. rules and probes: the system roots, the added classes, per-job cleaners with an age
     floor, AVD/CoreSimulator RECLAIM, the Colima guest and stale-GC-root probes.
Each accuracy/rules assertion is named after its rule gap (gap N).
"""
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import sys
import tempfile
import time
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
ROOTS_DEFAULT = list(m.ROOTS)  # the shipped walk roots, before the build() tests replace them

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
ALLOWED = {m.DUA, "diskutil", "/usr/bin/osascript", "tmutil", "nix-store", "docker", "/usr/bin/xcrun",
           "colima", "nix"}


def colima_ok(c):
    """`colima ssh -- sudo -n du -sxk ...` or `colima ssh -- findmnt -no OPTIONS /`, nothing else."""
    return c[1:3] == ["ssh", "--"] and (c[3:7] == ["sudo", "-n", "du", "-sxk"] or c[3:5] == ["findmnt", "-no"])


check(all(c[0] in ALLOWED for c in calls), f"every argv[0] is a read-only probe ({len(calls)} calls)")
check(all(colima_ok(c) for c in calls if c[0] == "colima"), "colima: only `ssh -- du` / `ssh -- findmnt`")
check(all(c[1:3] == ["path-info", "--closure-size"] for c in calls if c[0] == "nix"), "nix: only `path-info`")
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
for d in (".local/state/nixos", ".local/state/other", ".gradle/caches", "Movies"):
    os.makedirs(os.path.join(home, d))
P = tree([(3 * G, 0, ".local"), (3 * G, 1, "state"), (G // 2, 2, "nixos"), (G // 4, 2, "other"),
          (2 * G, 0, ".gradle"), (G // 2, 1, "caches"), (G // 20, 0, "Movies")], 5 * G)
rep, _ = build_with(home, P)
it = by_path(rep)
check(it.get("~/.local/state/nixos", {}).get("risk") == "keep" and it["~/.local/state/nixos"].get("below_min"),
      "gap 9: a sub-threshold keep dir is not absorbed into an ask residual")
check(it.get("~/.gradle/caches", {}).get("category") == "cache", "gap 9: a sub-threshold cache keeps its class")
check(sum(x["size"] for x in rep["items"]) == 5 * G, "gap 9: the rows still add up to the walk")
check("~/Movies" not in it, "gap 9: a match under a tenth of --min-gib stays folded in (no noise rows)")

# ---- 7: rules and probes (the rest of the rule gaps) -------------------------------------
print("rules and probes")
m.HOME = "/H"
rules = m.load_rules()[0]


def cls(path):
    r = m.classify(path, rules)
    return r and (r["category"], r["risk"], bool(r["spec"].get("cleaner")))


# gap 4: system trees on the Data volume are walked and classified, never with a cleaner
SYS = ["/private/var/db", "/private/var/vm", "/private/var/log", "/private/var/protected", "/private/tmp",
       "/System/Volumes/Data/macOS Install Data"]
check(all(s in ROOTS_DEFAULT for s in SYS), "gap 4: the un-walked system trees are in ROOTS")
check(all((c := cls(s)) and c[1] in ("keep", "ask") and not c[2] for s in SYS),
      "gap 4: each new root has a keep/ask rule and no cleaner")
# gap 5: an app's code-sign clone under /private/var/folders
c = cls("/private/var/folders/ab/cd/X/com.vendor.app.code_sign_clone")
check(c == ("app", "ask", False), f"gap 5: a code-sign clone is app / ask / no cleaner ({c})")
check(cls("/private/var/folders/ab/cd/X") == ("app", "ask", False), "gap 5: the X clone folder too")
check(all(m.classify(p, rules)["spec"].get("reclaim") == "none" for p in
          ("/private/var/folders/ab/cd/X", "/private/var/folders/ab/cd/X/a.code_sign_clone")),
      "gap 5: code-sign clones reclaim 0 (dua's walk order may put the shared blocks on them)")
# gap 7: Docker prune rules say what they take with them
dk = [r for r in m.shipped_rules() if "docker system prune" in r.get("cleaner", "")]
check(dk and all(r["risk"] == "ask" and "stopped containers" in r["note"] for r in dk),
      "gap 7: every Docker prune rule is ask and names the stopped containers it removes")
# gap 10: classes the walk missed
WANT = {
    "/H/Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage": ("cache", "ask"),
    "/H/Library/Application Support/Claude/Cache.noindex": ("cache", "ask"),
    "/H/src/pkg/.build": ("build output", "safe"),
    "/H/src/site/.next": ("build output", "safe"),
    "/H/src/infra/.terraform/providers": ("cache", "safe"),
    "/H/Library/Application Support/Claude/vm_bundles": ("VM disk", "ask"),
    "/H/Library/Mail": ("user data", "keep"),
    "/H/.grok": ("user data", "keep"),
    "/H/.local/state/nix-config-gcp-foundation": ("user data", "keep"),
    "/H/.local/share/postgres-pgvector": ("user data", "keep"),
    "/H/.wp-env": ("app", "ask"),
    "/H/.claude/plans": ("user data", "ask"),
    "/H/.claude-work/plans": ("user data", "ask"),
    "/H/.claude/plugins/marketplaces/some-market": ("app", "ask"),
    "/H/.local/state/retired-runners": ("user data", "ask"),
}
bad = {p: cls(p) for p, w in WANT.items() if (cls(p) or ())[:2] != w}
check(not bad, f"gap 10: {len(WANT)} new classes ({bad})")
# gap 11: job dirs are offered one by one, and only when idle past the rule's age
check(cls("/H/.claude/jobs") == ("user data", "ask", False), "gap 11: the whole jobs tree has no cleaner")
jr = [r for r in m.shipped_rules() if r["glob"] == "~/.claude*/jobs/*"]
check(jr and jr[0].get("cleaner") and isinstance(jr[0].get("min_age_days"), int),
      "gap 11: ~/.claude*/jobs/* carries a cleaner and an integer min_age_days")
job = tempfile.mkdtemp()
os.makedirs(os.path.join(job, "deep/er"))
open(os.path.join(job, "deep/er/f"), "w").close()
js = {"cleaner": "trash {path}", "min_age_days": 7}
it = attach(item(job, "ask", dict(js)))
check(it["cleaner"] is None and "days" in it["cleaner_null"], "gap 11: a job dir touched today: null")
old = time.time() - 30 * 86400
for root, ds, fs in os.walk(job):
    for n in ds + fs:
        os.utime(os.path.join(root, n), (old, old))
os.utime(job, (old, old))
it = attach(item(job, "ask", dict(js)))
check(it["cleaner"] == "trash " + shlex.quote(job), "gap 11: a job dir idle 30 days: its cleaner")
# gap 12: the temp-folder note claims nothing unproven
vf = [r for r in m.shipped_rules() if r["glob"] == "/private/var/folders"][0]
check("unverified" in vf["cleaner_null"] and "a restart clears it" not in vf["cleaner_null"],
      "gap 12: /private/var/folders says the restart is unverified")

# gap 14 + 15 + 6 + 8 through build()
home = tempfile.mkdtemp()
for d in (".android/avd", "Library/Developer/CoreSimulator/Devices", ".colima"):
    os.makedirs(os.path.join(home, d))
P = tree([(8 * G, 0, ".android"), (8 * G, 1, "avd"), (5 * G, 0, "Library"), (5 * G, 1, "Developer"),
          (5 * G, 2, "CoreSimulator"), (5 * G, 3, "Devices"), (4 * G, 0, ".colima")], 17 * G)
DEV = {"devices": {"rt-old": [{"udid": "U1", "isAvailable": False, "dataPathSize": 3 * G,
                               "dataPath": home + "/Library/Developer/CoreSimulator/Devices/U1/data"}],
                   "rt-new": [{"udid": "U2", "isAvailable": True, "dataPathSize": G,
                               "dataPath": home + "/Library/Developer/CoreSimulator/Devices/U2/data"}]}}
roots_dir = tempfile.mkdtemp()
target_dir = tempfile.mkdtemp()
for name, age in (("stale", 40), ("fresh", 0)):
    t = os.path.join(target_dir, name)
    os.symlink(f"/nix/store/{name}-x", t)
    os.utime(t, (time.time() - age * 86400,) * 2, follow_symlinks=False)
    os.symlink(t, os.path.join(roots_dir, name))
os.symlink("/nix/var/nix/profiles/system-1-link", os.path.join(roots_dir, "profile"))
os.symlink(os.path.join(target_dir, "gone"), os.path.join(roots_dir, "dangling"))
m.GCROOTS_AUTO = roots_dir


def probes(cmd):
    if cmd[:4] == ["/usr/bin/xcrun", "simctl", "list", "devices"]:
        return json.dumps(DEV), None
    if cmd[:2] == ["colima", "ssh"] and "du" in cmd:
        return "12000000\t/var/folders\n36\t/tmp\n", None
    if cmd[:2] == ["colima", "ssh"] and "findmnt" in cmd:
        return "rw,relatime,discard\n", None
    if cmd[:3] == ["nix", "path-info", "--closure-size"]:
        return json.dumps({"/nix/store/stale-x": {"closureSize": 3 * G}}), None
    return None


rep, seen = build_with(home, P, extra=probes)
it = by_path(rep)
check(it["~/.android/avd"]["reclaim"] == 0 and "compaction" in it["~/.android/avd"]["note"],
      "gap 14: a stateful AVD reclaims 0, with a compaction note")
dv = it["~/Library/Developer/CoreSimulator/Devices"]
check(dv["reclaim"] == 3 * G and dv["cleaner"], "gap 15: CoreSimulator reclaim = the unavailable devices' data")
check(rep["colima"]["guest_temp"]["/var/folders"] == 12000000 * 1024 and rep["colima"]["root_discard"] is True,
      "gap 6: the Colima guest temp size and the root's discard state are reported")
check("guest" in it["~/.colima"]["note"], "gap 6: the Colima item's note points at the guest temp")
gr = rep["gcroots"]["roots"]
check([r["store_path"] for r in gr] == ["/nix/store/stale-x"] and gr[0]["closure_bytes"] == 3 * G,
      "gap 8: only the root past the retention window is listed (profiles, fresh and dangling ones are not)")
check(rep["summary"]["reclaim_by_risk"]["safe"] + rep["summary"]["reclaim_by_risk"]["ask"]
      == sum(x["reclaim"] for x in rep["items"] if x["risk"] != "keep"), "gap 8: stale roots stay out of reclaim totals")
rep_r, _ = build_with(home, P, extra=probes, args={"redact": True})
check(all(r["link"].startswith("<gcroot") for r in rep_r["gcroots"]["roots"]), "gap 8: --redact hides root links")
check(all(c[0] in ALLOWED for c in seen), f"probes: every argv[0] is a read-only probe ({len(seen)} calls)")
check(all(colima_ok(c) for c in seen if c[0] == "colima") and any(c[0] == "colima" for c in seen),
      "probes: colima ran, and only `ssh -- du` / `ssh -- findmnt`")
check(all(c[1:3] == ["path-info", "--closure-size"] for c in seen if c[0] == "nix") and any(c[0] == "nix" for c in seen),
      "probes: nix ran, and only `path-info --closure-size`")
m.GCROOTS_AUTO = "/nix/var/nix/gcroots/auto"

print(f"disk-report-cleaners: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)
