"""torrent-policy-render / torrent-policy-run: the torrent stack's qbit_manage policy job.

Two entry points in one file (one implementation; the nix wrapper bakes the ports and paths):

  render   --policy PATH --save-path PATH --webui-port N --out PATH
           Validate the operator's policy JSON (schema v1, below) and write the qbit_manage
           config. Exit 0 rendered, 10 enabled:false (skip, nothing written), 78 missing,
           dangling, invalid or an unknown key (nothing written). The renderer IS the
           validator: nix-config owns the schema.

  run      --policy PATH --webui-port N --expected-save-path PATH [--dry-run]
           [--log-file PATH] [--qbit-manage CMD]
           The ONE way qbit_manage is started. Reads qBittorrent's default save path from
           its loopback API (failure = 78: never a run against a guessed path) and refuses
           (78) unless it is exactly --expected-save-path: --rem-orphaned sweeps root_dir
           recursively, so root_dir must be a folder only torrents use. Renders into
           a fresh temp config dir (10 = exit 0 without running), then execs qbit_manage with
           the command flags and the proxy env. qbit_manage's stdout is passed through
           unchanged (the plugin parses its summary) and its exit code is returned.

Schema v1 (every key required, unknown keys rejected so a typo can never silently drop a limit):
  {"version": 1, "enabled": bool,
   "shareLimits": [{"name": str, "maxRatio": number > 0, "maxSeedingTimeMinutes": int,
                    "minSeedingTimeMinutes": int}, ...],        # >= 1, unique names
   "orphanMinAgeMinutes": int >= 0,
   "ranking": {"sort": "seeders", "maxSizeBytes": int >= 0}}    # read by the plugin, ignored here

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
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

EXIT_SKIP = 10
EXIT_REFUSED = 78  # EX_CONFIG
BIN_DAYS = 7
MAX_SEED_MINUTES = 525600  # qBittorrent's own one-year ceiling (qbit_manage rejects more)

TOP_KEYS = {"version", "enabled", "shareLimits", "orphanMinAgeMinutes", "ranking"}
LIMIT_KEYS = {"name", "maxRatio", "maxSeedingTimeMinutes", "minSeedingTimeMinutes"}
RANKING_KEYS = {"sort", "maxSizeBytes"}

# qbit_manage's stdout goes to the plugin's parser; these keep the run on loopback only.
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
    home = os.path.realpath(os.environ.get("HOME", ""))
    real = os.path.realpath(save_path)
    if not home or home == "/" or not real.startswith(home + os.sep):
        raise Refused(f"save path {save_path!r} is not inside $HOME")
    if os.path.dirname(real) == home:
        raise Refused(f"save path {save_path!r} is $HOME or a direct child of it; torrents need a folder of their own")


def validate(policy):
    exact_keys(policy, TOP_KEYS, "policy")
    if policy["version"] != 1 or not is_int(policy["version"]):
        raise Refused("policy: version must be 1")
    if not isinstance(policy["enabled"], bool):
        raise Refused("policy: enabled must be true or false")
    limits = policy["shareLimits"]
    if not isinstance(limits, list) or not limits:
        raise Refused("policy: shareLimits must be a non-empty list")
    names = set()
    for i, lim in enumerate(limits):
        where = f"shareLimits[{i}]"
        exact_keys(lim, LIMIT_KEYS, where)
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
    ap = argparse.ArgumentParser(prog="torrent-policy-render")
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


def default_save_path(port):
    """qBittorrent's default save path (plain text; no auth from localhost). No proxy: the
    API is loopback and the lane is not where it lives."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(f"http://127.0.0.1:{port}/api/v2/app/defaultSavePath", timeout=10) as r:
            path = r.read().decode("utf-8").strip()
    except OSError as e:
        raise Refused(f"qBittorrent API on 127.0.0.1:{port} did not answer: {e}")
    if not path.startswith("/"):
        raise Refused(f"qBittorrent returned no usable save path: {path!r}")
    return path


def main_run(argv=None):
    ap = argparse.ArgumentParser(prog="torrent-policy-run")
    ap.add_argument("--policy", required=True)
    ap.add_argument("--webui-port", type=int, required=True)
    ap.add_argument("--expected-save-path", required=True)
    ap.add_argument("--qbit-manage", default="qbit_manage")
    ap.add_argument("--log-file")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)
    try:
        policy = load_policy(a.policy)  # before the API: a bad policy never reaches qBittorrent
        if not policy["enabled"]:
            return 0
        save_path = default_save_path(a.webui_port)
        check_save_path(save_path)
        if os.path.realpath(save_path) != os.path.realpath(a.expected_save_path):
            raise Refused(
                f"qBittorrent's default save path {save_path!r} is not {a.expected_save_path!r}: "
                "set it in Settings > Downloads before enabling the policy"
            )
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
        return subprocess.run(cmd, env={**env, **PROXY_ENV}, check=False).returncode


if __name__ == "__main__":
    sys.exit(main_run(sys.argv[2:]) if sys.argv[1:2] == ["run"] else main(sys.argv[1:]))
