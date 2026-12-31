"""Tests torrent-policy-render.py: the policy validator/renderer and the `run` entry.

Usage: python3 -I torrent-policy-render-test.py <torrent-policy-render.py>

Every refusal has a positive control (the valid policy renders), or a parser that rejects
everything would pass. `run` is driven with a fake qbit_manage on PATH and a stub qBittorrent
API on loopback.
"""

import contextlib
import importlib.util
import io
import json
import os
import stat
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

spec = importlib.util.spec_from_file_location("tpr", sys.argv[1])
tpr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tpr)

failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


POLICY = {
    "version": 1,
    "enabled": True,
    "shareLimits": [
        {"name": "default", "maxRatio": 2.0, "maxSeedingTimeMinutes": 20160, "minSeedingTimeMinutes": 1440},
        {"name": "fast", "maxRatio": 1.0, "maxSeedingTimeMinutes": 4320, "minSeedingTimeMinutes": 60},
    ],
    "orphanMinAgeMinutes": 180,
    "ranking": {"sort": "seeders", "maxSizeBytes": 10737418240},
}
TMP = tempfile.mkdtemp()
HOME = os.path.join(TMP, "home")
SAVE = os.path.join(HOME, "Downloads", "torrents")
os.makedirs(SAVE)
os.environ["HOME"] = HOME  # the save-path guard reads it


def write(name, obj):
    p = os.path.join(TMP, name)
    with open(p, "w") as f:
        json.dump(obj, f)
    return p


def run_render(policy_path, out=None):
    out = out or os.path.join(TMP, "out.yml")
    if os.path.exists(out):
        os.unlink(out)
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        rc = tpr.main(["--policy", policy_path, "--save-path", SAVE, "--webui-port", "8080", "--out", out])
    return rc, out, err.getvalue()


def rendered(policy):
    rc, out, _ = run_render(write("p.json", policy))
    assert rc == 0, rc
    with open(out) as f:
        return json.load(f)  # YAML 1.2 accepts JSON; the renderer emits JSON


# -- the valid policy renders (positive control for every refusal below) ----------------
cfg = rendered(POLICY)
check("valid policy renders (exit 0)", run_render(write("p.json", POLICY))[0] == 0)

# test_valid_policy_renders_share_limits_cleanup_default
sl = cfg["share_limits"]
check("share_limits has one group per policy entry", set(sl) == {"default", "fast"})
check("every group: cleanup True", all(g["cleanup"] is True for g in sl.values()))
check("no share_limit_action other than Default",
      all(g.get("share_limit_action", "Default") == "Default" for g in sl.values()))
check("limits map to qbit_manage keys",
      sl["default"]["max_ratio"] == 2.0 and sl["default"]["max_seeding_time"] == 20160
      and sl["default"]["min_seeding_time"] == 1440)
check("groups carry an explicit priority in list order",
      sl["default"]["priority"] == 1 and sl["fast"]["priority"] == 2)

# test_recyclebin_7_days
check("recyclebin == enabled, 7 days", cfg["recyclebin"] == {"enabled": True, "empty_after_x_days": 7})

# test_no_notifier_sections / test_no_commands_section
check("no apprise/notifiarr/webhooks", not ({"apprise", "notifiarr", "webhooks"} & set(cfg)))
check("no commands section (else --dry-run is ignored)", "commands" not in cfg)

# test_root_dir_from_save_path
check("directory.root_dir == --save-path", cfg["directory"]["root_dir"] == SAVE)
check("recycle_bin and orphaned_dir sit under the save path",
      cfg["directory"]["recycle_bin"].startswith(SAVE) and cfg["directory"]["orphaned_dir"].startswith(SAVE))
check("qbt host is loopback:port, empty credentials",
      cfg["qbt"] == {"host": "127.0.0.1:8080", "user": "", "pass": ""})

# test_orphaned_min_age_and_bin
check("orphaned.min_file_age_minutes == orphanMinAgeMinutes", cfg["orphaned"]["min_file_age_minutes"] == 180)
check("orphaned.empty_after_x_days == 7", cfg["orphaned"]["empty_after_x_days"] == 7)

# test_ranking_ignored
check("ranking absent from the YAML", "ranking" not in cfg and "ranking" not in json.dumps(cfg))

def render_with(save):
    out = os.path.join(TMP, "sp.yml")
    if os.path.exists(out):
        os.unlink(out)
    with contextlib.redirect_stderr(io.StringIO()):
        rc = tpr.main(["--policy", write("sp.json", POLICY), "--save-path", save, "--webui-port", "8080", "--out", out])
    return rc, os.path.exists(out)


for label, sp in (("$HOME", HOME), ("~/Downloads", os.path.join(HOME, "Downloads")),
                  ("outside $HOME", os.path.join(TMP, "elsewhere", "t")), ("/", "/")):
    check(f"render: save path {label} exits 78, writes nothing", render_with(sp) == (78, False))

# -- exit codes -------------------------------------------------------------------------
# test_disabled_exit_10
off = dict(POLICY, enabled=False)
rc, out, _ = run_render(write("off.json", off))
check("enabled:false exits 10 and writes nothing", rc == 10 and not os.path.exists(out))

# test_missing_file_exit_78
rc, out, _ = run_render(os.path.join(TMP, "nope.json"))
check("missing file exits 78, writes nothing", rc == 78 and not os.path.exists(out))

# test_dangling_symlink_exit_78
dang = os.path.join(TMP, "dangling.json")
os.symlink(os.path.join(TMP, "gone-drive-target.json"), dang)
rc, out, _ = run_render(dang)
check("dangling symlink exits 78, writes nothing", rc == 78 and not os.path.exists(out))

# a symlink to a good file still works (the operator's real layout)
ok_link = os.path.join(TMP, "link.json")
os.symlink(write("target.json", POLICY), ok_link)
check("symlink to a valid policy renders", run_render(ok_link)[0] == 0)

# test_unknown_key_exit_78
bad = json.loads(json.dumps(POLICY))
bad["shareLimits"][0]["maxRaito"] = bad["shareLimits"][0].pop("maxRatio")
rc, out, err = run_render(write("typo.json", bad))
check("misspelled key (maxRaito) exits 78", rc == 78 and not os.path.exists(out))
check("the refusal names the key", "maxRaito" in err)
extra = dict(POLICY, surprise=1)
check("unknown top-level key exits 78", run_render(write("extra.json", extra))[0] == 78)
check("unknown ranking key exits 78",
      run_render(write("r.json", dict(POLICY, ranking={"sort": "seeders", "maxSizeBytes": 1, "x": 1})))[0] == 78)

# the other invalid shapes (each fails closed)
def mut(f):
    p = json.loads(json.dumps(POLICY))
    f(p)
    return run_render(write("m.json", p))[0]


check("version 3 exits 78", mut(lambda p: p.update(version=3)) == 78)
check("version 2 without categories exits 78", mut(lambda p: p.update(version=2)) == 78)
check("missing key exits 78", mut(lambda p: p.pop("orphanMinAgeMinutes")) == 78)
check("enabled as a string exits 78", mut(lambda p: p.update(enabled="true")) == 78)
check("maxRatio as bool exits 78", mut(lambda p: p["shareLimits"][0].update(maxRatio=True)) == 78)
check("negative minutes exit 78", mut(lambda p: p["shareLimits"][0].update(minSeedingTimeMinutes=-1)) == 78)
check("min > max seeding time exits 78",
      mut(lambda p: p["shareLimits"][0].update(minSeedingTimeMinutes=99999)) == 78)
check("duplicate group name exits 78", mut(lambda p: p["shareLimits"][1].update(name="default")) == 78)
check("empty shareLimits exits 78", mut(lambda p: p.update(shareLimits=[])) == 78)
check("ranking.sort other than seeders exits 78", mut(lambda p: p["ranking"].update(sort="size")) == 78)
for label, raw in (("NaN maxRatio", json.dumps(POLICY).replace("2.0", "NaN")),
                   ("Infinity maxRatio", json.dumps(POLICY).replace("2.0", "Infinity")),
                   ("duplicate key", json.dumps(POLICY).replace('"enabled": true', '"enabled": true, "enabled": false'))):
    q = os.path.join(TMP, "raw.json")
    with open(q, "w") as f:
        f.write(raw)
    check(f"{label} exits 78", run_render(q)[0] == 78)
check("a top-level array exits 78", run_render(write("arr.json", []))[0] == 78)
garbage = os.path.join(TMP, "garbage.json")
with open(garbage, "w") as f:
    f.write("{not json")
check("invalid JSON exits 78", run_render(garbage)[0] == 78)

# -- schema v2: category-filtered share limits -------------------------------------------
POLICY_V2 = json.loads(json.dumps(POLICY))
POLICY_V2["version"] = 2
POLICY_V2["shareLimits"][0]["categories"] = ["", "imported"]
POLICY_V2["shareLimits"][1]["categories"] = ["imported"]


def mut2(f):
    p = json.loads(json.dumps(POLICY_V2))
    f(p)
    return run_render(write("m2.json", p))[0]


# test_v2_categories_rendered
cfg2 = rendered(POLICY_V2)
check("v2: categories rendered per group, order kept",
      cfg2["share_limits"]["default"]["categories"] == ["", "imported"]
      and cfg2["share_limits"]["fast"]["categories"] == ["imported"])
# test_v1_still_renders_without_categories
check("v1: no categories key in any group", all("categories" not in g for g in cfg["share_limits"].values()))
check("v1: a categories key is an unknown key (78)",
      mut(lambda p: p["shareLimits"][0].update(categories=["imported"])) == 78)
# test_v2_radarr_category_refused_78 (and sonarr)
for cat in ("radarr", "sonarr"):
    check(f"v2: a group listing {cat} exits 78",
          mut2(lambda p: p["shareLimits"][0].update(categories=["", cat])) == 78)
# test_v2_empty_categories_refused_78: an empty list matches every torrent in qbit_manage
check("v2: empty categories exits 78", mut2(lambda p: p["shareLimits"][0].update(categories=[])) == 78)
# test_v2_missing_categories_refused_78
check("v2: missing categories exits 78", mut2(lambda p: p["shareLimits"][0].pop("categories")) == 78)
check("v2: categories not a list exits 78", mut2(lambda p: p["shareLimits"][0].update(categories="imported")) == 78)
check("v2: a non-string category exits 78", mut2(lambda p: p["shareLimits"][0].update(categories=[1])) == 78)
# Review focus 1: no rendered group can ever match a pre-import category
check("v2: no rendered group matches radarr or sonarr",
      not any({"radarr", "sonarr"} & set(g["categories"]) for g in cfg2["share_limits"].values()))

# -- torrent-policy-run -----------------------------------------------------------------
CALLS = os.path.join(TMP, "calls.json")
RC_FILE = os.path.join(TMP, "rc")
FAKE = os.path.join(TMP, "bin")
os.makedirs(FAKE)
fake = os.path.join(FAKE, "qbit_manage")
with open(fake, "w") as f:
    f.write("#!/bin/sh\n" + sys.executable + " -I " + os.path.join(TMP, "fake.py") + ' "$@"\n')
with open(os.path.join(TMP, "fake.py"), "w") as f:
    f.write(
        "import json, os, sys\n"
        "KEYS = ('HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'no_proxy',\n"
        "        'ALL_PROXY', 'all_proxy', 'QBT_DRY_RUN')\n"
        "cfg = sys.argv[sys.argv.index('--config-file') + 1]\n"
        "d = {'argv': sys.argv[1:], 'cfg_exists': os.path.exists(cfg),\n"
        "     'env': {k: os.environ.get(k) for k in KEYS}}\n"
        "open(" + repr(CALLS) + ", 'w').write(json.dumps(d))\n"
        "print('qbit_manage stdout line')\n"
        "rc_file = " + repr(RC_FILE) + "\n"
        "sys.exit(int(open(rc_file).read() or 0) if os.path.exists(rc_file) else 0)\n"
    )
os.chmod(fake, os.stat(fake).st_mode | stat.S_IXUSR)


# What the stub API's /api/v2/torrents/info serves: a list (dumped as JSON) or raw bytes.
INSIDE_TORRENTS = [{"save_path": SAVE}, {"save_path": SAVE + "/"}, {"save_path": os.path.join(SAVE, "Show")}]
TORRENTS = INSIDE_TORRENTS


class Api(BaseHTTPRequestHandler):
    def do_GET(self):
        body = None
        if self.path == "/api/v2/app/defaultSavePath":
            body = SAVE.encode()
        elif self.path == "/api/v2/torrents/info":
            body = TORRENTS if isinstance(TORRENTS, bytes) else json.dumps(TORRENTS).encode()
        if body is not None:
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, *a):
        pass


srv = HTTPServer(("127.0.0.1", 0), Api)
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]


EXPECTED = SAVE
LAST_ERR = ""


def run(args, policy_path, port=PORT):
    global LAST_ERR
    if os.path.exists(CALLS):
        os.unlink(CALLS)
    old = os.environ.get("PATH", "")
    os.environ["PATH"] = FAKE + os.pathsep + old
    os.environ["HTTP_PROXY"] = "http://127.0.0.1:1"  # a proxy the API call must NOT use
    out, err = io.StringIO(), io.StringIO()
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = tpr.main_run(["--policy", policy_path, "--webui-port", str(port),
                               "--expected-save-path", EXPECTED] + args)
    finally:
        os.environ["PATH"] = old
        os.environ.pop("HTTP_PROXY", None)
    calls = json.load(open(CALLS)) if os.path.exists(CALLS) else None
    LAST_ERR = err.getvalue()
    return rc, calls, out.getvalue()


good = write("good.json", POLICY)

# test_run_dry_run_passes_flag
rc, calls, stdout = run(["--dry-run"], good)
check("run --dry-run exits 0 and calls qbit_manage", rc == 0 and calls is not None)
av = calls["argv"] if calls else []
check("passes --dry-run", "--dry-run" in av)
check("passes --run, --share-limits, --rem-orphaned, --tag-tracker-error",
      all(x in av for x in ("--run", "--share-limits", "--rem-orphaned", "--tag-tracker-error")))
check("passes --web-server=False", "--web-server=False" in av)
check("never --rem-unregistered", not any("unregistered" in x for x in av))
check("the rendered config existed when qbit_manage ran", calls and calls["cfg_exists"])
LANE_ENV = {"HTTP_PROXY": "http://127.0.0.1:9", "HTTPS_PROXY": "http://127.0.0.1:9",
            "NO_PROXY": "127.0.0.1,localhost,::1", "http_proxy": "http://127.0.0.1:9",
            "https_proxy": "http://127.0.0.1:9", "no_proxy": "127.0.0.1,localhost,::1",
            "ALL_PROXY": None, "all_proxy": None, "QBT_DRY_RUN": None}
check("proxy env is set for qbit_manage (upper and lower case, ::1, no ALL_PROXY)",
      calls and calls["env"] == LANE_ENV)
# The child writes to fd 1 itself, so this one is checked through a real process.
import subprocess  # noqa: E402

proc = subprocess.run(
    [sys.executable, "-I", sys.argv[1], "run", "--policy", good, "--webui-port", str(PORT),
     "--expected-save-path", SAVE],
    capture_output=True, text=True, env={**os.environ, "PATH": FAKE + os.pathsep + os.environ["PATH"]},
)
check("qbit_manage's stdout passes through unchanged", proc.returncode == 0 and proc.stdout == "qbit_manage stdout line\n")

rc, calls, _ = run([], good)
check("run without --dry-run omits the flag", rc == 0 and "--dry-run" not in calls["argv"])

rc, calls, _ = run([], good)
check("run invents no --log-file", "--log-file" not in calls["argv"])
rc, calls, _ = run(["--log-file", "/tmp/x.log"], good)
check("run passes the given --log-file", calls["argv"][calls["argv"].index("--log-file") + 1] == "/tmp/x.log")

# the child env is an allowlist
os.environ.update(QBT_DRY_RUN="false", no_proxy="*", https_proxy="http://evil.example:1",
                  ALL_PROXY="socks5://evil.example:1")
rc, calls, _ = run(["--dry-run"], good)
for k in ("QBT_DRY_RUN", "no_proxy", "https_proxy", "ALL_PROXY"):
    os.environ.pop(k)
check("QBT_DRY_RUN=false in the parent never reaches qbit_manage, and --dry-run is still passed",
      rc == 0 and calls["env"]["QBT_DRY_RUN"] is None and "--dry-run" in calls["argv"])
check("parent no_proxy=*, https_proxy and ALL_PROXY are overridden or dropped",
      calls["env"] == LANE_ENV)

# the save path must be a folder of the stack's own
other = os.path.join(HOME, "Downloads")
for label, api_path in (("~/Downloads", other), ("$HOME", HOME), ("a mismatch", os.path.join(HOME, "Other", "x"))):
    SAVE_BACKUP = SAVE
    SAVE = api_path
    rc, calls, _ = run([], good)
    SAVE = SAVE_BACKUP
    check(f"run: API save path {label} exits 78 and never runs qbit_manage", rc == 78 and calls is None)
rc, calls, _ = run(["--dry-run"], good)
check("run: exact save-path match runs", rc == 0 and calls is not None)
EXPECTED = other  # expecting a shared folder is refused by the guard too
rc, calls, _ = run([], good)
EXPECTED = SAVE
check("run: expecting ~/Downloads does not make the torrents folder match",
      rc == 78 and calls is None)

# qbit_manage's own exit code is propagated (runitor must see it)
with open(RC_FILE, "w") as f:  # a file: the child's env is an allowlist
    f.write("3")
rc, _, _ = run([], good)
os.unlink(RC_FILE)
check("qbit_manage's non-zero exit propagates", rc == 3)

# fail closed: nothing runs
rc, calls, _ = run([], os.path.join(TMP, "nope.json"))
check("run: missing policy exits 78 and never runs qbit_manage", rc == 78 and calls is None)
rc, calls, _ = run([], dang)
check("run: dangling symlink exits 78 and never runs qbit_manage", rc == 78 and calls is None)
off2 = write("off2.json", off)
rc, calls, stdout = run([], off2)
check("run: enabled:false exits 0 and never runs qbit_manage", rc == 0 and calls is None)
check("run: enabled:false prints nothing on stdout and the one fixed skip line on stderr",
      stdout == "" and LAST_ERR == "torrent-policy-run: policy disabled; skipped\n")

# I1: a dry run is always safe, so it runs while the policy is off (no live flip to rehearse)
rc, calls, _ = run(["--dry-run"], off2)
check("run --dry-run with enabled:false runs qbit_manage --dry-run",
      rc == 0 and calls is not None and "--dry-run" in calls["argv"] and LAST_ERR == "")
check("run --dry-run with enabled:false still renders share limits (the rehearsal is real)",
      calls is not None and calls["cfg_exists"])
rc, calls, _ = run(["--dry-run"], os.path.join(TMP, "nope.json"))
check("run --dry-run: a missing policy still exits 78", rc == 78 and calls is None)
SAVE_BACKUP = SAVE
SAVE = os.path.join(HOME, "Downloads")
rc, calls, _ = run(["--dry-run"], off2)
SAVE = SAVE_BACKUP
check("run --dry-run with enabled:false: a shared save path still exits 78", rc == 78 and calls is None)

# C2: a torrent saved outside the root would be hard-deleted (the recycle move is a no-op)
OUT_DIR = os.path.join(HOME, "Downloads", "old")
for label, torrents in (
    ("one torrent outside", INSIDE_TORRENTS + [{"save_path": OUT_DIR}]),
    ("a sibling folder sharing the prefix (torrents-old)", [{"save_path": SAVE + "-old"}]),
    ("a torrent in $HOME", [{"save_path": HOME}]),
):
    TORRENTS = torrents
    for mode in ([], ["--dry-run"]):
        rc, calls, stdout = run(mode, good)
        check(f"run {' '.join(mode) or '(live)'}: {label} exits 78 and never runs qbit_manage",
              rc == 78 and calls is None and stdout == "")
TORRENTS = INSIDE_TORRENTS + [{"save_path": OUT_DIR}]
run([], good)
check("the refusal gives a count, never a torrent's path",
      "1 of 4 torrent(s)" in LAST_ERR and OUT_DIR not in LAST_ERR)
TORRENTS = [{"save_path": OUT_DIR}]
rc, calls, _ = run(["--dry-run"], off2)
check("run --dry-run with enabled:false: a torrent outside still exits 78", rc == 78 and calls is None)
link_in = os.path.join(HOME, "t-alias")  # outside the root as a string, inside after realpath
os.symlink(SAVE, link_in)
for mode in ([], ["--dry-run"]):
    TORRENTS = [{"save_path": os.path.join(link_in, "Show")}]
    rc, calls, _ = run(mode, good)
    check(f"run {' '.join(mode) or '(live)'}: a save path that symlinks INTO the root from outside exits 78 "
          "(qbit_manage matches root_dir as a string)", rc == 78 and calls is None)
link = os.path.join(SAVE, "link-out")
os.makedirs(OUT_DIR, exist_ok=True)
os.symlink(OUT_DIR, link)
TORRENTS = [{"save_path": link}]
rc, calls, _ = run([], good)
check("a save path that symlinks out of the root exits 78 (compared after realpath)", rc == 78 and calls is None)
for label, raw in (("not JSON", b"<html>"), ("not a list", b"{}"), ("an entry without save_path", b"[{}]"),
                   ("a relative save_path", b'[{"save_path": "torrents"}]')):
    TORRENTS = raw
    rc, calls, _ = run(["--dry-run"], good)
    check(f"run: torrent list {label} exits 78", rc == 78 and calls is None)
TORRENTS = INSIDE_TORRENTS
rc, calls, _ = run([], good)
check("run: every torrent inside the root (root, root/, a subfolder) runs", rc == 0 and calls is not None)
TORRENTS = []
rc, calls, _ = run([], good)
check("run: no torrents at all runs", rc == 0 and calls is not None)
TORRENTS = INSIDE_TORRENTS

# v1 has no category filter: it must never run over a not-yet-imported library torrent
good2 = write("good2.json", POLICY_V2)
for cat in ("radarr", "sonarr", "imported"):
    TORRENTS = INSIDE_TORRENTS + [{"save_path": os.path.join(SAVE, "radarr"), "category": cat}]
    for mode in ([], ["--dry-run"]):
        # test_run_v1_with_library_torrents_refused_78
        rc, calls, stdout = run(mode, good)
        check(f"run {' '.join(mode) or '(live)'}: v1 with a {cat} torrent exits 78, qbit_manage not started",
              rc == 78 and calls is None and stdout == ""
              and LAST_ERR == "torrent-policy-run: refused: policy v1 with library torrents present; "
                              "move the policy file to schema v2\n")
    # test_run_v2_with_library_torrents_runs
    rc, calls, _ = run([], good2)
    check(f"run: v2 with a {cat} torrent runs", rc == 0 and calls is not None)
TORRENTS = INSIDE_TORRENTS + [{"save_path": SAVE, "category": ""}, {"save_path": SAVE, "category": "movies"}]
rc, calls, _ = run([], good)
check("run: v1 with only uncategorised and other-category torrents still runs", rc == 0 and calls is not None)
TORRENTS = INSIDE_TORRENTS

# usage errors are EX_USAGE (64), never 2
for label, fn, argv in (("render", tpr.main, []), ("run", tpr.main_run, ["--policy", good])):
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            fn(argv)
        code = None
    except SystemExit as e:
        code = e.code
    check(f"{label}: a usage error exits 64", code == 64)

# qBittorrent API down: exit 78, never a run against a guessed path
dead = HTTPServer(("127.0.0.1", 0), Api)
dead_port = dead.server_address[1]
dead.server_close()
rc, calls, _ = run([], good, port=dead_port)
check("run: API down exits 78 and never runs qbit_manage", rc == 78 and calls is None)

# policy checked before the API: an invalid policy with the API down still exits 78 (not a crash)
rc, calls, _ = run([], write("typo2.json", bad), port=dead_port)
check("run: invalid policy exits 78", rc == 78 and calls is None)

srv.shutdown()
if failures:
    print("\nFAILED: " + ", ".join(failures))
    sys.exit(1)
print("\nall torrent-policy-render checks passed")
