"""Tests torrent-stack-check.py on a fixture ini and stub Prowlarr, Radarr, Sonarr and
qBittorrent HTTP servers (plus a fixture Jackett ServerConfig.json).

Usage: python3 -I torrent-stack-check-test.py <torrent-stack-check.py> <fleet-doctor SKILL.md>

Each finding class has a negative control: a fixture that breaks only that key. A parser that
matches nothing would read every fixture as clean, so the clean case is paired with the
broken ones.
"""

import contextlib
import importlib.util
import io
import json
import os
import re
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

spec = importlib.util.spec_from_file_location("tsc", sys.argv[1])
tsc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tsc)
SKILL = sys.argv[2]

LANE, KEY = 31337, "k3y-DO-NOT-LEAK-0123456789"
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


INI = {
    "BitTorrent": {"Session\\ProxyPeerConnections": "true", "Session\\DHTEnabled": "false",
                   "Session\\PeXEnabled": "false", "Session\\LSDEnabled": "false",
                   "Session\\AnonymousModeEnabled": "true"},
    "Network": {"Proxy\\Type": "SOCKS5", "Proxy\\IP": "127.0.0.1", "Proxy\\Port": str(LANE),
                "Proxy\\Profiles\\BitTorrent": "true", "Proxy\\Profiles\\Misc": "true",
                "Proxy\\Profiles\\RSS": "true", "Proxy\\HostnameLookupEnabled": "true",
                "PortForwardingEnabled": "false"},
    "WebUI": {"Address": "127.0.0.1", "Password_PBKDF2": '"@ByteArray(abc==:def==)"'},
}
HOST = {"proxyEnabled": True, "proxyType": "socks5", "proxyHostname": "127.0.0.1",
        "proxyPort": LANE, "proxyBypassLocalAddresses": True, "bindAddress": "127.0.0.1",
        "analyticsEnabled": False}


def ini_text(**over):
    """INI with `section|key` overrides; a None value deletes the key."""
    data = {s: dict(k) for s, k in INI.items()}
    for sk, v in over.items():
        s, k = sk.split("|")
        if v is None:
            data[s].pop(k, None)
        else:
            data[s][k] = v
    return "".join(f"[{s}]\n" + "".join(f"{k}={v}\n" for k, v in kv.items()) for s, kv in data.items())


class Stub(BaseHTTPRequestHandler):
    host = HOST
    seen = []  # (path, key header) per request

    def do_GET(self):  # noqa: N802
        Stub.seen.append((self.path, self.headers.get("X-Api-Key")))
        ok = self.path == "/api/v1/config/host" and self.headers.get("X-Api-Key") == KEY
        body = json.dumps(Stub.host if ok else {"error": "Unauthorized"}).encode()
        self.send_response(200 if ok else 401)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


srv = HTTPServer(("127.0.0.1", 0), Stub)
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]
tmp = tempfile.mkdtemp(prefix="tsc-test.")


def write(name, text):
    p = os.path.join(tmp, name)
    with open(p, "w") as f:
        f.write(text)
    return p


PCFG = write("config.xml", f"<Config><ApiKey>{KEY}</ApiKey></Config>")


def run(ini=None, host=None, kind="socks5-udp", lane=LANE, extra=(), pcfg=PCFG, **over):
    Stub.host = host or HOST
    Stub.seen = []
    ini_path = ini or write("q.ini", ini_text(**over))
    argv = ["--json", "--ini", ini_path, "--prowlarr-config", pcfg, "--prowlarr-port", str(PORT),
            "--webui-port", "8080", "--lane-kind", kind, *extra]
    if lane is not None:
        argv += ["--lane-port", str(lane)]
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = tsc.main(argv)
    return rc, json.loads(out.getvalue()), out.getvalue()


def classes(rep):
    return {f["class"] for f in rep["findings"]}


def test_clean_fixture_exit0():
    rc, rep, _ = run()
    check("clean fixture: CLEAN, exit 0, no findings", (rc, rep["status"], rep["findings"]) == (0, "CLEAN", []))


def test_webui_star_bind_is_finding():
    rc, rep, _ = run(**{"WebUI|Address": "*"})
    check("WebUI Address=*: WEBUI-NOT-LOOPBACK, exit 1", rc == 1 and classes(rep) == {"WEBUI-NOT-LOOPBACK"})
    rc, rep, _ = run(**{"WebUI|Address": None})
    check("WebUI Address absent (defaults to *): WEBUI-NOT-LOOPBACK", classes(rep) == {"WEBUI-NOT-LOOPBACK"})


def test_prowlarr_proxy_wrong_port_is_finding():
    rc, rep, _ = run(host={**HOST, "proxyPort": LANE + 1})
    check("Prowlarr proxy on another port: PROWLARR-PORT-DRIFT, exit 1",
          rc == 1 and classes(rep) == {"PROWLARR-PORT-DRIFT"})
    check("PROWLARR-PORT-DRIFT detail names both ports",
          rep["findings"][0]["detail"] == f"db :{LANE + 1}, roster :{LANE}")


def test_missing_ini_is_vacuous():
    rc, rep, _ = run(ini=os.path.join(tmp, "absent.ini"))
    check("missing ini: VACUOUS, exit 2, no findings", (rc, rep["status"], rep["findings"]) == (2, "VACUOUS", []))
    rc, rep, _ = run(ini=write("empty.ini", "no section header\n"))
    check("unparseable ini: VACUOUS, never clean", (rc, rep["status"]) == (2, "VACUOUS"))
    rc, rep, _ = run(ini=os.path.join(tmp, "absent.ini"), extra=["--ini-only"])
    check("missing ini with --ini-only: still VACUOUS (the start gate refuses)", rc == 2)


def test_ini_only_makes_no_http():
    rc, rep, _ = run(extra=["--ini-only"])
    check("--ini-only: CLEAN with 0 requests", (rc, rep["status"], len(Stub.seen)) == (0, "CLEAN", 0))
    run()
    check("without --ini-only the stub is called once, with the key in its header",
          Stub.seen == [("/api/v1/config/host", KEY)])


def test_ini_classes_each_fire():
    cases = {
        "NO-SOCKS5-PROXY": {"Network|Proxy\\Type": "HTTP"},
        "NOT-LOOPBACK-PROXY": {"Network|Proxy\\IP": "10.0.0.1"},
        "AUTH-ON": {"Network|Proxy\\AuthEnabled": "true"},
        "BT-NOT-PROXIED": {"Network|Proxy\\Profiles\\BitTorrent": "false"},
        "MISC-NOT-PROXIED": {"Network|Proxy\\Profiles\\Misc": None},
        "RSS-NOT-PROXIED": {"Network|Proxy\\Profiles\\RSS": "false"},
        "PEERS-NOT-PROXIED": {"BitTorrent|Session\\ProxyPeerConnections": "false"},
        "LOCAL-DNS": {"Network|Proxy\\HostnameLookupEnabled": "false"},
        "PORT-MAPPING-ON": {"Network|PortForwardingEnabled": None},
        "LSD-ON": {"BitTorrent|Session\\LSDEnabled": None},
        "ANONYMOUS-MODE-OFF": {"BitTorrent|Session\\AnonymousModeEnabled": "false"},
        "CREDENTIAL-KEY-PRESENT": {"Network|Proxy\\Password": "x"},
        "WEBUI-TEMP-PASSWORD": {"WebUI|Password_PBKDF2": None},
    }
    for cls, over in cases.items():
        rc, rep, _ = run(extra=["--ini-only"], **over)
        check(f"{cls}: the only finding, exit 1", rc == 1 and classes(rep) == {cls})
    rc, rep, _ = run(extra=["--ini-only"], **{"Network|Proxy\\Port": str(LANE + 1)})
    check("PORT-DRIFT keeps E15's detail form",
          rep["findings"][0] == {"class": "PORT-DRIFT", "detail": f"ini :{LANE + 1}, roster :{LANE}"})
    rc, rep, _ = run(extra=["--ini-only"], **{"Network|Proxy\\Username": "u"})
    check("CREDENTIAL-KEY-PRESENT names the key, never a value",
          rep["findings"][0]["detail"] == "Proxy\\Username")


def test_dht_pex_only_off_a_udp_lane():
    over = {"BitTorrent|Session\\DHTEnabled": "true", "BitTorrent|Session\\PeXEnabled": None}
    rc, rep, _ = run(kind="socks5-udp", **over)
    check("socks5-udp lane: DHT/PEX are not checked", rc == 0)
    rc, rep, _ = run(kind="socks5", **over)
    check("CONNECT-only lane: DHT-ON and PEX-ON", classes(rep) == {"DHT-ON", "PEX-ON"})
    rc, rep, _ = run(kind="", **over)
    check("unread lane kind counts as CONNECT-only", classes(rep) == {"DHT-ON", "PEX-ON"})


def test_prowlarr_classes_each_fire():
    cases = {
        "PROWLARR-NO-PROXY": {"proxyEnabled": False},
        "PROWLARR-NOT-SOCKS5": {"proxyType": "http"},
        "PROWLARR-NOT-LOOPBACK-PROXY": {"proxyHostname": "example.invalid"},
        "PROWLARR-LOCAL-VIA-PROXY": {"proxyBypassLocalAddresses": False},
        "PROWLARR-NOT-LOOPBACK": {"bindAddress": "*"},
        "PROWLARR-ANALYTICS-ON": {"analyticsEnabled": True},
    }
    for cls, over in cases.items():
        rc, rep, _ = run(host={**HOST, **over})
        check(f"{cls}: the only finding, exit 1", rc == 1 and classes(rep) == {cls})


def test_prowlarr_api_down_and_absent_config():
    rc, rep, _ = run(pcfg=write("nokey.xml", "<Config/>"))
    check("config.xml without a key: PROWLARR-API-DOWN", classes(rep) == {"PROWLARR-API-DOWN"})
    other = write("wrongkey.xml", "<Config><ApiKey>wrong</ApiKey></Config>")
    rc, rep, _ = run(pcfg=other)
    check("a key the API refuses: PROWLARR-API-DOWN", classes(rep) == {"PROWLARR-API-DOWN"})
    rc, rep, _ = run(pcfg=os.path.join(tmp, "absent.xml"))
    check("absent Prowlarr config: VACUOUS, not clean, not a finding",
          (rc, rep["status"], rep["findings"]) == (2, "VACUOUS", []) and len(Stub.seen) == 0)
    rc, rep, _ = run(pcfg=os.path.join(tmp, "absent.xml"), extra=["--ini-only"])
    check("--ini-only is not VACUOUS for skipping Prowlarr", (rc, rep["status"]) == (0, "CLEAN"))
    rc, rep, _ = run(pcfg=os.path.join(tmp, "absent.xml"), **{"WebUI|Address": "*"})
    check("FINDINGS outranks VACUOUS", (rc, rep["status"]) == (1, "FINDINGS"))


def test_no_lane_port_is_vacuous():
    rc, rep, _ = run(lane=None)
    check("no roster port: VACUOUS (PORT-DRIFT could not be measured)", (rc, rep["status"]) == (2, "VACUOUS"))


def test_usage_error_is_ex_usage():
    for label, argv in (("no arguments", []), ("an unknown flag", ["--ini", "x", "--bogus"])):
        try:
            with contextlib.redirect_stderr(io.StringIO()):
                tsc.main(argv)
            code = None
        except SystemExit as e:
            code = e.code
        check(f"usage error ({label}): exit 64, never VACUOUS's 2", code == 64)


def test_json_carries_vacuous_key():
    _, rep, _ = run()
    check("--json: status, findings and vacuous are always present", set(rep) == {"status", "findings", "vacuous"})
    check("CLEAN: vacuous is an empty list", rep["vacuous"] == [])
    _, rep, _ = run(lane=None)
    check("VACUOUS: vacuous names what was skipped", len(rep["vacuous"]) == 1 and "PORT-DRIFT" in rep["vacuous"][0])


def test_key_never_printed():
    for kw in ({}, {"host": {**HOST, "proxyEnabled": False}}):
        _, _, raw = run(**kw)
        check("the API key never reaches stdout", KEY not in raw)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        tsc.main(["--ini", os.path.join(tmp, "q.ini"), "--prowlarr-config", PCFG,
                  "--prowlarr-port", str(PORT), "--webui-port", "8080", "--lane-port", str(LANE)])
    check("plain (non-JSON) output leads with the status word and omits the key",
          out.getvalue().split("\n")[0] in ("CLEAN", "FINDINGS", "VACUOUS") and KEY not in out.getvalue())


def test_loopback_call_ignores_proxy_env():
    saved = {k: os.environ.get(k) for k in ("ALL_PROXY", "HTTP_PROXY", "http_proxy", "all_proxy")}
    for k in saved:
        os.environ[k] = "socks5://127.0.0.1:9"
    try:
        rc, rep, _ = run()
        check("a proxy env var never diverts the loopback call", rc == 0)
    finally:
        for k, v in saved.items():
            os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)


def skill_classes():
    """The class column of E15's table in SKILL.md, between its heading and the next."""
    text = open(SKILL, encoding="utf-8").read()
    sec = text.split("### E15.", 1)[1].split("\n### ", 1)[0]
    out = set()
    for line in sec.splitlines():
        if line.startswith("| `"):
            out |= set(re.findall(r"`([A-Z][A-Z0-9-]+)`", line.split("|")[1]))
    return out


def test_classes_match_e15():
    doc, code = skill_classes(), set(tsc.CLASSES)
    check("classes: the script's set equals fleet-doctor E15's table",
          doc == code and len(doc) > 0)
    if doc != code:
        print("  only in SKILL.md:", sorted(doc - code), "only in script:", sorted(code - doc))


# ---- library apps (Radarr, Sonarr, Jackett): stub servers, fixture configs ---------------

SAVE = os.path.join(tmp, "dl", "torrents")
MOVIES = os.path.join(tmp, "Movies", "Malayalam")
SERIES = os.path.join(tmp, "Movies", "Malayalam Series")
SEEN = {"radarr": [], "sonarr": [], "qbit": []}
STATE = {}


def arr_client(app, **over):
    cat, imp = ("movieCategory", "movieImportedCategory") if app == "radarr" else ("tvCategory", "tvImportedCategory")
    item = {"implementation": "QBittorrent", "removeCompletedDownloads": False,
            "fields": [{"name": "host", "value": "127.0.0.1"}, {"name": cat, "value": app},
                       {"name": imp, "value": "imported"}]}
    for fname, val in over.items():
        if fname == "removeCompletedDownloads":
            item[fname] = val
        else:
            item["fields"] = [{"name": n, "value": val if n == fname else v} for n, v in
                              ((f["name"], f["value"]) for f in item["fields"])]
    return item


def arr_lists(app):
    if app == "radarr":
        return [{"enabled": True, "implementation": "TMDbPopularImport", "name": "SECRET-LIST-TITLE",
                 "fields": [{"name": "filterCriteria.languageCode", "value": 27}]}]
    return [{"enableAutomaticAdd": True, "implementation": "TmdbDiscoverImport", "name": "SECRET-LIST-TITLE",
             "fields": [{"name": "originalLanguage", "value": 102}]}]


def tamilmv_indexer(app):
    """Radarr holds Prowlarr's synced tamilmv; Sonarr holds the direct Torznab to Jackett."""
    if app == "radarr":
        name, url = "Jackett tamilmv (Prowlarr)", f"http://127.0.0.1:{PORT}/3/"
    else:
        name, url = "Jackett tamilmv", "http://127.0.0.1:9117/api/v2.0/indexers/tamilmv/results/torznab/"
    return {"name": name, "enableRss": True, "enableAutomaticSearch": True,
            "enableInteractiveSearch": True, "fields": [{"name": "baseUrl", "value": url},
                                                        {"name": "apiKey", "value": "********"}]}


def fresh_state():
    STATE.clear()
    for app, root in (("radarr", MOVIES), ("sonarr", SERIES)):
        STATE[app] = {"/api/v3/config/host": dict(HOST), "/api/v3/downloadclient": [arr_client(app)],
                      "/api/v3/rootfolder": [{"path": root}], "/api/v3/importlist": arr_lists(app),
                      "/api/v3/config/importlist": {"id": 1, "listSyncLevel": "disabled"},
                      "/api/v3/indexer": [tamilmv_indexer(app)]}
        SEEN[app].clear()
    STATE["qbit"] = {"/api/v2/torrents/categories": {
        "radarr": {"name": "radarr", "savePath": os.path.join(SAVE, "radarr")},
        "sonarr": {"name": "sonarr", "savePath": os.path.join(SAVE, "sonarr")},
        "imported": {"name": "imported", "savePath": ""}}}
    SEEN["qbit"].clear()


class LibStub(BaseHTTPRequestHandler):
    app = None

    def do_GET(self):  # noqa: N802
        SEEN[self.app].append(self.path)
        authed = self.app == "qbit" or self.headers.get("X-Api-Key") == KEY
        body = STATE[self.app].get(self.path) if authed else None
        self.send_response(200 if body is not None else 401)
        self.end_headers()
        self.wfile.write(json.dumps(body if body is not None else {"error": "x"}).encode())

    def log_message(self, *a):
        pass


def lib_server(app):
    srv = HTTPServer(("127.0.0.1", 0), type("S_" + app, (LibStub,), {"app": app}))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, srv.server_address[1]


RSRV, RPORT = lib_server("radarr")
SSRV, SPORT = lib_server("sonarr")
QSRV, QPORT = lib_server("qbit")
RCFG = write("radarr.xml", f"<Config><ApiKey>{KEY}</ApiKey></Config>")
SCFG = write("sonarr.xml", f"<Config><ApiKey>{KEY}</ApiKey></Config>")
JACKETT = {"Port": 9117, "UpdateDisabled": True, "ProxyType": 0, "ProxyUrl": "127.0.0.1", "ProxyPort": LANE}


def lib_run(radarr=None, sonarr=None, qbit=None, jackett=None, save=SAVE, movies=MOVIES, series=SERIES):
    """The clean library fixture with per-app `{path: body}` overrides; returns run()'s triple."""
    fresh_state()
    STATE["radarr"].update(radarr or {})
    STATE["sonarr"].update(sonarr or {})
    STATE["qbit"].update(qbit or {})
    jpath = write("ServerConfig.json", json.dumps({**JACKETT, **(jackett or {})}))
    extra = ["--webui-port", str(QPORT),
             "--radarr-port", str(RPORT), "--radarr-config", RCFG,
             "--sonarr-port", str(SPORT), "--sonarr-config", SCFG,
             "--jackett-port", "9117", "--jackett-config", jpath,
             "--library-movies", movies, "--library-series", series]
    if save:
        extra += ["--save-path", save]
    return run(extra=extra)


def test_library_clean_exit0():
    rc, rep, _ = lib_run()
    check("library clean fixture: CLEAN, exit 0, no findings",
          (rc, rep["status"], rep["findings"], rep["vacuous"]) == (0, "CLEAN", [], []))
    check("both apps and qBittorrent were asked (the clean case measured something)",
          all(SEEN[a] for a in ("radarr", "sonarr", "qbit")))


def test_library_classes_each_fire():
    host = lambda **o: {"/api/v3/config/host": {**HOST, **o}}
    cases = {
        "ARR-NO-PROXY": dict(radarr=host(proxyEnabled=False)),
        "ARR-LOCAL-VIA-PROXY": dict(sonarr=host(proxyBypassLocalAddresses=False)),
        "ARR-NOT-LOOPBACK": dict(radarr=host(bindAddress="*")),
        "ARR-ANALYTICS-ON": dict(sonarr=host(analyticsEnabled=True)),
        "ARR-CLIENT-NOT-LOOPBACK": dict(radarr={"/api/v3/downloadclient": [arr_client("radarr", host="10.0.0.9")]}),
        "ARR-CATEGORY-OUTSIDE-SAVEPATH": dict(qbit={"/api/v2/torrents/categories": {
            "radarr": {"savePath": SAVE + "-x/radarr"}, "sonarr": {"savePath": ""}, "imported": {"savePath": ""}}}),
    }
    for cls, kw in cases.items():
        rc, rep, _ = lib_run(**kw)
        check(f"{cls}: the only finding, exit 1", rc == 1 and classes(rep) == {cls})
    rc, rep, _ = lib_run(radarr=host(proxyPort=LANE + 1))
    check("ARR-PORT-DRIFT: the only finding, detail names app and both ports",
          rc == 1 and rep["findings"] == [{"class": "ARR-PORT-DRIFT",
                                           "detail": f"radarr: proxyPort :{LANE + 1}, roster :{LANE}"}])


def test_root_folder_inside_savepath_is_finding():
    rc, rep, _ = lib_run(radarr={"/api/v3/rootfolder": [{"path": os.path.join(SAVE, "movies")}]})
    check("root folder under savePath: LIBRARY-INSIDE-SAVEPATH only, exit 1",
          rc == 1 and classes(rep) == {"LIBRARY-INSIDE-SAVEPATH"})
    rc, rep, _ = lib_run(sonarr={"/api/v3/rootfolder": [{"path": SAVE}]})
    check("root folder equal to savePath: finding", classes(rep) == {"LIBRARY-INSIDE-SAVEPATH"})
    rc, rep, _ = lib_run(radarr={"/api/v3/rootfolder": [{"path": SAVE + "-x"}]})
    check("a sibling that only shares the prefix (torrents-x) is not inside", rc == 0)
    rc, rep, _ = lib_run(movies=os.path.join(SAVE, "Movies"))
    check("a configured library root inside savePath: finding", classes(rep) == {"LIBRARY-INSIDE-SAVEPATH"})


def test_remove_completed_on_is_finding():
    rc, rep, _ = lib_run(sonarr={"/api/v3/downloadclient": [arr_client("sonarr", removeCompletedDownloads=True)]})
    check("removeCompletedDownloads true: ARR-REMOVE-COMPLETED-ON only, exit 1",
          rc == 1 and classes(rep) == {"ARR-REMOVE-COMPLETED-ON"})


def test_postimport_category_wrong_is_finding():
    rc, rep, _ = lib_run(radarr={"/api/v3/downloadclient": [arr_client("radarr", movieImportedCategory="radarr")]})
    check("imported category not 'imported': ARR-POSTIMPORT-CATEGORY only, exit 1",
          rc == 1 and classes(rep) == {"ARR-POSTIMPORT-CATEGORY"})
    rc, rep, _ = lib_run(sonarr={"/api/v3/downloadclient": [arr_client("sonarr", tvImportedCategory=None)]})
    check("imported category unset: ARR-POSTIMPORT-CATEGORY", classes(rep) == {"ARR-POSTIMPORT-CATEGORY"})


def test_list_language_not_ml_is_finding():
    bad_r = [{"enabled": True, "implementation": "TMDbPopularImport", "name": "SECRET-LIST-TITLE",
              "fields": [{"name": "filterCriteria.languageCode", "value": 1}]}]
    rc, rep, raw = lib_run(radarr={"/api/v3/importlist": bad_r})
    check("Radarr list on another language: ARR-LIST-NOT-ML only, exit 1", rc == 1 and classes(rep) == {"ARR-LIST-NOT-ML"})
    check("the detail names app and implementation, never the list's name",
          rep["findings"][0]["detail"] == "radarr: list TMDbPopularImport" and "SECRET-LIST-TITLE" not in raw)
    other = [{"enableAutomaticAdd": True, "implementation": "TraktPopularImport", "fields": []}]
    rc, rep, _ = lib_run(sonarr={"/api/v3/importlist": other})
    check("Sonarr list of another implementation: ARR-LIST-NOT-ML", classes(rep) == {"ARR-LIST-NOT-ML"})
    tamil_r = arr_lists("radarr") + [{"enabled": True, "implementation": "TMDbPopularImport",
                                      "fields": [{"name": "filterCriteria.languageCode", "value": 20}]}]
    rc, rep, _ = lib_run(radarr={"/api/v3/importlist": tamil_r})
    check("Radarr Tamil list (20) beside the Malayalam one: no finding", "ARR-LIST-NOT-ML" not in classes(rep))
    tamil_s = [{"enableAutomaticAdd": True, "implementation": "TmdbDiscoverImport",
                "fields": [{"name": "originalLanguage", "value": 160}]}]
    rc, rep, _ = lib_run(sonarr={"/api/v3/importlist": tamil_s})
    check("Sonarr Tamil list (160): still ARR-LIST-NOT-ML (films only)", classes(rep) == {"ARR-LIST-NOT-ML"})
    off = [{"enabled": False, "enableAutomaticAdd": False, "implementation": "TraktPopularImport", "fields": []}]
    rc, rep, _ = lib_run(sonarr={"/api/v3/importlist": off})
    check("a disabled list is not judged", rc == 0)


def test_list_clean_on_is_finding():
    for level in ("logOnly", "keepAndUnmonitor", "removeAndKeep", "removeAndDelete"):
        rc, rep, _ = lib_run(radarr={"/api/v3/config/importlist": {"id": 1, "listSyncLevel": level}})
        check(f"listSyncLevel {level}: ARR-LIST-CLEAN-ON only, exit 1",
              rc == 1 and rep["findings"] == [{"class": "ARR-LIST-CLEAN-ON",
                                               "detail": "radarr: listSyncLevel"}])
    rc, rep, _ = lib_run(sonarr={"/api/v3/config/importlist": {"id": 1}})
    check("Sonarr listSyncLevel absent: ARR-LIST-CLEAN-ON (unknown is not disabled)",
          classes(rep) == {"ARR-LIST-CLEAN-ON"})
    rc, rep, _ = lib_run(radarr={"/api/v3/config/importlist": None})  # the stub answers 401
    check("config/importlist unreadable: ARR-API-DOWN, never clean",
          rc == 1 and classes(rep) == {"ARR-API-DOWN"})


def test_indexer_not_tamilmv_is_finding():
    other = {"name": "Knaben (Prowlarr)", "enableRss": True, "enableAutomaticSearch": False,
             "fields": [{"name": "baseUrl", "value": f"http://127.0.0.1:{PORT}/7/"}]}
    rc, rep, raw = lib_run(radarr={"/api/v3/indexer": [tamilmv_indexer("radarr"), other]})
    check("Radarr with a second enabled indexer: ARR-INDEXER-NOT-TAMILMV only, names it, exit 1",
          rc == 1 and rep["findings"] == [{"class": "ARR-INDEXER-NOT-TAMILMV",
                                           "detail": "radarr: indexer Knaben (Prowlarr)"}])
    off = {**other, "enableRss": False}
    rc, rep, _ = lib_run(radarr={"/api/v3/indexer": [tamilmv_indexer("radarr"), off]})
    check("a fully disabled foreign indexer is not judged", rc == 0)
    rc, rep, _ = lib_run(radarr={"/api/v3/indexer": []})
    check("no indexer at all is clean (Prowlarr has not synced yet)", rc == 0)
    # tamilmv's name on another site, or Jackett's port with another indexer, is not tamilmv.
    spoof = tamilmv_indexer("sonarr")
    spoof["fields"][0]["value"] = "http://127.0.0.1:9117/api/v2.0/indexers/other/results/torznab/"
    rc, rep, _ = lib_run(sonarr={"/api/v3/indexer": [spoof]})
    check("Sonarr's tamilmv name on another Jackett indexer: finding", classes(rep) == {"ARR-INDEXER-NOT-TAMILMV"})
    spoof["fields"][0]["value"] = "http://10.0.0.9:9117/api/v2.0/indexers/tamilmv/results/torznab/"
    rc, rep, _ = lib_run(sonarr={"/api/v3/indexer": [spoof]})
    check("tamilmv path on a non-loopback host: finding", classes(rep) == {"ARR-INDEXER-NOT-TAMILMV"})
    spoof["fields"][0]["value"] = f"http://127.0.0.1:{PORT}/7/"
    rc, rep, _ = lib_run(radarr={"/api/v3/indexer": [{**spoof, "name": "Knaben (Prowlarr)"}]})
    check("a Prowlarr proxy URL under another name: finding", classes(rep) == {"ARR-INDEXER-NOT-TAMILMV"})
    rc, rep, _ = lib_run(radarr={"/api/v3/indexer": None})  # the stub answers 401
    check("indexer list unreadable: ARR-API-DOWN", classes(rep) == {"ARR-API-DOWN"})
    _, _, raw = lib_run(radarr={"/api/v3/indexer": [other]})
    check("the indexer's apiKey and URL never reach the output", "apiKey" not in raw and "127.0.0.1" not in raw)


def test_jackett_no_proxy_is_finding():
    for label, over in (("no proxy at all", {"ProxyType": -1}), ("SOCKS5 type", {"ProxyType": 2}),
                        ("non-loopback host", {"ProxyUrl": "10.0.0.1"}), ("another port", {"ProxyPort": LANE + 1})):
        rc, rep, _ = lib_run(jackett=over)
        check(f"Jackett {label}: JACKETT-NO-PROXY only, exit 1", rc == 1 and classes(rep) == {"JACKETT-NO-PROXY"})
    rc, rep, _ = lib_run(jackett={"UpdateDisabled": False})
    check("Jackett updates on: JACKETT-UPDATES-ON only", classes(rep) == {"JACKETT-UPDATES-ON"})


def test_arr_api_down():
    fresh_state()
    rc, rep, _ = lib_run(radarr={"/api/v3/config/host": None})  # the stub answers 401
    check("Radarr API refusing: ARR-API-DOWN and no other radarr class",
          rc == 1 and classes(rep) == {"ARR-API-DOWN"} and "/api/v3/downloadclient" not in SEEN["radarr"])
    rc, rep, _ = lib_run()
    check("library: absent app config is vacuous, not a finding",
          rc == 0)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = tsc.main(["--json", "--ini", write("q2.ini", ini_text()), "--prowlarr-config", PCFG,
                       "--prowlarr-port", str(PORT), "--webui-port", str(QPORT), "--lane-port", str(LANE),
                       "--radarr-port", str(RPORT), "--radarr-config", os.path.join(tmp, "absent.xml")])
    rep = json.loads(out.getvalue())
    check("absent Radarr config.xml: VACUOUS, not clean, not a finding",
          (rc, rep["status"], rep["findings"]) == (2, "VACUOUS", []))


def test_library_flags_absent_makes_no_library_http():
    fresh_state()
    run()
    check("no library flags: v1 behaviour, 0 requests to the library stubs",
          not SEEN["radarr"] and not SEEN["sonarr"] and not SEEN["qbit"])
    fresh_state()
    rc, rep, _ = run(extra=["--ini-only", "--radarr-port", str(RPORT), "--radarr-config", RCFG,
                            "--jackett-port", "9117", "--jackett-config", os.path.join(tmp, "absent.json")])
    check("--ini-only skips the library apps too", (rc, rep["status"], SEEN["radarr"]) == (0, "CLEAN", []))


def test_library_key_never_in_output():
    for kw in ({}, dict(radarr={"/api/v3/config/host": {**HOST, "proxyEnabled": False}})):
        _, _, raw = lib_run(**kw)
        check("library: the API key never reaches --json output", KEY not in raw)


for name, fn in sorted(globals().items()):
    if name.startswith("test_") and callable(fn):
        fn()

srv.shutdown()
for _s in (RSRV, SSRV, QSRV):
    _s.shutdown()
if failures:
    print(f"\n{len(failures)} FAILED")
    sys.exit(1)
print("\nall ok")
