"""fleet-gauges: hourly fleet-health gauges pushed to Grafana Cloud as OTLP JSON.

ADR-011 step 7 (docs/observability-hub-adr.md). Each family is best-effort: a
source that errors is skipped and counted in fleet_gauges_source_errors, never fatal.

  fleet_credential_expiry_timestamp_seconds{credential,provider}
      Grafana Cloud access tokens (GCOM API), Cloudflare API tokens (/user/tokens/verify)
      and each owner's GitHub PAT (the github-authentication-token-expiration header). A
      credential with no expiry emits nothing.
  grafana_public_dashboards_total
      Public (shared) dashboards on the Grafana stack, a count only (never a name, uid or
      URL), read with the exposure-reader service account's token (basic role Viewer).
      Snapshots are NOT counted: GET /api/dashboard/snapshots lists every org snapshot
      only for basic role Admin and the caller's own otherwise, so a Viewer would read a
      false 0 (decision D4, option b). Any failure emits no count and an error for source
      "grafana-exposure", so a 401 never reads as 0. The token's expiry, recorded by its
      mint, goes out as fleet_credential_expiry_timestamp_seconds{provider="grafana"}.
  fleet_credential_active{credential,provider}
      1/0 = the Cloudflare token verifies as active / does not.
  github_security_open_alerts{owner,kind}
      Open Dependabot / code-scanning / secret-scanning alerts, summed per owner.
  github_workflow_last_conclusion_ok{repo,workflow}
      1/0 = the latest COMPLETED main-branch run of each workflow, in the same repos,
      succeeded (success/skipped/neutral) / did not. A workflow absent from a repo's
      latest 100 completed runs is absent here, not 0. Dependabot's own update runs
      are left out: each is NAMED after its one update, so every run would be a new
      label value that never gets a later run to clear it (measured 2026-11-18).
  github_unarmed_prs{owner}
      Open, non-draft pull requests older than UNARMED_AFTER_H with no auto-merge
      armed, in repos that carry ARM_WORKFLOW. Zeros included. A PR sitting in a
      merge queue reads unarmed too (GitHub clears the field on enqueue); one that
      has queued that long is worth the same look.
  raspberry_sd_release_age_seconds
      Age of the newest nixos-sd-image-*.img(.zst) asset on the SD_RELEASE_REPO's
      installer-latest release (its updated_at: the publish re-uploads the asset).
  hc_check_up{slug}, hc_check_status{slug,status}, hc_check_last_ping_age_seconds{slug}
  hc_check_overdue{slug}   1 when a check is `down`, or still `new` past the time its first
      ping was due: first seen (by this script) + its period or next cron fire + its grace.
      A brand-new weekly check is therefore not "overdue" for up to a week (2026-11-04).
      healthchecks.io Management API v3. up = 1 for up/grace, else 0; status is one
      0/1 point per slug for each of new/up/grace/down/paused, so a recovery shows at
      once; the ping age only when the check has pinged.
  launchd_doctor_findings{section}, launchd_doctor_ok
      `launchd-doctor --json` (packages/launchd-doctor.nix): findings per section, zeros
      included, and 1/0 = its exit code was 0.
  launchd_unit_runs_total{label}, launchd_unit_last_exit{label}
      Per LOADED fleet unit (the doctor's ownership rule: org.nixos.*,
      org.nix-community.home.*, com.kattakath.*, minus the installer's darwin-store),
      from the doctor's `units`: launchd's `runs` (how often it spawned the job since
      it was loaded; a crash loop is a rising value) and the leading integer of `last
      exit code` (absent while it has never exited). A gauge sampled hourly, not an OTLP
      counter: launchd resets `runs` on every load. The github/tart/gitlab runner
      instances collapse to one label per kind (runs summed, the exit with the largest
      magnitude kept), because their Labels carry the runner's registered name.
  orphan_processes{kind}
      Processes of a fleet daemon binary (ORPHAN_KINDS) whose parent is launchd (PPID 1)
      but whose PID is no job in `launchctl print system` or `gui/<uid>`: a daemon that
      outlived or escaped its unit, e.g. a wireproxy left running after its agent was
      replaced. kind = the process's accounting name (ps ucomm), never argv, which can
      carry paths. Zeros included for every kind. PPID 1 alone proves nothing: every
      launchd job has it, hence the PID cross-check.
  unpushed_stale_items, unpushed_exempt_items
      The RPO (~one day): `unpushed-report --json --no-remote-check` (UNPUSHED_REPORT,
      packages/unpushed-report.nix). Stale = local branches with a commit on no remote,
      and stashes, older than its --stale-hours and not in the hand-placed exempt file; exempt = the
      ones that file lists, any age. NO labels: a repo or branch name is data. A failed
      git read or an exempt file that exists but cannot be read is an `unpushed` source
      error and no gauge, never a 0. Dirty files and detached-HEAD commits are not items.
  claude_state_archive_last_success_timestamp_seconds{profile}, claude_state_archive_total_bytes,
  claude_state_archive_on_disk_bytes
      The Claude state archive (packages/claude-state-archive.nix): when each profile last
      archived successfully (profile = personal / work, the config's names, never a path),
      and the apparent size (st_size) of the whole destination tree, read from the
      archive's own status.json (CLAUDE_ARCHIVE_STATUS), plus its on-disk size (blocks):
      near the apparent size means the Online-only click is missing. A missing or unreadable file, or a
      profile that never succeeded, is a `claude-archive` source error and no gauge.
  orphan_processes_streak{kind}, egress_proxy_down_streak{instance}
      How many runs IN A ROW found an orphan of that kind / found the proxy down; 0 on a
      good run. Kept in STREAKS (a state file) across runs, so "two consecutive samples"
      is a value, not a time window: a window loses the second sample while the Mac
      sleeps (measured 2026-12-03: a 150 min count of this script's samples fell below 2
      on most nights), and a rule over it would resolve every night and re-fire on wake.
  mac_backup_destinations, mac_backup_last_success_timestamp_seconds
      Time Machine. With no destination only the first is emitted (0). Informational:
      no rule alerts on it (the operator accepts no backup, 2026-11-04).
  terranix_drift_status{stack}, terranix_drift_last_run_timestamp_seconds
      0/1/2 = clean/drift/error per terranix stack, read from the daily drift check's
      summary.json (packages/terranix-drift.nix). Read here rather than pushed by the
      drift check itself: one OTLP push path and one credential set, not two.
  drive_organize_findings{rule}, drive_organize_status, drive_organize_last_run_timestamp_seconds
      The weekly Drive filing audit's counts per rule label (R1..Rn, never a name) and its
      0/1/2 = clean/findings/error class, from its summary.json
      (packages/drive-organize-audit.nix). Same re-send reason as terranix-drift.
  pr_fix_watch_prs{kind}, pr_red_oldest_hours, pr_fix_watch_last_run_timestamp_seconds
      The hourly red-PR watcher's counts (red, handed, held, capped, no_checkout, errors) and
      the age of the fleet's oldest red PR, from its summary.json (packages/pr-fix-watch.nix).
      The 24 h red-PR alert reads pr_red_oldest_hours. Same re-send reason.
  egress_proxy_up{instance}, egress_proxy_probe_seconds{instance}
      1/0 = an HTTPS request THROUGH the instance's local proxy to EGRESS_PROBE_URL
      (a fixed 204 endpoint) returned exactly 204, and its total time when it did. One
      instance per EGRESS_WIREPROXY entry, name -> {mode, url}: each wg-egress
      consumer carries its listener URL from the Nix roster, so no conf is read; an
      entry without a url is an `egress` error. Only `always-on` entries are probed:
      an `on-demand` one has no listener unless it holds a wg-lease slot, so it gets no point at all, never a 0 that would
      start a down streak (wg-lease probes it itself before its command runs). Plus `mail-cloak`, whose
      SOCKS5 listener is SOCKS_HOST/SOCKS_PORT in the plugin's own config
      (EGRESS_MAIL_CLOAK_CONFIG); an absent SOCKS_HOST is 127.0.0.1 and an absent
      SOCKS_PORT is EGRESS_MAIL_CLOAK_DEFAULT_PORT, the wg-egress `mail` consumer's
      listener port, filled in at build time (none = an error). An instance
      whose config is missing or names no listener is an `egress` source error, never
      a 0. The egress IP is never requested, so it can be neither logged nor exported.
  torrent_stack_up{service}, torrent_stack_down_streak{service}
      services.torrent.server's loopback daemons (TORRENT_STACK, service -> health URL, from the
      module; unset/empty = not probed): Prowlarr's /ping and qbittorrent-nox's app/version,
      both keyless. 1 only on HTTP 200, fetched with no proxy handler.
  torrent_stack_check_status
      From `torrent-stack-check --json` (fleet-doctor E15, TORRENT_STACK_CHECK): 0 CLEAN,
      1 FINDINGS, 2 VACUOUS (could not measure; not clean). Absent when the stack is off.
      The finding classes stay in the doctor and the CLI, never a label.
  wg_render_failed{consumer}, wg_stale_generation{consumer}
      From each wg-egress consumer's launcher status file (WG_EGRESS, name -> mode;
      WG_STATUS_DIR/<consumer>, non-secret by construction): render_failed is 1 when the
      last start ended `render-invalid:<class>` (the class stays in the file, never a
      label), 0 on `ok`. stale_generation, always-on consumers with an `ok` status only:
      1 when the agenix generation the render read (`gen=`) is no longer the one
      AGENIX_SECRETS_DIR points at. agenix moves the link at every boot and every time its
      daemon's plist changes, so a 1 means "rendered before the current generation", which
      includes an unrelated secret's rotation. A missing or unparseable status file of an
      always-on consumer is a `wg-egress` error, never a 0; an on-demand one that was
      never leased has none and is skipped.
  wg_slots_total, wg_slots_held, wg_lease_age_seconds{consumer}, wg_lease_rejections_total
      wg-lease's slots (WG_LEASE_SLOTS = S_od from the roster; unset = not probed): how
      many exist, how many are locked (held or cooling; a read-only flock probe of
      ~/.local/state/wg-egress/slots/<i>, never creating one), the oldest held lease's
      age per consumer, and the count of exit-75 rejections ever logged (a counter;
      the rule reads its increase).
  agenix_link_present
      1/0 = AGENIX_SECRETS_DIR is a symlink to an existing generation directory. Only the
      link and the directory's existence are read, never a file under it. agenix's daemon
      exit code is not repeated here: launchd-doctor already sends it as
      launchd_unit_last_exit{label="org.nixos.activate-agenix"}.
  doctor_findings{doctor}, doctor_unchecked{doctor}, doctor_report_timestamp_seconds{doctor}
      From the latest published /hygiene (SARIF) and /fleet-doctor (health+json) run in
      DOCTOR_REPORT_DIR: findings, checks that ran vacuous or skipped, and when the
      report was written. Counts only: no finding ID and no rule name is a label.
  brew_declared_total{kind}, brew_declared_missing{kind}
      Per kind (formula, cask), how many Homebrew names the darwin config declares
      (BREW_DECLARED, built from homebrew.brews / homebrew.casks) and how many of them
      `brew info` no longer knows (deleted or renamed upstream: the next `brew bundle`
      fails on them). Counts only; the missing names go to stderr, never a label.
  brew_outdated{kind}
      Per kind (formula, cask, mas), how many DECLARED names have a newer version. FYI, not
      an alert: homebrew.onActivation.upgrade is off on purpose, so non-zero is the steady
      state. MAS counts come from `mas outdated`, never `brew bundle check`, which reports
      current MAS apps as needing install (measured 2026-12-29).
  macos_drift_findings{section}, macos_drift_unchecked{section}
      From `macos-drift --json` (fleet-doctor E23/E24's no-privilege checks), per section
      (defaults, hm, firewall, listeners): findings, and 1 when the section could not read
      its input. Counts only: no path, key or process name is a label.
  macos_generation_unactivated
      1/0 = /run/current-system differs from the toplevel the main checkout evaluates to
      now (`activate --json`'s runningMatchesFlake, the FD-F check). It compares with
      the main checkout as it sits, so a main checkout behind origin/main reads 0.
  fleet_gauges_source_errors{source}
      Errors per source family, 0 included for every family in SOURCES, so a source
      that recovers reads 0 instead of keeping its last bad value.

Environment (supplied by `secret exec`, never argv): GRAFANA_OTLP_ENDPOINT,
GRAFANA_OTLP_INSTANCE, GRAFANA_OTLP_TOKEN, GCOM_TOKEN, HC_API_KEY, CF_TOKEN_<n> pairs
named by CF_TOKEN_NAMES (space-separated Keychain item names, same order), and
GRAFANA_EXPOSURE_TOKEN and GRAFANA_EXPOSURE_EXPIRY (only once their Keychain items
exist), GRAFANA_URL and GRAFANA_EXPOSURE_ITEM (names, not secrets), and
GH_TOKEN_<n> pairs, one fine-grained PAT per owner, named by GH_TOKEN_NAMES and owned
by GH_TOKEN_OWNERS (same order; an owner without a token is not probed). Scope, from the Nix module (space-separated, unset = probe none): GCOM_REGIONS,
GH_ORGS, GH_USERS, SD_RELEASE_REPO (owner/repo), LAUNCHD_DOCTOR (an executable path),
DOCTOR_REPORT_DIR (the doctors' state dir), UNPUSHED_REPORT (an executable path), CLAUDE_ARCHIVE_STATUS (a path), EGRESS_WIREPROXY (a JSON object, instance
-> {mode, url}), EGRESS_MAIL_CLOAK_CONFIG (a path), WG_EGRESS (a JSON object, consumer -> mode), WG_LEASE_SLOTS (an integer),
AGENIX_SECRETS_DIR (a path), BREW and ACTIVATE (executable paths), BREW_DECLARED (a JSON
object, kind -> names) and CURL (an executable).
Prints counts only; never a token.
"""

import base64
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

GCOM_REGIONS = os.environ.get("GCOM_REGIONS", "").split()
GH_ORGS = os.environ.get("GH_ORGS", "").split()
GH_USERS = os.environ.get("GH_USERS", "").split()
SD_RELEASE_REPO = os.environ.get("SD_RELEASE_REPO", "")
ALERT_KINDS = ["dependabot", "code-scanning", "secret-scanning"]
# Every source family fail() can name; each gets a fleet_gauges_source_errors point.
SOURCES = ["grafana", "grafana-exposure", "cloudflare", "github", "time-machine", "terranix-drift", "healthchecks", "launchd-doctor", "doctors",
           "orphans", "egress", "unpushed", "claude-archive", "wg-egress", "agenix", "drive-organize", "brew", "activate", "macos-drift", "torrent-stack"]
# brew's "no such name" errors (measured 2026-12-28, Homebrew 5): a cask says "No Cask with
# this name exists" / "is unavailable", a formula "No available formula with the name".
BREW_UNKNOWN = re.compile(r"No Cask with this name|is unavailable|No available formula")
# Where upstream Nix (ADR-018) and the system profile put `nix`, for activate --json's eval:
# a launchd agent's PATH need not carry either.
NIX_PATH_DIRS = "/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin"
# A PR is "unarmed" only past the arming schedule: the shared arm-dependabot workflow
# runs every 6 h, so 8 h leaves one missed tick of slack.
UNARMED_AFTER_H = 8
ARM_WORKFLOW = ".github/workflows/auto-merge.yml"
# report file suffix per doctor, under DOCTOR_REPORT_DIR/<doctor>/latest
DOCTORS = {"hygiene": "sarif", "fleet-doctor": "health"}
HC_STATUSES = ["new", "up", "grace", "down", "paused"]
WORKFLOW_OK = {"success", "skipped", "neutral"}
SD_IMAGE = re.compile(r"^nixos-sd-image-.*\.img(\.zst)?$")

points = []
errors = {}


def gauge(name, value, **attrs):
    points.append((name, float(value), attrs))


def fail(source, exc):
    errors[source] = errors.get(source, 0) + 1
    code = getattr(exc, "code", "")
    print(f"fleet-gauges: {source}: {type(exc).__name__} {code}".rstrip(), file=sys.stderr)


def http(url, token=None, scheme="Bearer", headers=False, extra=None):
    req = urllib.request.Request(url, headers={"Accept": "application/json", **(extra or {})})
    if token:
        req.add_header("Authorization", f"{scheme} {token}")
    with urllib.request.urlopen(req, timeout=20) as resp:
        body = json.loads(resp.read() or b"null")
        return (body, resp.headers) if headers else body


def iso_to_epoch(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def grafana_tokens():
    tok = os.environ.get("GCOM_TOKEN")
    if not tok:
        return
    for region in GCOM_REGIONS:
        try:
            body = http(f"https://grafana.com/api/v1/tokens?region={region}&pageSize=100", tok)
            for t in body.get("items", []):
                if t.get("expiresAt"):
                    gauge("fleet_credential_expiry_timestamp_seconds", iso_to_epoch(t["expiresAt"]),
                          credential=t.get("name", "?"), provider="grafana")
        except Exception as e:  # noqa: BLE001 — best-effort per source
            fail(f"grafana:{region}", e)


def public_dashboard_count(body):
    """GET /api/dashboards/public-dashboards -> its count. An unexpected 200 body is an
    error, never a 0: `len()` of the wrong shape is exactly the false all-clear."""
    if not isinstance(body, dict) or not isinstance(body.get("publicDashboards"), list):
        raise ValueError("public-dashboards: unexpected body shape")
    total = body.get("totalCount")
    return total if isinstance(total, int) and not isinstance(total, bool) else len(body["publicDashboards"])


def expiry_epoch(raw):
    """The mint's recorded expiry (epoch seconds, a Keychain item) -> float. A Viewer
    cannot list its own tokens (serviceaccounts:read is Admin-only), so the mint reads
    the expiry back with the Admin token and records it."""
    value = float(raw)
    if not value > 0:
        raise ValueError("token expiry: not a positive epoch")
    return value


def grafana_exposure():
    """Public dashboards on the Grafana stack, a count only (decision D4, option b).

    Snapshots are NOT counted: their list shows a non-Admin only its own (see the module
    docstring). Every failure is an error, never a count: a 401 or a missing token reads
    as fleet_gauges_source_errors{source="grafana-exposure"}, not as a reassuring 0."""
    url = os.environ.get("GRAFANA_URL", "").rstrip("/")
    if not url:
        return  # not configured (the flake-check build)
    tok = os.environ.get("GRAFANA_EXPOSURE_TOKEN")
    if not tok:
        fail("grafana-exposure:token", RuntimeError("no token (Keychain item not minted yet)"))
        return
    try:
        gauge("grafana_public_dashboards_total",
              public_dashboard_count(http(f"{url}/api/dashboards/public-dashboards?perpage=1000", tok)))
    except Exception as e:  # noqa: BLE001
        fail("grafana-exposure:public-dashboards", e)
    try:
        gauge("fleet_credential_expiry_timestamp_seconds", expiry_epoch(os.environ.get("GRAFANA_EXPOSURE_EXPIRY", "")),
              credential=os.environ.get("GRAFANA_EXPOSURE_ITEM", "?"), provider="grafana")
    except Exception as e:  # noqa: BLE001
        fail("grafana-exposure:expiry", e)


def cloudflare_tokens():
    names = os.environ.get("CF_TOKEN_NAMES", "").split()
    for i, name in enumerate(names):
        tok = os.environ.get(f"CF_TOKEN_{i}")
        if not tok:
            continue
        try:
            res = http("https://api.cloudflare.com/client/v4/user/tokens/verify", tok)["result"]
            if res.get("expires_on"):
                gauge("fleet_credential_expiry_timestamp_seconds", iso_to_epoch(res["expires_on"]),
                      credential=name, provider="cloudflare")
            gauge("fleet_credential_active", 1 if res.get("status") == "active" else 0,
                  credential=name, provider="cloudflare")
        except Exception as e:  # noqa: BLE001
            fail(f"cloudflare:{name}", e)


def github_tokens():
    # owner -> (Keychain item name, token). One fine-grained PAT per owner: such a token
    # covers exactly one resource owner, so each call below uses its owner's.
    owners = os.environ.get("GH_TOKEN_OWNERS", "").split()
    names = os.environ.get("GH_TOKEN_NAMES", "").split()
    out = {}
    for i, (owner, name) in enumerate(zip(owners, names)):
        tok = os.environ.get(f"GH_TOKEN_{i}")
        if tok:
            out[owner] = (name, tok)
    return out


def github():
    tokens = github_tokens()
    for name, tok in tokens.values():
        try:
            _, hdrs = http("https://api.github.com/user", tok, "token", headers=True)
            exp = hdrs.get("github-authentication-token-expiration")
            if exp:
                ts = datetime.datetime.strptime(exp.replace(" UTC", " +0000"), "%Y-%m-%d %H:%M:%S %z").timestamp()
                gauge("fleet_credential_expiry_timestamp_seconds", ts, credential=name, provider="github")
        except Exception as e:  # noqa: BLE001
            fail(f"github:{name}", e)

    # Orgs and users walk the same filtered repo list, so both owners count the same
    # thing: public, non-fork, non-archived repos (the org-wide alerts endpoint would
    # also count private, fork and archived ones).
    owners = [(o, f"https://api.github.com/orgs/{o}/repos?type=all&per_page=100") for o in GH_ORGS] + \
        [(u, f"https://api.github.com/users/{u}/repos?type=owner&per_page=100") for u in GH_USERS]
    for owner, repos_url in owners:
        if owner not in tokens:
            continue
        tok = tokens[owner][1]
        try:
            repos = [r["name"] for r in pages(repos_url, tok)
                     if not (r.get("fork") or r.get("private") or r.get("archived"))]
        except Exception as e:  # noqa: BLE001
            fail(f"github:{owner}:repos", e)
            continue
        workflow_health(owner, repos, tok)
        unarmed_prs(owner, repos, tok)
        for kind in ALERT_KINDS:
            try:
                total = 0
                for name in repos:
                    try:
                        total += count_pages(
                            f"https://api.github.com/repos/{owner}/{name}/{kind}/alerts?state=open&per_page=100", tok)
                    except urllib.error.HTTPError as e:
                        if e.code not in (403, 404):  # feature off for that repo
                            raise
                gauge("github_security_open_alerts", total, owner=owner, kind=kind)
            except Exception as e:  # noqa: BLE001
                fail(f"github:{owner}:{kind}", e)

    sd_owner = SD_RELEASE_REPO.split("/")[0]
    if SD_RELEASE_REPO and sd_owner in tokens:
        try:
            rel = http(f"https://api.github.com/repos/{SD_RELEASE_REPO}/releases/tags/installer-latest",
                       tokens[sd_owner][1], "token")
            stamps = [iso_to_epoch(a["updated_at"]) for a in rel.get("assets", []) if SD_IMAGE.match(a.get("name", ""))]
            if stamps:
                gauge("raspberry_sd_release_age_seconds", time.time() - max(stamps))
        except Exception as e:  # noqa: BLE001
            fail("github:sd-release", e)


def workflow_health(owner, repos, tok):
    # One call per repo: runs come newest first, so the first run seen per workflow name
    # is its latest. `status=completed` keeps an in-progress run (conclusion null) out.
    for name in repos:
        try:
            body = http(f"https://api.github.com/repos/{owner}/{name}/actions/runs"
                        "?branch=main&status=completed&per_page=100", tok, "token")
            latest = {}
            for run in body.get("workflow_runs", []):
                if (run.get("path") or "").startswith("dynamic/dependabot/"):
                    continue
                latest.setdefault(run.get("name") or "?", run.get("conclusion"))
            for wf, conclusion in latest.items():
                gauge("github_workflow_last_conclusion_ok", 1 if conclusion in WORKFLOW_OK else 0,
                      repo=f"{owner}/{name}", workflow=wf)
        except Exception as e:  # noqa: BLE001
            fail(f"github:{owner}/{name}:workflows", e)


def unarmed_prs(owner, repos, tok):
    # One list call per repo; the workflow-file probe only where a candidate exists.
    try:
        cutoff = time.time() - UNARMED_AFTER_H * 3600
        total = 0
        for name in repos:
            stale = [p for p in pages(f"https://api.github.com/repos/{owner}/{name}/pulls?state=open&per_page=100", tok)
                     if not p.get("draft") and p.get("auto_merge") is None and iso_to_epoch(p["created_at"]) < cutoff]
            if not stale:
                continue
            try:
                http(f"https://api.github.com/repos/{owner}/{name}/contents/{ARM_WORKFLOW}", tok, "token")
            except urllib.error.HTTPError as e:
                if e.code == 404:  # nothing arms PRs in this repo, so none is "unarmed"
                    continue
                raise
            total += len(stale)
        gauge("github_unarmed_prs", total, owner=owner)
    except Exception as e:  # noqa: BLE001
        fail(f"github:{owner}:unarmed-prs", e)


def doctors():
    # The latest published run of each doctor (packages/doctor-report.nix). A doctor
    # that has never published emits nothing: absent, not zero.
    root = os.environ.get("DOCTOR_REPORT_DIR", "")
    if not root:
        return
    for doctor, kind in DOCTORS.items():
        path = os.path.join(root, doctor, "latest")
        if not os.path.exists(path):
            continue
        try:
            with open(path) as f:
                report = json.load(f)
            if kind == "sarif":
                results = report["runs"][0]["results"]
                found = sum(1 for r in results if r.get("kind") == "fail")
                unchecked = sum(1 for r in results if r.get("kind") == "notApplicable")
            else:
                checks = [c for arr in report["checks"].values() for c in arr]
                found = sum(int(c.get("observedValue", 0)) for c in checks)
                unchecked = sum(1 for c in checks if c.get("inputsExamined", 1) == 0)
            gauge("doctor_findings", found, doctor=doctor)
            gauge("doctor_unchecked", unchecked, doctor=doctor)
            gauge("doctor_report_timestamp_seconds", os.path.getmtime(path), doctor=doctor)
        except Exception as e:  # noqa: BLE001
            fail(f"doctors:{doctor}", e)


HC_SEEN = os.path.join(os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state")),
                       "fleet-gauges", "hc-first-seen.json")
STREAKS = os.path.join(os.path.dirname(HC_SEEN), "streaks.json")
streaks = None  # key -> consecutive bad runs; loaded on first use, saved by main()


def next_streak(prev, bad):
    """Runs in a row that were bad: one more on a bad run, back to 0 on a good one."""
    return (prev or 0) + 1 if bad else 0


def streak(key, bad):
    global streaks
    if streaks is None:
        try:
            with open(STREAKS) as f:
                streaks = json.load(f)
        except (OSError, ValueError):
            streaks = {}  # a lost file restarts every streak at 1: one run late, never early
    streaks[key] = next_streak(streaks.get(key), bad)
    return streaks[key]


def save_streaks():
    if streaks is None:
        return
    try:
        os.makedirs(os.path.dirname(STREAKS), exist_ok=True)
        with open(STREAKS, "w") as f:
            json.dump(streaks, f)
    except OSError as e:
        fail("egress:streaks", e)


def cron_field(spec, lo, hi):
    """The values one cron field allows: `*`, a number, `a-b`, `*/n`, comma lists."""
    out = set()
    for part in spec.split(","):
        rng, _, step = part.partition("/")
        a, b = (lo, hi) if rng == "*" else (int(rng.split("-")[0]), int(rng.split("-")[-1]))
        out.update(range(a, b + 1, int(step) if step else 1))
    return out


def cron_next(schedule, after):
    """First minute strictly after `after` (UTC epoch) that a 5-field cron schedule fires."""
    mi, hr, dom, mon, dow = schedule.split()
    sets = (cron_field(mi, 0, 59), cron_field(hr, 0, 23), cron_field(dom, 1, 31),
            cron_field(mon, 1, 12), {d % 7 for d in cron_field(dow, 0, 7)})
    t = datetime.datetime.fromtimestamp(after, datetime.timezone.utc).replace(second=0, microsecond=0)
    for _ in range(60 * 24 * 370):
        t += datetime.timedelta(minutes=1)
        if (t.minute in sets[0] and t.hour in sets[1] and t.day in sets[2]
                and t.month in sets[3] and (t.isoweekday() % 7) in sets[4]):
            return t.timestamp()
    raise ValueError(f"cron schedule never fires: {schedule}")


def first_ping_due(c, seen):
    """When a `new` check's first ping is due: first seen + period (or next fire) + grace."""
    grace = c.get("grace") or 0
    if c.get("schedule") and (c.get("tz") or "UTC") == "UTC":
        return cron_next(c["schedule"], seen) + grace
    return seen + (c.get("timeout") or 0) + grace


def healthchecks():
    key = os.environ.get("HC_API_KEY")
    if not key:
        return
    try:
        checks = http("https://healthchecks.io/api/v3/checks/", extra={"X-Api-Key": key})["checks"]
        now = time.time()
        try:
            with open(HC_SEEN) as f:
                seen = json.load(f)
        except (OSError, ValueError):
            seen = {}
        for c in checks:
            slug, status = c.get("slug") or c.get("name", "?"), c.get("status")
            # The API has no creation time, so `new` is dated from when this script first
            # saw it; a ping later clears it (status leaves `new`).
            if status == "new":
                seen.setdefault(slug, now)
            else:
                seen.pop(slug, None)
            overdue = status == "down" or (status == "new" and now > first_ping_due(c, seen[slug]))
            gauge("hc_check_overdue", 1 if overdue else 0, slug=slug)
            gauge("hc_check_up", 1 if status in ("up", "grace") else 0, slug=slug)
            for s in HC_STATUSES:
                gauge("hc_check_status", 1 if status == s else 0, slug=slug, status=s)
            if c.get("last_ping"):
                gauge("hc_check_last_ping_age_seconds", now - iso_to_epoch(c["last_ping"]), slug=slug)
        os.makedirs(os.path.dirname(HC_SEEN), exist_ok=True)
        with open(HC_SEEN, "w") as f:
            json.dump(seen, f)
    except Exception as e:  # noqa: BLE001
        fail("healthchecks", e)


# A runner instance's Label carries its registered runner name, which never becomes a label
# value: every instance of one kind collapses into `org.nixos.<kind>-runner`.
RUNNER_LABEL = re.compile(r"^(org\.nixos\.(?:github|tart|gitlab)-runner)(?:-.+)?$")


def unit_series(units):
    """launchd-doctor `units` -> {label: (runs, last exit or None)}, runner instances merged."""
    out = {}
    for u in units:
        label = RUNNER_LABEL.sub(r"\1", u["label"])
        runs, code = out.get(label, (0, None))
        if str(u.get("runs", "")).isdigit():
            runs += int(u["runs"])
        m = re.match(r"-?\d+", str(u.get("lastExit", "")))
        if m and (code is None or abs(int(m.group())) > abs(code)):
            code = int(m.group())
        out[label] = (runs, code)
    return out


def launchd_doctor():
    exe = os.environ.get("LAUNCHD_DOCTOR")
    if not exe:
        return
    try:
        # A non-zero exit means findings, not failure: the JSON is complete either way.
        out = subprocess.run([exe, "--json"], capture_output=True, text=True, timeout=300)
        report = json.loads(out.stdout)
        for section, found in report["sections"].items():
            gauge("launchd_doctor_findings", len(found), section=section)
        gauge("launchd_doctor_ok", 1 if report["rc"] == 0 else 0)
        for label, (runs, code) in sorted(unit_series(report.get("units", [])).items()):
            gauge("launchd_unit_runs_total", runs, label=label)
            if code is not None:
                gauge("launchd_unit_last_exit", code, label=label)
    except Exception as e:  # noqa: BLE001
        fail("launchd-doctor", e)


# Fleet daemon binaries (ps ucomm) that should only ever run as a launchd job. A short
# allowlist, not "every process with PPID 1": most of macOS is that.
ORPHAN_KINDS = ["wireproxy", "sing-box", "ollama", "cloudflared", "gitlab-runner", "tart", "Runner.Listener"]


def parse_ps(text):
    """`ps -axo pid=,ppid=,ucomm=` -> [(pid, ppid, name)]."""
    out = []
    for line in text.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            out.append((int(parts[0]), int(parts[1]), parts[2].strip()))
    return out


def launchd_pids(text):
    """PIDs of the running jobs in one `launchctl print <domain>`'s services block."""
    pids, inside = set(), False
    for line in text.splitlines():
        s = line.strip()
        if s == "services = {":
            inside = True
        elif inside and s == "}":
            break
        elif inside and s.split(None, 1)[0].isdigit():
            pid = int(s.split(None, 1)[0])
            if pid > 0:
                pids.add(pid)
    return pids


def orphan_counts(procs, managed, kinds=ORPHAN_KINDS):
    """kind -> processes with that name, parent launchd, and no launchd job of their own."""
    counts = {k: 0 for k in kinds}
    for pid, ppid, name in procs:
        if name in counts and ppid == 1 and pid not in managed:
            counts[name] += 1
    return counts


def orphans():
    try:
        managed = set()
        for domain in ("system", f"gui/{os.getuid()}"):
            out = subprocess.run(["/bin/launchctl", "print", domain], capture_output=True, text=True, timeout=60)
            if out.returncode != 0:
                raise RuntimeError(f"launchctl print {domain} exited {out.returncode}")
            managed |= launchd_pids(out.stdout)
        if not managed:
            # An empty job table would make every daemon an "orphan": refuse, not report.
            raise RuntimeError("no launchd job PIDs parsed")
        ps = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,ucomm="], capture_output=True, text=True, timeout=60)
        for kind, n in orphan_counts(parse_ps(ps.stdout), managed).items():
            gauge("orphan_processes", n, kind=kind)
            gauge("orphan_processes_streak", streak(f"orphan:{kind}", n > 0), kind=kind)
    except Exception as e:  # noqa: BLE001
        fail("orphans", e)


def unpushed_points(report):
    """`unpushed-report --json` -> [(metric, value)], or raise when the counts cannot be trusted.

    No label at all: a repo or branch name is the operator's data. A git read that failed
    or an exempt file that exists but cannot be read (a Drive link that does not resolve)
    would make the counts wrong in opposite directions, so either is an error and no
    gauge, never a value."""
    rpo = report["rpo"]
    if rpo["exemptFile"] == "unreadable":
        raise RuntimeError("the RPO exempt file exists but cannot be read")
    if report["summary"]["gitErrors"]:
        raise RuntimeError(f"{report['summary']['gitErrors']} git read(s) failed")
    return [("unpushed_stale_items", rpo["staleItems"]), ("unpushed_exempt_items", rpo["exemptItems"])]


def claude_archive_points(status):
    """The archive's status.json -> [(metric, value, attrs)], or raise when it cannot be trusted.

    A profile that has never succeeded (lastSuccess null) is an error, not a missing series:
    the freshness rule reads NoData as OK, so silence would hide an archive that never ran."""
    out = []
    for profile, s in sorted(status["profiles"].items()):
        if not s.get("lastSuccess"):
            raise RuntimeError(f"profile {profile} has never archived successfully")
        out.append(("claude_state_archive_last_success_timestamp_seconds", s["lastSuccess"], {"profile": profile}))
    out.append(("claude_state_archive_total_bytes", status["destTotalBytes"], {}))
    if "destOnDiskBytes" in status:  # absent in a status.json written before 2026-12-04
        out.append(("claude_state_archive_on_disk_bytes", status["destOnDiskBytes"], {}))
    return out


def claude_archive():
    # Written by packages/claude-state-archive.py after every run; re-sent here hourly so a
    # stopped archive shows as an ageing timestamp, not a gap. Unset = not enabled on this host.
    path = os.environ.get("CLAUDE_ARCHIVE_STATUS", "")
    if not path:
        return
    try:
        with open(path) as f:
            status = json.load(f)
        for name, value, attrs in claude_archive_points(status):
            gauge(name, value, **attrs)
    except Exception as e:  # noqa: BLE001
        fail("claude-archive", e)


def unpushed():
    exe = os.environ.get("UNPUSHED_REPORT")
    if not exe:
        return
    try:
        # No remote probe: the gauge needs local refs only, and an hourly ls-remote per
        # remote would be network for nothing.
        out = subprocess.run([exe, "--json", "--no-remote-check"], capture_output=True, text=True, timeout=600)
        if out.returncode != 0:
            raise RuntimeError(f"unpushed-report exited {out.returncode}")
        for name, value in unpushed_points(json.loads(out.stdout)):
            gauge(name, value)
    except Exception as e:  # noqa: BLE001
        fail("unpushed", e)


# A neutral endpoint that answers 204 with no body: Google's connectivity check, the URL
# Android and ChromeOS probe captive portals with. It returns no IP, so the probe never
# learns the egress address. HTTPS, so a proxy cannot fake the 204.
EGRESS_PROBE_URL = "https://www.gstatic.com/generate_204"


def mail_cloak_listener(text, default_port=None):
    """mail-cloak's KEY=VALUE config -> its SOCKS5 URL (remote DNS). Only SOCKS_HOST and
    SOCKS_PORT are read; an absent SOCKS_HOST is loopback, and an absent SOCKS_PORT is
    default_port (the wg-egress `mail` listener's port, from Nix), or no URL without one."""
    vals = {}
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key, value = key.strip(), value.strip().strip("'\"")
        if key in ("SOCKS_HOST", "SOCKS_PORT") and value:
            vals[key] = value
    port = vals.get("SOCKS_PORT", default_port)
    if not port:
        return None  # the caller turns no URL into an `egress` error, never a 0
    return f"socks5h://{vals.get('SOCKS_HOST', '127.0.0.1')}:{port}"


def probe_verdict(returncode, stdout):
    """curl's exit code and `-w '%{http_code} %{time_total}'` -> (up, seconds or None).
    Up only on exit 0 AND exactly 204: a 200 is a portal or a proxy answering itself."""
    parts = stdout.split()
    if returncode != 0 or len(parts) != 2 or parts[0] != "204":
        return 0, None
    try:
        return 1, float(parts[1])
    except ValueError:
        return 0, None


def egress_targets():
    """instance -> proxy URL. An entry without a url, or a mail-cloak config that is missing
    or unreadable, is an `egress` error and no target, so it never reads as a 0. An
    on-demand entry is no target and no error: its listener exists only while it holds a
    lease."""
    targets = {}
    try:
        entries = json.loads(os.environ.get("EGRESS_WIREPROXY") or "{}")
    except ValueError as e:
        fail("egress:config", e)
        entries = {}
    sources = []
    for name, entry in sorted(entries.items()):
        if not isinstance(entry, dict):
            fail(f"egress:{name}", ValueError("entry is not an object"))
        elif entry.get("mode") != "always-on":
            continue  # on-demand: no listener outside a wg-lease slot
        elif entry.get("url"):
            targets[name] = entry["url"]  # the roster's listener: no conf to read
        else:
            fail(f"egress:{name}", ValueError("entry has no url"))
    if os.environ.get("EGRESS_MAIL_CLOAK_CONFIG"):
        default_port = os.environ.get("EGRESS_MAIL_CLOAK_DEFAULT_PORT")
        sources.append(("mail-cloak", os.environ["EGRESS_MAIL_CLOAK_CONFIG"],
                        lambda text: mail_cloak_listener(text, default_port)))
    for name, path, parse in sources:
        try:
            with open(path) as f:
                url = parse(f.read())
            if not url:
                raise ValueError("no listener")
            targets[name] = url
        except Exception as e:  # noqa: BLE001
            fail(f"egress:{name}", e)
    return targets


def egress():
    curl = os.environ.get("CURL", "curl")
    for name, url in egress_targets().items():
        try:
            # --noproxy '' so no inherited NO_PROXY can route around the proxy; curl's
            # stderr is dropped (it can name the listener), only code and time are read.
            out = subprocess.run([curl, "-s", "-o", "/dev/null", "-w", "%{http_code} %{time_total}",
                                  "--max-time", "20", "--noproxy", "", "--proxy", url, EGRESS_PROBE_URL],
                                 capture_output=True, text=True, timeout=30)
            up, seconds = probe_verdict(out.returncode, out.stdout)
        except subprocess.TimeoutExpired:
            up, seconds = 0, None
        except Exception as e:  # noqa: BLE001 — curl itself missing: an error, not a 0
            fail(f"egress:{name}:probe", e)
            continue
        gauge("egress_proxy_up", up, instance=name)
        gauge("egress_proxy_down_streak", streak(f"egress:{name}", not up), instance=name)
        if seconds is not None:
            gauge("egress_proxy_probe_seconds", seconds, instance=name)


def torrent_stack():
    """services.torrent.server's loopback daemons (TORRENT_STACK, service -> health URL). Up only on
    HTTP 200. No proxy handler: loopback must never be sent into a tunnel."""
    try:
        targets = json.loads(os.environ.get("TORRENT_STACK") or "{}")
    except ValueError as e:
        fail("torrent-stack:config", e)
        return
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for name, url in sorted(targets.items()):
        try:
            with opener.open(url, timeout=10) as resp:
                up = 1 if resp.status == 200 else 0
        except (urllib.error.URLError, OSError, ValueError):
            up = 0
        gauge("torrent_stack_up", up, service=name)
        gauge("torrent_stack_down_streak", streak(f"torrent-stack:{name}", not up), service=name)


CHECK_STATUS = {"CLEAN": 0, "FINDINGS": 1, "VACUOUS": 2}


def torrent_check_status(stdout):
    """0/1/2 from `torrent-stack-check --json`; an unknown status raises, never reads as 0."""
    return CHECK_STATUS[json.loads(stdout)["status"]]


def torrent_stack_check():
    exe = os.environ.get("TORRENT_STACK_CHECK")
    if not exe:
        return
    try:
        # Exit 1 (findings) and 2 (vacuous) carry a complete JSON verdict, like macos-drift.
        p = subprocess.run([exe, "--json"], capture_output=True, text=True, timeout=60)
        if p.returncode not in (0, 1, 2):
            raise RuntimeError(f"torrent-stack-check: exit {p.returncode}")
        gauge("torrent_stack_check_status", torrent_check_status(p.stdout))
    except Exception as e:  # noqa: BLE001
        fail("torrent-stack:check", e)


# The launcher's status dir: wg-egress-run's write_status (the nix-egress lego's
# packages/wg-egress-run.nix) writes $HOME/.local/state/wg-egress/status/<consumer>.
WG_STATUS_DIR = os.path.join(os.path.expanduser("~"), ".local", "state", "wg-egress", "status")


def wg_status(text):
    """One status line -> ("ok", gen) or ("render-invalid", None); anything else raises.
    `ok <epoch> gen=<link target|none>` or `render-invalid:<class> <epoch>`."""
    parts = text.split()
    if len(parts) == 3 and parts[0] == "ok" and parts[1].isdigit() and parts[2].startswith("gen="):
        return "ok", parts[2][len("gen="):]
    if len(parts) == 2 and parts[0].startswith("render-invalid:") and parts[1].isdigit():
        return "render-invalid", None
    raise ValueError("status line has an unknown shape")


def wg_points(consumers, statuses, current_gen):
    """consumer -> mode, consumer -> status text (None = no file), the current agenix link
    target (None = unknown) -> ([(metric, value, attrs)], [error keys]). Labels: consumer only."""
    points, errs = [], []
    for name, mode in sorted(consumers.items()):
        text = statuses.get(name)
        if text is None:
            if mode == "always-on":
                errs.append(f"{name}:missing")  # started never, or the file is gone: not a 0
            continue
        try:
            state, gen = wg_status(text)
        except ValueError:
            errs.append(f"{name}:status")
            continue
        points.append(("wg_render_failed", 1 if state != "ok" else 0, {"consumer": name}))
        if mode == "always-on" and state == "ok" and current_gen is not None:
            points.append(("wg_stale_generation", 1 if gen != current_gen else 0, {"consumer": name}))
    return points, errs


def agenix_link(path):
    """(present 1/0, link target or None). Reads the link and stats the directory only."""
    if not os.path.islink(path):
        return 0, None
    target = os.readlink(path)
    return (1 if os.path.isdir(path) else 0), target


def wg_and_agenix():
    current_gen = None
    secrets_dir = os.environ.get("AGENIX_SECRETS_DIR", "")
    if secrets_dir:
        try:
            present, current_gen = agenix_link(secrets_dir)
            gauge("agenix_link_present", present)
        except Exception as e:  # noqa: BLE001
            fail("agenix:link", e)
    try:
        consumers = json.loads(os.environ.get("WG_EGRESS") or "{}")
    except ValueError as e:
        fail("wg-egress:config", e)
        return
    statuses = {}
    for name in consumers:
        try:
            with open(os.path.join(WG_STATUS_DIR, name)) as f:
                statuses[name] = f.read()
        except FileNotFoundError:
            statuses[name] = None
        except OSError as e:
            fail(f"wg-egress:{name}", e)
    pts, errs = wg_points({n: m for n, m in consumers.items() if n in statuses}, statuses, current_gen)
    for name, value, attrs in pts:
        gauge(name, value, **attrs)
    for key in errs:
        fail(f"wg-egress:{key}", RuntimeError("no usable status"))


# wg-lease's state (the nix-egress lego's packages/wg-lease.nix): slots/<i> are the
# lock files, holders/<i> is `held|cooling <consumer> <pid> <epoch>`, rejections gets one
# `<epoch> <consumer>` line per exit 75. All non-secret by construction.
WG_LEASE_DIR = os.path.join(os.path.expanduser("~"), ".local", "state", "wg-egress")


def slot_busy(path):
    """True when someone holds the slot's flock. The same flock(2) util-linux flock takes;
    a missing file is a free slot and is never created here."""
    try:
        f = open(path, "rb")
    except FileNotFoundError:
        return False
    with f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        fcntl.flock(f, fcntl.LOCK_UN)
        return False


def wg_lease_points(slots, busy, holders, rejections, now):
    """slot count (from the roster), busy slot indices, slot index -> holder text, the
    rejection line count, now -> [(metric, value, attrs)]. A lease's age is per consumer
    (the oldest held lease), so no label set repeats; a cooling slot counts as held."""
    points = [("wg_slots_total", slots, {}),
              ("wg_slots_held", sum(1 for i in range(slots) if i in busy), {}),
              ("wg_lease_rejections_total", rejections, {})]
    ages = {}
    for i in sorted(busy):
        parts = (holders.get(i) or "").split()
        if len(parts) == 4 and parts[0] == "held" and parts[3].isdigit():
            ages[parts[1]] = max(ages.get(parts[1], 0), max(0, now - int(parts[3])))
    for consumer, age in sorted(ages.items()):
        points.append(("wg_lease_age_seconds", age, {"consumer": consumer}))
    return points


def wg_lease():
    raw = os.environ.get("WG_LEASE_SLOTS", "")
    if not raw:
        return
    try:
        slots = int(raw)
        busy = {i for i in range(slots) if slot_busy(os.path.join(WG_LEASE_DIR, "slots", str(i)))}
        holders = {}
        for i in busy:
            try:
                with open(os.path.join(WG_LEASE_DIR, "holders", str(i))) as f:
                    holders[i] = f.read()
            except FileNotFoundError:
                holders[i] = None
        try:
            with open(os.path.join(WG_LEASE_DIR, "rejections")) as f:
                rejections = sum(1 for line in f if line.strip())
        except FileNotFoundError:
            rejections = 0
    except Exception as e:  # noqa: BLE001
        fail("wg-egress:lease", e)
        return
    for name, value, attrs in wg_lease_points(slots, busy, holders, rejections, int(time.time())):
        gauge(name, value, **attrs)


def pages(url, tok):
    # Follow Link rel="next": the Dependabot alerts endpoint is cursor-paged and answers
    # HTTP 400 to `page=` (measured 2026-11-03); the other endpoints accept either.
    while url:
        items, hdrs = http(url, tok, "token", headers=True)
        yield from items
        url = next((part.split(";")[0].strip(" <>") for part in (hdrs.get("Link") or "").split(",")
                    if 'rel="next"' in part), None)


def count_pages(url, tok):
    return sum(1 for _ in pages(url, tok))


def time_machine():
    try:
        out = subprocess.run(["/usr/bin/tmutil", "destinationinfo"], capture_output=True, text=True, timeout=30)
        dests = sum(1 for line in out.stdout.splitlines() if line.startswith("ID"))
        gauge("mac_backup_destinations", dests)
        if dests:
            latest = subprocess.run(["/usr/bin/tmutil", "latestbackup"], capture_output=True, text=True, timeout=30)
            if latest.returncode != 0:
                # A failed read is not "no backup yet": report it instead of silently omitting the gauge.
                raise RuntimeError(f"tmutil latestbackup exited {latest.returncode}")
            stamp = os.path.basename(latest.stdout.strip())[:17]  # YYYY-MM-DD-HHMMSS
            if stamp:
                ts = time.mktime(time.strptime(stamp, "%Y-%m-%d-%H%M%S"))
                gauge("mac_backup_last_success_timestamp_seconds", ts)
    except Exception as e:  # noqa: BLE001
        fail("time-machine", e)


def terranix_drift():
    # The daily drift check's summary (packages/terranix-drift.nix), at the path the Nix
    # wrapper names. Re-sent every hour, so a stale run shows as an old last-run
    # timestamp instead of a gap. Each stack's `code` is the drift check's own
    # 0/1/2 = clean/drift/error class, so it is sent as-is rather than re-derived.
    path = os.environ.get("TERRANIX_DRIFT_SUMMARY", "")
    if not path or not os.path.exists(path):
        return
    try:
        with open(path) as f:
            summary = json.load(f)
        for s in summary["stacks"]:
            gauge("terranix_drift_status", s["code"], stack=s["stack"])
        gauge("terranix_drift_last_run_timestamp_seconds", summary["finished"])
    except Exception as e:  # noqa: BLE001
        fail("terranix-drift", e)


def drive_organize():
    # The weekly Drive audit's summary (packages/drive-organize-audit.nix): counts per rule
    # label only. Absent until the first run, and absent where the audit is off.
    path = os.environ.get("DRIVE_ORGANIZE_SUMMARY", "")
    if not path or not os.path.exists(path):
        return
    try:
        with open(path) as f:
            summary = json.load(f)
        for rule, n in summary["rules"].items():
            gauge("drive_organize_findings", n, rule=rule)
        gauge("drive_organize_status", summary["code"])
        gauge("drive_organize_last_run_timestamp_seconds", summary["finished"])
    except Exception as e:  # noqa: BLE001
        fail("drive-organize", e)


def pr_fix_watch():
    # The hourly red-PR watcher's summary (packages/pr-fix-watch.nix): counts only. Absent
    # until the first run, and absent where the watcher is off.
    path = os.environ.get("PR_FIX_WATCH_SUMMARY", "")
    if not path or not os.path.exists(path):
        return
    try:
        with open(path) as f:
            summary = json.load(f)
        for key in ("red", "handed", "held", "capped", "no_checkout", "errors"):
            gauge("pr_fix_watch_prs", summary[key], kind=key)
        gauge("pr_red_oldest_hours", summary["oldest_red_hours"])
        gauge("pr_fix_watch_last_run_timestamp_seconds", summary["finished"])
    except Exception as e:  # noqa: BLE001
        fail("pr-fix-watch", e)


def push():
    now = str(time.time_ns())
    metrics = {}
    for name, value, attrs in points:
        dp = {"asDouble": value, "timeUnixNano": now,
              "attributes": [{"key": k, "value": {"stringValue": v}} for k, v in attrs.items()]}
        metrics.setdefault(name, []).append(dp)
    body = {"resourceMetrics": [{
        "resource": {"attributes": [
            {"key": "service.name", "value": {"stringValue": "fleet-gauges"}},
            {"key": "deployment.environment", "value": {"stringValue": "operator-mac"}}]},
        "scopeMetrics": [{"metrics": [{"name": n, "gauge": {"dataPoints": d}} for n, d in metrics.items()]}],
    }]}
    auth = base64.b64encode(
        f"{os.environ['GRAFANA_OTLP_INSTANCE']}:{os.environ['GRAFANA_OTLP_TOKEN']}".encode()).decode()
    req = urllib.request.Request(f"{os.environ['GRAFANA_OTLP_ENDPOINT']}/v1/metrics",
                                 data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "Authorization": f"Basic {auth}"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.status


def brew_missing(kind, names, run):
    """The declared `kind` names brew no longer knows. `run(kind, names)` -> (rc, stderr).
    One batch call; brew fails the WHOLE batch on one unknown name, with no JSON (measured
    2026-12-28), so only a failed batch is retried per name. A per-name failure whose
    stderr is not brew's "no such name" message is an error, never a missing count."""
    if not names:
        return []
    rc, _ = run(kind, names)
    if rc == 0:
        return []
    missing = []
    for name in names:
        rc, err = run(kind, [name])
        if rc == 0:
            continue
        if not BREW_UNKNOWN.search(err or ""):
            raise RuntimeError(f"brew info --{kind} {name}: exit {rc}")
        missing.append(name)
    return missing


def brew_existence():
    exe, declared = os.environ.get("BREW"), os.environ.get("BREW_DECLARED")
    if not exe or not declared:
        return

    def run(kind, names):
        p = subprocess.run([exe, "info", "--json=v2", f"--{kind}", *names], capture_output=True,
                           text=True, timeout=300, env={**os.environ, "HOMEBREW_NO_AUTO_UPDATE": "1"})
        return p.returncode, p.stderr

    try:
        decl = json.loads(declared)
        for kind in ("formula", "cask"):
            names = decl.get(kind, [])
            missing = brew_missing(kind, names, run)
            gauge("brew_declared_total", len(names), kind=kind)
            gauge("brew_declared_missing", len(missing), kind=kind)
            if missing:
                print(f"fleet-gauges: brew: declared {kind} no longer available: {' '.join(missing)}", file=sys.stderr)
    except Exception as e:  # noqa: BLE001
        fail("brew", e)


def unactivated_point(status):
    """1 = the running system is not what the main checkout evaluates to; 0 = it is. A null
    runningMatchesFlake (no flake link, or the evaluation failed) is an error, never a 0."""
    match = status.get("runningMatchesFlake")
    if match is None:
        raise RuntimeError("activate --json: runningMatchesFlake is null")
    return 0 if match else 1


def macos_generation():
    exe = os.environ.get("ACTIVATE")
    if not exe:
        return
    try:
        env = {**os.environ, "PATH": NIX_PATH_DIRS + ":" + os.environ.get("PATH", "")}
        p = subprocess.run([exe, "--json"], capture_output=True, text=True, timeout=600, env=env)
        if p.returncode != 0:
            raise RuntimeError(f"activate --json: exit {p.returncode}")
        gauge("macos_generation_unactivated", unactivated_point(json.loads(p.stdout)))
    except Exception as e:  # noqa: BLE001
        fail("activate", e)


def outdated_counts(outdated, declared):
    """kind -> how many DECLARED names `brew outdated --json=v2` lists. A tap-qualified
    declared name (owner/tap/name) matches its last segment. Dependencies are not counted."""
    want = {k: {n.split("/")[-1] for n in declared.get(k, [])} for k in ("formula", "cask")}
    return {"formula": sum(1 for f in outdated.get("formulae", []) if f.get("name") in want["formula"]),
            "cask": sum(1 for c in outdated.get("casks", []) if c.get("name") in want["cask"])}


def mas_outdated_count(text):
    """App lines of `mas outdated`: `<id>  <name>  (<old> -> <new>)`."""
    return sum(1 for line in text.splitlines() if re.match(r"^\s*\d+\s+\S", line))


def brew_outdated():
    exe, declared, mas = os.environ.get("BREW"), os.environ.get("BREW_DECLARED"), os.environ.get("MAS")
    try:
        if exe and declared:
            p = subprocess.run([exe, "outdated", "--json=v2"], capture_output=True, text=True, timeout=300,
                               env={**os.environ, "HOMEBREW_NO_AUTO_UPDATE": "1"})
            if p.returncode != 0:
                raise RuntimeError(f"brew outdated: exit {p.returncode}")
            for kind, n in outdated_counts(json.loads(p.stdout), json.loads(declared)).items():
                gauge("brew_outdated", n, kind=kind)
        if mas:
            p = subprocess.run([mas, "outdated"], capture_output=True, text=True, timeout=300)
            if p.returncode != 0:
                raise RuntimeError(f"mas outdated: exit {p.returncode}")
            gauge("brew_outdated", mas_outdated_count(p.stdout), kind="mas")
    except Exception as e:  # noqa: BLE001
        fail("brew", e)


def drift_points(report):
    """(section, findings, unchecked) per macos-drift section. A skipped section is
    unchecked 1 with findings 0, never a clean 0/0."""
    return [(name, len(s.get("findings", [])), 1 if s.get("skipped") else 0)
            for name, s in sorted(report["sections"].items())]


def macos_drift():
    exe = os.environ.get("MACOS_DRIFT")
    if not exe:
        return
    try:
        # Exit 1 means findings, not failure: the JSON is complete either way.
        p = subprocess.run([exe, "--json"], capture_output=True, text=True, timeout=300)
        if p.returncode not in (0, 1):
            raise RuntimeError(f"macos-drift: exit {p.returncode}")
        for section, found, unchecked in drift_points(json.loads(p.stdout)):
            gauge("macos_drift_findings", found, section=section)
            gauge("macos_drift_unchecked", unchecked, section=section)
    except Exception as e:  # noqa: BLE001
        fail("macos-drift", e)


def errors_by_family(errs):
    # One point per `source` label: several "github:<owner>:<kind>" errors share the
    # label "github", and duplicate label sets in one push make Mimir reject all of it.
    out = {}
    for source, n in errs.items():
        family = source.split(":")[0]
        out[family] = out.get(family, 0) + n
    return out


def main():
    grafana_tokens()
    grafana_exposure()
    cloudflare_tokens()
    github()
    time_machine()
    terranix_drift()
    drive_organize()
    pr_fix_watch()
    healthchecks()
    launchd_doctor()
    orphans()
    unpushed()
    claude_archive()
    wg_and_agenix()
    wg_lease()
    egress()
    torrent_stack()
    torrent_stack_check()
    brew_existence()
    brew_outdated()
    macos_generation()
    macos_drift()
    save_streaks()
    doctors()
    by_family = errors_by_family(errors)
    for family in sorted(set(SOURCES) | set(by_family)):
        gauge("fleet_gauges_source_errors", by_family.get(family, 0), source=family)
    gauge("fleet_gauges_last_run_timestamp_seconds", time.time())
    status = push()
    print(f"fleet-gauges: pushed {len(points)} points, {sum(errors.values())} source errors, HTTP {status}")


if __name__ == "__main__":
    main()
