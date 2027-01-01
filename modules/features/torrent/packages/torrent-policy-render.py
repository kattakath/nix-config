"""torrent-policy-render / torrent-policy-run: the torrent stack's qbit_manage policy job.

Two entry points in one file (one implementation; the nix wrapper bakes the ports and paths):

  render   --policy PATH --save-path PATH --webui-port N --out PATH
           Validate the operator's policy JSON (schema v1 or v2, below) and write the qbit_manage
           config. Exit 0 rendered, 10 enabled:false (skip, nothing written), 78 missing,
           dangling, invalid or an unknown key (nothing written), 64 a usage error. The renderer IS the
           validator: nix-config owns the schema.

  run      --policy PATH --webui-port N --expected-save-path PATH [--dry-run]
           [--log-file PATH] [--qbit-manage CMD] [--probe APP=PORT:CONFIG ...]
           The ONE way qbit_manage is started. Contract:
             * enabled:false without --dry-run: exit 0, qbit_manage not started, empty stdout,
               and exactly one stderr line, `torrent-policy-run: policy disabled; skipped`
               (the plugin tells "skipped" from "ran, nothing matched" by it).
             * enabled:false WITH --dry-run runs qbit_manage --dry-run anyway: a dry run never
               deletes (qbit_manage 5.0.0 guards every delete with config.dry_run: ShareLimits
               before each tor_delete_recycle, RemoveOrphaned, Config.cleanup_dirs), so the
               rehearsal needs no live flip.
             * Every refusal below applies to a dry run too, and exits 78 before qbit_manage
               starts, with one `torrent-policy-run: refused: ...` line on stderr.
           Refusals: a missing or invalid policy; qBittorrent's loopback API not answering
           (never a run against a guessed path); its default save path not exactly
           --expected-save-path (--rem-orphaned sweeps root_dir recursively, so root_dir must
           be a folder only torrents use); ANY torrent whose save_path lies outside that root,
           as a string prefix or after realpath.
           The last one is because qbit_manage's recycle move is a no-op for a file outside
           root_dir (qbittorrent.py tor_delete_recycle: path_replace leaves it absolute, so
           dest == src) and qBittorrent then deletes it for good: no bin, no undo.
           Then it renders into a fresh temp config dir and runs qbit_manage with the command
           flags and the proxy env. qbit_manage's stdout and stderr pass through unchanged
           and its exit code is returned. Its console log, run summary included, is on
           STDERR (modules/logs.py: a bare logging.StreamHandler()).
           Usage errors exit 64 (EX_USAGE), as in the render entry.
             * --probe (repeatable; APP is radarr, sonarr, prowlarr or jackett; CONFIG is that
               app's config.xml, empty for jackett) runs AFTER qbit_manage, also for a skipped
               enabled:false policy, never under --dry-run and never after a refusal (78).
               It GETs the app's health on 127.0.0.1 with the key read in-process from CONFIG:
               radarr and sonarr /api/v3/health, prowlarr /api/v1/health, header X-Api-Key.
               jackett has no health API, so any HTTP status on /UI/Login counts as reachable.
               An app that does not answer, or whose health holds a `type == "error"` item,
               prints one stderr line `torrent-policy-run: probe: APP unreachable|error`
               (never a message text or key). qbit_manage's non-zero exit is kept; a zero
               exit becomes 1 on any failed app.

Schema v1 (every key required, unknown keys rejected so a typo can never silently drop a limit):
  {"version": 1, "enabled": bool,
   "shareLimits": [{"name": str, "maxRatio": number > 0, "maxSeedingTimeMinutes": int,
                    "minSeedingTimeMinutes": int}, ...],        # >= 1, unique names
   "orphanMinAgeMinutes": int >= 0,
   "ranking": {"sort": "seeders", "maxSizeBytes": int >= 0}}    # read by the plugin, ignored here

Schema v2 is v1 with "version": 2 and one more required key per shareLimits item:
  "categories": [str, ...]    # non-empty; "" is the uncategorised torrents
qbit_manage 5.0.0 (share_limits.py check_category) matches a group to a torrent by category: an
EMPTY list matches ALL torrents, and a torrent no group matches is never deleted. So a v2 group
may not list `radarr` or `sonarr` (the apps' pre-import categories: a torrent that never gets
imported must stay out of every deleting group), and the list may not be empty. A v1 group has no
filter and would delete a not-yet-imported library torrent, so `run` refuses a v1 policy (78)
while qBittorrent holds a torrent in `radarr`, `sonarr` or `imported`.

The renderer itself refuses (78) a save path that is $HOME, a direct child of $HOME (such as
~/Downloads) or outside $HOME, whatever the caller expects.

The config keeps three promises (a no-leak, no-surprise-delete job):
  * No `commands:` section: qbit_manage 5.0.0 (Config.process_config_commands) ignores every
    CLI command flag, --dry-run included, once the config has one. The commands are CLI flags,
    here only. Never --rem-unregistered: deletes are decided by share limits alone.
  * No `apprise`/`notifiarr`/`webhooks` sections: absent, not empty. With them absent and the
    proxy env below, a run sends 0 off-loopback packets (measured in the Phase 0 spike).
  * Deletes are share_limits `cleanup: true` with the Default action only, behind a
    recycle bin that empties after 7 days; orphaned files go to the orphan bin, emptied after
    7 days (the undo path for the plugin's `remove`, which deletes the torrent only).

Python stdlib only; the YAML is JSON (YAML 1.2 accepts it).
"""

import argparse
import http.client
import json
import os
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

EXIT_SKIP = 10
EXIT_USAGE = 64  # EX_USAGE: argparse's own 2 could be read as a qbit_manage exit code
EXIT_REFUSED = 78  # EX_CONFIG
SKIP_LINE = "torrent-policy-run: policy disabled; skipped"
BIN_DAYS = 7
MAX_SEED_MINUTES = 525600  # qBittorrent's own one-year ceiling (qbit_manage rejects more)

TOP_KEYS = {"version", "enabled", "shareLimits", "orphanMinAgeMinutes", "ranking"}
LIMIT_KEYS = {"name", "maxRatio", "maxSeedingTimeMinutes", "minSeedingTimeMinutes"}
LIMIT_KEYS_V2 = LIMIT_KEYS | {"categories"}
VERSIONS = (1, 2)
NEVER_DELETE_CATEGORIES = {"radarr", "sonarr"}  # downloads the apps have not imported yet
LIBRARY_CATEGORIES = NEVER_DELETE_CATEGORIES | {"imported"}
RANKING_KEYS = {"sort", "maxSizeBytes"}

# Dead-end proxies: any non-loopback HTTP(S) call qbit_manage makes fails instead of leaving
# the lane; only the qBittorrent API on loopback is reachable.
PROXY_ENV = {
    "HTTPS_PROXY": "http://127.0.0.1:9",
    "HTTP_PROXY": "http://127.0.0.1:9",
    "NO_PROXY": "127.0.0.1,localhost,::1",
}
PROXY_ENV.update({k.lower(): v for k, v in PROXY_ENV.items()})  # urllib prefers the lowercase

# The child's environment is an allowlist: qbit_manage reads QBT_* variables over its CLI flags
# (QBT_DRY_RUN=false would turn --dry-run into a real run), and a stray lowercase proxy or
# ALL_PROXY would defeat the black-hole proxy.
ENV_KEEP = ("PATH", "HOME", "TMPDIR", "LANG")


class Refused(Exception):
    """The policy is missing or invalid: fail closed (exit 78)."""


class Parser(argparse.ArgumentParser):
    """argparse with EX_USAGE instead of its default exit 2."""

    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(EXIT_USAGE, f"{self.prog}: error: {message}\n")


def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def exact_keys(obj, allowed, where):
    if not isinstance(obj, dict):
        raise Refused(f"{where} must be an object")
    unknown = sorted(set(obj) - allowed)
    missing = sorted(allowed - set(obj))
    if unknown:
        raise Refused(f"{where}: unknown key(s) {', '.join(unknown)}")
    if missing:
        raise Refused(f"{where}: missing key(s) {', '.join(missing)}")


def no_dup_keys(pairs):
    keys = [k for k, _ in pairs]
    dups = sorted({k for k in keys if keys.count(k) > 1})
    if dups:
        raise Refused(f"duplicate key(s) {', '.join(dups)}")
    return dict(pairs)


def no_constant(name):
    raise Refused(f"{name} is not a valid number")


def check_save_path(save_path):
    """root_dir is swept recursively by --rem-orphaned: never $HOME, a direct child of it
    (~/Downloads, ~/Desktop, ~/Documents) or anything outside it."""
    raw_home = os.environ.get("HOME", "")
    home = os.path.realpath(raw_home) if raw_home else ""  # realpath("") would be the cwd
    real = os.path.realpath(save_path)
    if not home or home == "/" or not real.startswith(home + os.sep):
        raise Refused(f"save path {save_path!r} is not inside $HOME")
    if os.path.dirname(real) == home:
        raise Refused(f"save path {save_path!r} is $HOME or a direct child of it; torrents need a folder of their own")


def validate(policy):
    exact_keys(policy, TOP_KEYS, "policy")
    if not is_int(policy["version"]) or policy["version"] not in VERSIONS:
        raise Refused("policy: version must be 1 or 2")
    v2 = policy["version"] == 2
    if not isinstance(policy["enabled"], bool):
        raise Refused("policy: enabled must be true or false")
    limits = policy["shareLimits"]
    if not isinstance(limits, list) or not limits:
        raise Refused("policy: shareLimits must be a non-empty list")
    names = set()
    for i, lim in enumerate(limits):
        where = f"shareLimits[{i}]"
        exact_keys(lim, LIMIT_KEYS_V2 if v2 else LIMIT_KEYS, where)
        if not isinstance(lim["name"], str) or not lim["name"]:
            raise Refused(f"{where}: name must be a non-empty string")
        if lim["name"] in names:
            raise Refused(f"{where}: duplicate name {lim['name']!r}")
        names.add(lim["name"])
        if not is_num(lim["maxRatio"]) or lim["maxRatio"] <= 0:
            raise Refused(f"{where}: maxRatio must be a number > 0")
        mx, mn = lim["maxSeedingTimeMinutes"], lim["minSeedingTimeMinutes"]
        if not is_int(mx) or not 1 <= mx <= MAX_SEED_MINUTES:
            raise Refused(f"{where}: maxSeedingTimeMinutes must be an integer in 1..{MAX_SEED_MINUTES}")
        if not is_int(mn) or not 0 <= mn <= mx:
            raise Refused(f"{where}: minSeedingTimeMinutes must be an integer in 0..maxSeedingTimeMinutes")
        if v2:
            cats = lim["categories"]
            if not isinstance(cats, list) or not cats or not all(isinstance(c, str) for c in cats):
                raise Refused(f"{where}: categories must be a non-empty list of strings "
                              "(an empty list would match every torrent)")
            banned = sorted(NEVER_DELETE_CATEGORIES & set(cats))
            if banned:
                raise Refused(f"{where}: categories may not include {', '.join(banned)}: "
                              "a torrent the apps have not imported yet is never deleted")
    if not is_int(policy["orphanMinAgeMinutes"]) or policy["orphanMinAgeMinutes"] < 0:
        raise Refused("policy: orphanMinAgeMinutes must be an integer >= 0")
    ranking = policy["ranking"]
    exact_keys(ranking, RANKING_KEYS, "ranking")
    if ranking["sort"] != "seeders":
        raise Refused("ranking: sort must be 'seeders'")
    if not is_int(ranking["maxSizeBytes"]) or ranking["maxSizeBytes"] < 0:
        raise Refused("ranking: maxSizeBytes must be an integer >= 0")


def load_policy(path):
    try:
        with open(path, encoding="utf-8") as f:  # follows the operator's symlink into Drive
            policy = json.load(f, object_pairs_hook=no_dup_keys, parse_constant=no_constant)
    except FileNotFoundError:  # also a dangling symlink
        raise Refused(f"policy file not found (or its symlink dangles): {path}")
    except (OSError, ValueError) as e:
        raise Refused(f"policy file unreadable or not JSON: {e}")
    validate(policy)
    return policy


def render(policy, save_path, webui_port=8080):
    """The qbit_manage config for a VALIDATED, enabled policy."""
    groups = {
        lim["name"]: {
            "priority": i + 1,  # explicit: an unset one makes qbit_manage rewrite the config
            "cleanup": True,
            "max_ratio": lim["maxRatio"],
            "max_seeding_time": lim["maxSeedingTimeMinutes"],
            "min_seeding_time": lim["minSeedingTimeMinutes"],
            "share_limit_action": "Default",
            **({"categories": lim["categories"]} if policy["version"] == 2 else {}),
        }
        for i, lim in enumerate(policy["shareLimits"])
    }
    root = save_path.rstrip("/")
    return {
        "qbt": {"host": f"127.0.0.1:{webui_port}", "user": "", "pass": ""},
        "settings": {},
        "directory": {
            "root_dir": save_path,
            "recycle_bin": f"{root}/.RecycleBin",
            "orphaned_dir": f"{root}/orphaned_data",
            "torrents_dir": "",
        },
        "cat": {},
        "tracker": {"other": {"tag": "other"}},
        "nohardlinks": {},
        "share_limits": groups,
        "recyclebin": {"enabled": True, "empty_after_x_days": BIN_DAYS},
        "orphaned": {
            "min_file_age_minutes": policy["orphanMinAgeMinutes"],
            "empty_after_x_days": BIN_DAYS,
        },
    }


def main(argv=None):
    ap = Parser(prog="torrent-policy-render")
    ap.add_argument("--policy", required=True)
    ap.add_argument("--save-path", required=True)
    ap.add_argument("--webui-port", type=int, required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args(argv)
    try:
        policy = load_policy(a.policy)
        if policy["enabled"]:
            check_save_path(a.save_path)
    except Refused as e:
        print(f"torrent-policy-render: refused: {e}", file=sys.stderr)
        return EXIT_REFUSED
    if not policy["enabled"]:
        return EXIT_SKIP
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(render(policy, a.save_path, a.webui_port), f, indent=2)
    return 0


def api_get(port, endpoint):
    """One GET on qBittorrent's loopback API (no auth from localhost). No proxy: the API is
    loopback and the lane is not where it lives."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(f"http://127.0.0.1:{port}{endpoint}", timeout=10) as r:
            return r.read().decode("utf-8")
    except (OSError, UnicodeDecodeError) as e:
        raise Refused(f"qBittorrent API on 127.0.0.1:{port} did not answer {endpoint}: {e}")


def default_save_path(port):
    """qBittorrent's default save path (plain text)."""
    path = api_get(port, "/api/v2/app/defaultSavePath").strip()
    if not path.startswith("/"):
        raise Refused(f"qBittorrent returned no usable save path: {path!r}")
    return path


def inside(path, root):
    """`path` is `root` or below it, both compared after realpath (a bare prefix test would
    let a sibling such as torrents-old through)."""
    real, top = os.path.realpath(path), os.path.realpath(root)
    return real == top or real.startswith(top + os.sep)


def check_torrents_inside(port, root, policy_version):
    """Every torrent's save_path lies under root, or refuse: see the module docstring. Reads
    save paths only and prints a count, never a path (a path can carry a title).

    Two tests, both required. qbit_manage matches root_dir as a literal string prefix
    (util.path_replace; Config gives root_dir a trailing "/"), so a save path that only
    RESOLVES into the root through a symlink would still miss the bin: hence the raw prefix
    against the root string that is rendered. The realpath test keeps the files themselves
    inside.

    A v1 policy has no category filter, so it is also refused while a library torrent exists
    (module docstring); the categories come from this same list call, no second request."""
    prefix = os.path.join(root, "")
    try:
        torrents = json.loads(api_get(port, "/api/v2/torrents/info"))
    except ValueError as e:
        raise Refused(f"qBittorrent's torrent list is not JSON: {e}")
    if not isinstance(torrents, list):
        raise Refused("qBittorrent's torrent list is not a list")
    outside = 0
    library = 0
    for t in torrents:
        sp = t.get("save_path") if isinstance(t, dict) else None
        if not isinstance(sp, str) or not sp.startswith("/"):
            raise Refused("a torrent in qBittorrent's list has no usable save_path")
        if not os.path.join(sp, "").startswith(prefix) or not inside(sp, root):
            outside += 1
        if t.get("category") in LIBRARY_CATEGORIES:
            library += 1
    if outside:
        raise Refused(
            f"{outside} of {len(torrents)} torrent(s) are saved outside {root!r}: a policy delete "
            "would skip the recycle bin; move them into it (Set location) before running"
        )
    if policy_version == 1 and library:
        raise Refused("policy v1 with library torrents present; move the policy file to schema v2")


PROBE_HEALTH = {"radarr": "/api/v3/health", "sonarr": "/api/v3/health", "prowlarr": "/api/v1/health"}
PROBE_APPS = set(PROBE_HEALTH) | {"jackett"}


def probe_arg(text):
    """argparse type for --probe: APP=PORT:CONFIG, parsed so a typo is a usage error (64)."""
    app, _, rest = text.partition("=")
    port, _, config = rest.partition(":")
    if app not in PROBE_APPS or not port.isdigit() or (app != "jackett" and not config):
        raise argparse.ArgumentTypeError(f"expected APP=PORT:CONFIG with APP in {sorted(PROBE_APPS)}")
    return app, int(port), config


def probe_state(app, port, config):
    """'ok', 'error' (a health item of type error) or 'unreachable'. Loopback, no env proxy; the
    key is read from config.xml here and goes only in the X-Api-Key header, never into output."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    base = f"http://127.0.0.1:{port}"
    try:
        if app == "jackett":
            try:
                opener.open(base + "/UI/Login", timeout=10).close()
            except urllib.error.HTTPError:
                pass  # an HTTP status of any kind is an answer
            return "ok"
        key = (ET.parse(config).getroot().findtext("ApiKey") or "").strip()
        if not key:
            return "unreachable"
        req = urllib.request.Request(base + PROBE_HEALTH[app], headers={"X-Api-Key": key})
        with opener.open(req, timeout=10) as r:
            items = json.loads(r.read().decode("utf-8"))
        if not isinstance(items, list):
            return "unreachable"
        # UpdateCheck is skipped: Nix pins the app versions, and Prowlarr reports "update
        # available" as an error (measured 2026-12-31), which would fail every run after a release.
        bad = any(isinstance(i, dict) and str(i.get("type", "")).lower() == "error"
                  and i.get("source") != "UpdateCheck" for i in items)
        return "error" if bad else "ok"
    except (OSError, http.client.HTTPException, ValueError, ET.ParseError):
        # HTTPError, URLError, timeouts, a truncated or malformed response, bad JSON/XML
        return "unreachable"


def probe_all(probes, rc):
    """Print one line per failed app; a zero `rc` becomes 1 on any failure, a non-zero one stays."""
    failed = False
    for app, port, config in probes:
        state = probe_state(app, port, config)
        if state != "ok":
            failed = True
            print(f"torrent-policy-run: probe: {app} {state}", file=sys.stderr)
    return rc if rc else int(failed)


def main_run(argv=None):
    ap = Parser(prog="torrent-policy-run")
    ap.add_argument("--policy", required=True)
    ap.add_argument("--webui-port", type=int, required=True)
    ap.add_argument("--expected-save-path", required=True)
    ap.add_argument("--qbit-manage", default="qbit_manage")
    ap.add_argument("--log-file")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--probe", action="append", default=[], type=probe_arg)
    a = ap.parse_args(argv)
    try:
        policy = load_policy(a.policy)  # before the API: a bad policy never reaches qBittorrent
        if not policy["enabled"] and not a.dry_run:
            print(SKIP_LINE, file=sys.stderr)
            return probe_all(a.probe, 0)
        save_path = default_save_path(a.webui_port)
        check_save_path(save_path)
        if os.path.realpath(save_path) != os.path.realpath(a.expected_save_path):
            raise Refused(
                f"qBittorrent's default save path {save_path!r} is not {a.expected_save_path!r}: "
                "set it in Settings > Downloads before enabling the policy"
            )
        check_torrents_inside(a.webui_port, save_path, policy["version"])
    except Refused as e:
        print(f"torrent-policy-run: refused: {e}", file=sys.stderr)
        return EXIT_REFUSED
    with tempfile.TemporaryDirectory(prefix="torrent-policy.") as cfg_dir:
        out = os.path.join(cfg_dir, "config.yml")
        with open(out, "w", encoding="utf-8") as f:
            json.dump(render(policy, save_path, a.webui_port), f, indent=2)
        cmd = [a.qbit_manage, "--config-file", out, "--run", "--web-server=False",
               "--share-limits", "--rem-orphaned", "--tag-tracker-error"]
        if a.log_file:
            cmd += ["--log-file", a.log_file]
        if a.dry_run:
            cmd.append("--dry-run")
        sys.stdout.flush()
        env = {k: v for k, v in os.environ.items() if k in ENV_KEEP or k.startswith("LC_")}
        rc = subprocess.run(cmd, env={**env, **PROXY_ENV}, check=False).returncode
    return rc if a.dry_run else probe_all(a.probe, rc)


if __name__ == "__main__":
    sys.exit(main_run(sys.argv[2:]) if sys.argv[1:2] == ["run"] else main(sys.argv[1:]))
