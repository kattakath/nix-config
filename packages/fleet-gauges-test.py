"""Tests fleet-gauges.py's pure parsers on synthetic fixtures (no network, no launchd).

Usage: python3 -I fleet-gauges-test.py <fleet-gauges.py>

Imports the script by path; it only reads the environment at import time, and main() is
never called. Labels are synthetic; the orphan fixture's PIDs and names mirror the live
2026-12-03 case (pid, ppid and process name only, never argv).
"""

import importlib.util
import sys

spec = importlib.util.spec_from_file_location("fleet_gauges", sys.argv[1])
fg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fg)
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


# ---- launchd_unit_runs_total / launchd_unit_last_exit ----------------------------
UNITS = [
    {"label": "org.nix-community.home.crashing-bot", "runs": "1036", "lastExit": "1", "state": "running"},
    {"label": "org.nix-community.home.fresh", "runs": "1", "lastExit": "(never exited)", "state": "running"},
    {"label": "org.nixos.github-runner-host-org-01", "runs": "2", "lastExit": "1", "state": "running"},
    {"label": "org.nixos.github-runner-host-org-02", "runs": "5", "lastExit": "0", "state": "running"},
    {"label": "org.nixos.tart-runner-some-vm", "runs": "3", "lastExit": "-15", "state": "running"},
    {"label": "org.nixos.gitlab-runner", "runs": "1", "lastExit": "78: EX_CONFIG", "state": "spawn scheduled"},
    {"label": "com.kattakath.sweep", "runs": "", "lastExit": "", "state": ""},
]
series = fg.unit_series(UNITS)
check("crash loop keeps its runs and exit", series["org.nix-community.home.crashing-bot"] == (1036, 1))
check("never exited -> no last exit", series["org.nix-community.home.fresh"] == (1, None))
check("github runner instances merge: runs summed, largest exit kept",
      series["org.nixos.github-runner"] == (7, 1))
check("tart runner collapses to its kind; a signal exit survives", series["org.nixos.tart-runner"] == (3, -15))
check("gitlab-runner label unchanged; leading integer of '78: EX_CONFIG'",
      series["org.nixos.gitlab-runner"] == (1, 78))
check("empty fields read as 0 runs and no exit", series["com.kattakath.sweep"] == (0, None))
check("no label value carries a runner instance name",
      not any(k.endswith(("-01", "-02", "some-vm")) for k in series))
check("one point per label (Mimir rejects a push with duplicate label sets)", len(series) == 6)

# ---- orphan_processes ----------------------------------------------------------
# The live shape of 2026-12-03: two wireproxy processes, both PPID 1; only one is a launchd
# job (the scrape-egress agent). The other, a mail-cloak wireproxy, is under no label.
SYSTEM = """system = {
\ttype = System
\tservices = {
\t\t       0      - \tcom.apple.example.idle
\t\t    1577      - \torg.nixos.ollama
\t\t   17515      - \torg.nixos.github-runner-host-org-01
\t}
\tendpoints = {
\t\t    2222      - \tnot.a.service.pid
\t}
}
"""
GUI = """gui/501 = {
\tservices = {
\t\t   12777    -15 \torg.nix-community.home.wireproxy-scrape-egress
\t\t    1787      - \torg.nixos.gitlab-runner
\t}
}
"""
PS = """    1     0 launchd
 1299     1 wireproxy
 1577     1 ollama
 1787     1 gitlab-runner
 2222     1 cloudflared
12777     1 wireproxy
17515     1 Runner.Listener
17600 17515 Runner.Worker
 4000   900 ollama
 4100     1 SomeVendorAgent
garbage line
"""
managed = fg.launchd_pids(SYSTEM) | fg.launchd_pids(GUI)
check("launchd_pids reads only the services block, skipping pid 0",
      managed == {1577, 17515, 12777, 1787})
procs = fg.parse_ps(PS)
check("parse_ps keeps well-formed rows only", len(procs) == 10 and procs[1] == (1299, 1, "wireproxy"))
counts = fg.orphan_counts(procs, managed)
check("today's case: the unlabelled wireproxy (PID 1299) is the one wireproxy orphan", counts["wireproxy"] == 1)
check("a PID listed outside `services` is not managed: that cloudflared counts", counts["cloudflared"] == 1)
check("a job pid (system or gui domain) is never an orphan",
      counts["ollama"] == 0 and counts["gitlab-runner"] == 0 and counts["Runner.Listener"] == 0)
check("a daemon binary under a non-launchd parent is not an orphan (ollama under pid 900)", counts["ollama"] == 0)
check("every kind gets a point, zero included; only allowlisted kinds",
      sorted(counts) == sorted(fg.ORPHAN_KINDS) and counts["tart"] == 0)

# ---- grafana_public_dashboards_total ------------------------------------------
# Response shape from Grafana 13.4.0 (commit 3148774c), and the live stack's
# (2026-12-03): an object, PublicDashboardListResponseWithPagination.
EMPTY_PD = {"publicDashboards": [], "totalCount": 0, "page": 1, "perPage": 1000}
ONE_PD = {"publicDashboards": [{"uid": "x", "dashboardUid": "y", "isEnabled": True}], "totalCount": 1,
          "page": 1, "perPage": 1000}
check("public dashboards: empty list -> 0", fg.public_dashboard_count(EMPTY_PD) == 0)
check("public dashboards: one item -> 1", fg.public_dashboard_count(ONE_PD) == 1)


def raises(f, *a):
    try:
        f(*a)
    except ValueError:
        return True
    return False


check("a wrong-shaped 200 body is an error, not a count (a bare array)", raises(fg.public_dashboard_count, []))
check("a wrong-shaped 200 body is an error, not a count (an error object)",
      raises(fg.public_dashboard_count, {"message": "x"}))
check("token expiry: an epoch string parses", fg.expiry_epoch("1803859200") == 1803859200.0)
check("token expiry: empty or non-positive is an error", raises(fg.expiry_epoch, "") and raises(fg.expiry_epoch, "0"))
check("no snapshot reader exists (D4 option b: a Viewer cannot see them all)",
      not any("snapshot" in n for n in dir(fg)))


def run_exposure(env, responder):
    """Run grafana_exposure() with a fake environment and http(); return (points, errors)."""
    fg.points.clear()
    fg.errors.clear()
    saved_env, saved_http = dict(fg.os.environ), fg.http
    fg.os.environ.update(env)
    fg.http = responder
    calls = []

    def recording(url, *a, **k):
        calls.append(url)
        return responder(url, *a, **k)
    fg.http = recording
    try:
        fg.grafana_exposure()
    finally:
        fg.os.environ.clear()
        fg.os.environ.update(saved_env)
        fg.http = saved_http
    return list(fg.points), dict(fg.errors), calls


def unauthorized(url, *a, **k):
    raise fg.urllib.error.HTTPError(url, 401, "Unauthorized", {}, None)


def ok(url, *a, **k):
    return EMPTY_PD


ENV = {"GRAFANA_URL": "https://stack.example", "GRAFANA_EXPOSURE_TOKEN": "t",
       "GRAFANA_EXPOSURE_EXPIRY": "1803859200", "GRAFANA_EXPOSURE_ITEM": "item:name"}
pts, errs, calls = run_exposure(ENV, unauthorized)
check("401: no count is emitted (never a false 0)", not any(p[0] == "grafana_public_dashboards_total" for p in pts))
check("401: counted as a grafana-exposure error", fg.errors_by_family(errs) == {"grafana-exposure": 1})
pts, errs, calls = run_exposure(dict(ENV, GRAFANA_EXPOSURE_TOKEN=""), unauthorized)
check("no token yet: an error, no point, no request",
      not pts and not calls and fg.errors_by_family(errs) == {"grafana-exposure": 1})
pts, errs, calls = run_exposure(ENV, ok)
check("empty list: an explicit 0, no error",
      ("grafana_public_dashboards_total", 0.0, {}) in pts and not errs)
check("expiry gauge carries the Keychain item name and provider grafana",
      ("fleet_credential_expiry_timestamp_seconds", 1803859200.0,
       {"credential": "item:name", "provider": "grafana"}) in pts)
check("the only request is the public-dashboards list (no snapshots request)",
      len(calls) == 1 and "/api/dashboards/public-dashboards" in calls[0])
pts, errs, calls = run_exposure(dict(ENV, GRAFANA_EXPOSURE_EXPIRY=""), ok)
check("missing expiry: the count still ships, the expiry is an error",
      ("grafana_public_dashboards_total", 0.0, {}) in pts and fg.errors_by_family(errs) == {"grafana-exposure": 1})
check("grafana-exposure is its own error family (not merged into grafana)",
      "grafana-exposure" in fg.SOURCES and fg.errors_by_family({"grafana-exposure:x": 1}) == {"grafana-exposure": 1})

# ---- egress_proxy_up -----------------------------------------------------------
check("mail-cloak: absent keys -> loopback and the Nix-given default port",
      fg.mail_cloak_listener("MSMTP_ACCOUNT=x\n", "40001") == "socks5h://127.0.0.1:40001")
check("mail-cloak: absent SOCKS_PORT and no default -> no URL (an egress error, never a 0)",
      fg.mail_cloak_listener("MSMTP_ACCOUNT=x\n") is None)
check("mail-cloak: quoted SOCKS_PORT, other keys ignored",
      fg.mail_cloak_listener("SOCKS_HOST=127.0.0.1\nSOCKS_PORT=\"40003\"\nWIREPROXY_CONFIG=/x\n")
      == "socks5h://127.0.0.1:40003")
check("204 on exit 0 -> up with its time", fg.probe_verdict(0, "204 0.4123") == (1, 0.4123))
check("200 is not up (a portal or the proxy answering itself)", fg.probe_verdict(0, "200 0.1") == (0, None))
check("curl failure (proxy refused) -> down", fg.probe_verdict(7, "000 0.0") == (0, None))
check("garbage output -> down", fg.probe_verdict(0, "") == (0, None))

import fcntl  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import tempfile  # noqa: E402

with tempfile.TemporaryDirectory() as d:
    mc = os.path.join(d, "mail-cloak-config")
    with open(mc, "w") as f:
        f.write("SOCKS_PORT=40003\n")
    os.environ["EGRESS_WIREPROXY"] = json.dumps({
        # A retired hand-placed-conf entry shape: no url, so an error; the path is never opened.
        "c-legacy": {"mode": "always-on", "config": os.path.join(d, "absent.conf")},
        # wg-egress consumers: the URL comes from Nix.
        "d-roster": {"mode": "always-on", "url": "socks5h://127.0.0.1:40004"},
        "e-lease": {"mode": "on-demand", "url": "http://127.0.0.1:40005"},
        "f-bad": "not-an-object",
    })
    os.environ["EGRESS_MAIL_CLOAK_CONFIG"] = mc
    fg.errors.clear()
    targets = fg.egress_targets()
    check("a roster URL and mail-cloak's config are targets; an on-demand consumer is not",
          targets == {"d-roster": "socks5h://127.0.0.1:40004", "mail-cloak": "socks5h://127.0.0.1:40003"})
    check("an entry with no url and a malformed entry: two egress errors",
          fg.errors_by_family(fg.errors) == {"egress": 2})
    os.environ["EGRESS_MAIL_CLOAK_CONFIG"] = os.path.join(d, "absent-mail-cloak")
    fg.errors.clear()
    fg.egress_targets()
    check("a missing mail-cloak config is one more egress error, never a 0",
          fg.errors_by_family(fg.errors) == {"egress": 3} and "egress:mail-cloak" in fg.errors)
    check("an on-demand consumer is neither a target nor an error (no lease, no listener)",
          not any(k.startswith("egress:e-lease") for k in fg.errors))
    check("egress is a declared error family", "egress" in fg.SOURCES)

# ---- torrent_stack_up / torrent_stack_down_streak --------------------------------
import http.server  # noqa: E402
import socket  # noqa: E402
import threading  # noqa: E402


class _Ok(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        self.send_response(200 if self.path == "/ping" else 503)
        self.end_headers()

    def log_message(self, format, *args):  # noqa: A002 — the base class's own name
        pass


srv = http.server.HTTPServer(("127.0.0.1", 0), _Ok)
threading.Thread(target=srv.serve_forever, daemon=True).start()
with socket.socket() as s:  # a port nothing listens on
    s.bind(("127.0.0.1", 0))
    dead = s.getsockname()[1]
up_port = srv.server_address[1]
os.environ["TORRENT_STACK"] = json.dumps({
    "a-up": f"http://127.0.0.1:{up_port}/ping",
    "b-503": f"http://127.0.0.1:{up_port}/other",
    "c-refused": f"http://127.0.0.1:{dead}/ping",
})
os.environ["HTTP_PROXY"] = "http://127.0.0.1:1"  # must be ignored: loopback never proxied
fg.points.clear(); fg.errors.clear(); fg.streaks = {}
fg.torrent_stack()
T = {(n, a["service"]): v for n, v, a in fg.points}
check("torrent stack: 200 -> up 1; 503 and refused -> 0",
      (T[("torrent_stack_up", "a-up")], T[("torrent_stack_up", "b-503")],
       T[("torrent_stack_up", "c-refused")]) == (1, 0, 0))
check("torrent stack: down streak counts the failures only",
      T[("torrent_stack_down_streak", "a-up")] == 0 and T[("torrent_stack_down_streak", "c-refused")] == 1)
check("torrent stack: a down service is a 0, not an error", not fg.errors)
os.environ["TORRENT_STACK"] = "{not json"
fg.torrent_stack()
check("torrent stack: bad config is an error, never a 0",
      fg.errors_by_family(fg.errors) == {"torrent-stack": 1})
check("torrent-stack is a declared error family", "torrent-stack" in fg.SOURCES)
del os.environ["HTTP_PROXY"], os.environ["TORRENT_STACK"]
srv.shutdown()

# ---- wg_render_failed / wg_stale_generation / agenix_link_present ----------------
# Status lines in the launcher's own format (write_status in wg-egress-run.nix).
GEN = "/synthetic/agenix.d/7"
check("status: ok line -> its generation", fg.wg_status(f"ok 1800000000 gen={GEN}\n") == ("ok", GEN))
check("status: ok with no link at render time -> gen none", fg.wg_status("ok 1800000000 gen=none") == ("ok", "none"))
check("status: render-invalid:<class> -> failed, the class never returned",
      fg.wg_status("render-invalid:endpoints-syntax 1800000000\n") == ("render-invalid", None))
check("status: garbage, an empty file or a missing epoch raise",
      raises(fg.wg_status, "") and raises(fg.wg_status, "ok gen=x") and raises(fg.wg_status, "weird 1 2"))

CONSUMERS = {"scrape-a": "always-on", "scrape-b": "always-on", "scrape-c": "always-on",
             "torrent": "always-on", "mail": "on-demand", "late": "always-on", "junk": "always-on"}
STATUSES = {"scrape-a": f"ok 1800000000 gen={GEN}\n",
            "scrape-b": "ok 1800000000 gen=/synthetic/agenix.d/6\n",
            "scrape-c": "render-invalid:label 1800000000\n",
            "torrent": "ok 1800000000 gen=none\n",
            "mail": None, "late": None, "junk": "half a line"}
pts, errs = fg.wg_points(CONSUMERS, STATUSES, GEN)
P = {(n, a["consumer"]): v for n, v, a in pts}
check("render ok -> wg_render_failed 0; render-invalid -> 1",
      P[("wg_render_failed", "scrape-a")] == 0 and P[("wg_render_failed", "scrape-c")] == 1)
check("same generation -> not stale; an older one -> stale; gen=none against a live link -> stale",
      P[("wg_stale_generation", "scrape-a")] == 0 and P[("wg_stale_generation", "scrape-b")] == 1
      and P[("wg_stale_generation", "torrent")] == 1)
check("a failed render gets no stale point (it rendered nothing)", ("wg_stale_generation", "scrape-c") not in P)
check("an on-demand consumer never leased: no point, no error",
      not any(c == "mail" for _, c in P) and not any(e.startswith("mail") for e in errs))
check("an always-on consumer with no status or a bad one: an error each, never a 0",
      sorted(errs) == ["junk:status", "late:missing"] and not any(c in ("late", "junk") for _, c in P))
check("labels are the consumer only (no class, host or path)", all(set(a) == {"consumer"} for _, _, a in pts))
pts, errs = fg.wg_points(CONSUMERS, STATUSES, None)
check("unknown current generation -> no stale point at all", not any(n == "wg_stale_generation" for n, _, _ in pts))
check("wg-egress and agenix are declared error families", "wg-egress" in fg.SOURCES and "agenix" in fg.SOURCES)

with tempfile.TemporaryDirectory() as d:
    gen_dir = os.path.join(d, "agenix.d", "3")
    os.makedirs(gen_dir)
    link = os.path.join(d, "agenix")
    os.symlink(gen_dir, link)
    check("agenix link to an existing generation -> present, with its target", fg.agenix_link(link) == (1, gen_dir))
    dangling = os.path.join(d, "dangling")
    os.symlink(os.path.join(d, "agenix.d", "9"), dangling)
    check("a dangling link -> 0 (agenix removed the generation it names)", fg.agenix_link(dangling)[0] == 0)
    check("no link at all -> 0, no target", fg.agenix_link(os.path.join(d, "absent")) == (0, None))
    check("a plain directory is not agenix's link -> 0", fg.agenix_link(gen_dir) == (0, None))

# ---- wg-lease: wg_slots_total / wg_slots_held / wg_lease_age_seconds / rejections --
# Holder lines in wg-lease's own format (packages/wg-lease.nix start/release).
NOW = 1800000600
pts = fg.wg_lease_points(3, {0, 2}, {0: "held mail 4242 1800000000\n", 2: "cooling mail 4343 1800000500\n"}, 5, NOW)
P = {(n, a.get("consumer")): v for n, v, a in pts}
check("lease: slots total from the roster, held counts cooling too",
      P[("wg_slots_total", None)] == 3 and P[("wg_slots_held", None)] == 2)
check("lease: age only for a held (not cooling) slot", P[("wg_lease_age_seconds", "mail")] == 600)
check("lease: rejections passed through as the counter", P[("wg_lease_rejections_total", None)] == 5)
pts = fg.wg_lease_points(2, {0, 1}, {0: "held scrape-b 1 1800000000", 1: "held scrape-b 2 1800000300"}, 0, NOW)
ages = [(a, v) for n, v, a in pts if n == "wg_lease_age_seconds"]
check("lease: one age point per consumer (the oldest), so no label set repeats",
      ages == [({"consumer": "scrape-b"}, 600)])
pts = fg.wg_lease_points(2, {1}, {1: None}, 0, NOW)
check("lease: a busy slot with no holder file counts held, no age, no error",
      dict(((n, v) for n, v, a in pts if not a))["wg_slots_held"] == 1
      and not any(n == "wg_lease_age_seconds" for n, _, _ in pts))
check("lease: a busy slot past the slot count is ignored (count shrank)",
      dict(((n, v) for n, v, a in fg.wg_lease_points(1, {0, 3}, {}, 0, NOW) if not a))["wg_slots_held"] == 1)

with tempfile.TemporaryDirectory() as d:
    slot = os.path.join(d, "0")
    check("lease: a missing slot file is free, and the probe does not create it",
          fg.slot_busy(slot) is False and not os.path.exists(slot))
    open(slot, "w").close()
    check("lease: an unlocked slot file is free", fg.slot_busy(slot) is False)
    with open(slot) as holder:
        fcntl.flock(holder, fcntl.LOCK_EX)
        check("lease: a slot another descriptor holds is busy", fg.slot_busy(slot) is True)
    check("lease: freed once the holder closes", fg.slot_busy(slot) is False)

check("streak: a bad run counts up from nothing", fg.next_streak(None, True) == 1)
check("streak: the second bad run in a row is 2 (the rule's line)", fg.next_streak(1, True) == 2)
check("streak: a good run resets to 0", fg.next_streak(5, False) == 0)

# ---- unpushed_stale_items / unpushed_exempt_items -------------------------------
# The `unpushed-report --json` shape (packages/unpushed-report.py): summary + rpo.
def report(exempt_file="ok", git_errors=0):
    return {"summary": {"gitErrors": git_errors},
            "rpo": {"exemptFile": exempt_file, "staleItems": 2, "exemptItems": 8},
            "repos": [{"repo": "example/repo", "branches": [{"name": "main"}]}]}


def raises_runtime(f, *a):
    try:
        f(*a)
    except RuntimeError:
        return True
    return False


up = fg.unpushed_points(report())
check("unpushed: stale and exempt counts, nothing else", up == [("unpushed_stale_items", 2), ("unpushed_exempt_items", 8)])
check("unpushed: an absent exempt file is fine (nothing exempt)", fg.unpushed_points(report("absent"))[0][1] == 2)
check("unpushed: an unreadable exempt file is an error, never a count", raises_runtime(fg.unpushed_points, report("unreadable")))
check("unpushed: a failed git read is an error, never a count", raises_runtime(fg.unpushed_points, report(git_errors=1)))
check("unpushed is a declared error family", "unpushed" in fg.SOURCES)

ARCH = {"profiles": {"work": {"lastSuccess": 1800000100.0}, "personal": {"lastSuccess": 1800000000.0}},
        "destTotalBytes": 12345, "updated": 1800000200.0}
pts = fg.claude_archive_points(ARCH)
check("claude archive: one timestamp per profile (label = profile name only) + the total bytes",
      pts == [("claude_state_archive_last_success_timestamp_seconds", 1800000000.0, {"profile": "personal"}),
              ("claude_state_archive_last_success_timestamp_seconds", 1800000100.0, {"profile": "work"}),
              ("claude_state_archive_total_bytes", 12345, {})])
pts = fg.claude_archive_points(dict(ARCH, destOnDiskBytes=4096))
check("claude archive: destOnDiskBytes, when present, is the on-disk gauge",
      pts[-1] == ("claude_state_archive_on_disk_bytes", 4096, {}))
never = {"profiles": {"personal": {"lastSuccess": None}}, "destTotalBytes": 0}
check("claude archive: a profile that never succeeded is an error, never a missing series",
      raises_runtime(fg.claude_archive_points, never))
check("claude-archive is a declared error family", "claude-archive" in fg.SOURCES)

# ---- brew_declared_missing: a stub `brew info` (no Homebrew in the sandbox) ----------
KNOWN = {"formula": {"jq", "git"}, "cask": {"firefox"}}


def stub_brew(calls, broken=()):
    def run(kind, names):
        calls.append((kind, tuple(names)))
        if any(n in broken for n in names):
            return 1, "Error: Failed to download the API (network down)"
        unknown = [n for n in names if n not in KNOWN[kind]]
        if not unknown:
            return 0, ""
        msg = (f'Error: No available formula with the name "{unknown[0]}".' if kind == "formula"
               else f"Error: Cask '{unknown[0]}' is unavailable: No Cask with this name exists.")
        return 1, msg
    return run


calls = []
check("brew: all known -> none missing, ONE batch call",
      fg.brew_missing("formula", ["jq", "git"], stub_brew(calls)) == [] and len(calls) == 1)
calls = []
check("brew: a deleted formula is named, others not (batch then per name)",
      fg.brew_missing("formula", ["jq", "gone", "git"], stub_brew(calls)) == ["gone"] and len(calls) == 4)
check("brew: a deleted cask is named from the cask message",
      fg.brew_missing("cask", ["firefox", "renamed-cask"], stub_brew([])) == ["renamed-cask"])
check("brew: no declared names -> no call at all", fg.brew_missing("cask", [], stub_brew(calls := [])) == [] and calls == [])
check("brew: a failure that is not 'no such name' is an error, never a missing count",
      raises_runtime(fg.brew_missing, "formula", ["jq", "flaky"], stub_brew([], broken={"flaky"})))
check("brew is a declared error family", "brew" in fg.SOURCES)

# ---- macos_generation_unactivated: activate --json's runningMatchesFlake ------------
check("unactivated: the running system matches the main checkout -> 0",
      fg.unactivated_point({"runningMatchesFlake": True}) == 0)
check("unactivated: it differs -> 1", fg.unactivated_point({"runningMatchesFlake": False}) == 1)
check("unactivated: null (no flake link or a failed eval) is an error, never 0",
      raises_runtime(fg.unactivated_point, {"runningMatchesFlake": None}))
check("unactivated: an absent field is an error too", raises_runtime(fg.unactivated_point, {}))
check("activate is a declared error family", "activate" in fg.SOURCES)

# ---- brew_outdated ------------------------------------------------------------------
OUTDATED = {"formulae": [{"name": "wget"}, {"name": "ada-url"}, {"name": "tapped"}],
            "casks": [{"name": "bruno"}, {"name": "undeclared-cask"}]}
DECLARED = {"formula": ["wget", "owner/tap/tapped", "jq"], "cask": ["bruno", "firefox"]}
check("outdated: declared names only; a dependency is not counted, a tap name matches its tail",
      fg.outdated_counts(OUTDATED, DECLARED) == {"formula": 2, "cask": 1})
check("outdated: nothing declared -> 0 per kind", fg.outdated_counts(OUTDATED, {}) == {"formula": 0, "cask": 0})
check("mas outdated: one per app line, warnings ignored",
      fg.mas_outdated_count("1295203466  Windows App  (11.4.5 -> 11.4.6)\nWarning: something\n") == 1)
check("mas outdated: empty output -> 0", fg.mas_outdated_count("") == 0)

# ---- macos_drift ----------------------------------------------------------------------
DRIFT = {"rc": 1, "sections": {
    "hm": {"examined": 190, "findings": [{"kind": "overwritten", "path": "~/.x"}], "skipped": None},
    "firewall": {"examined": 0, "findings": [], "skipped": "socketfilterfw --listapps exited 1"},
    "defaults": {"examined": 57, "findings": [], "walls": [{"domain": "d", "key": "k"}], "skipped": None},
}}
check("drift: findings and unchecked per section, sorted",
      fg.drift_points(DRIFT) == [("defaults", 0, 0), ("firewall", 0, 1), ("hm", 1, 0)])
check("drift: a wall is not a finding", fg.drift_points(DRIFT)[0][1] == 0)
check("torrent check status: CLEAN 0, FINDINGS 1, VACUOUS 2",
      [fg.torrent_check_status('{"status": "%s", "findings": []}' % s) for s in ("CLEAN", "FINDINGS", "VACUOUS")] == [0, 1, 2])
try:
    fg.torrent_check_status('{"status": "WAT"}')
    check("torrent check status: an unknown status is an error, never 0", False)
except KeyError:
    check("torrent check status: an unknown status is an error, never 0", True)
check("macos-drift is a declared error family", "macos-drift" in fg.SOURCES)

if failures:
    print(f"\n{len(failures)} failure(s)")
    sys.exit(1)
print("\nfleet-gauges parsers: all checks passed")
