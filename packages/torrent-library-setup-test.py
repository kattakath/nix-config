"""Tests torrent-library-setup.py against stub qBittorrent, Radarr, Sonarr, Prowlarr and Jackett.

Usage: python3 -I torrent-library-setup-test.py <torrent-library-setup.py> <torrent-stack-check.py>

The stubs are stateful (a POST adds, a PUT replaces), so "the second run is all ok" is a real
idempotence measurement. The end state is then fed to torrent-stack-check's own check_arr and
check_jackett: setup must leave the library CLEAN there.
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


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tls = load("tls", sys.argv[1])
tsc = load("tsc", sys.argv[2])

LANE = 31337
KEYS = {"radarr": "rad-KEY-DO-NOT-LEAK-111", "sonarr": "son-KEY-DO-NOT-LEAK-222",
        "prowlarr": "pro-KEY-DO-NOT-LEAK-333", "jackett": "jak-KEY-DO-NOT-LEAK-444"}
failures = []
tmp = tempfile.mkdtemp(prefix="tls-test.")
SAVE = os.path.join(tmp, "Downloads", "torrents")
MOVIES = os.path.join(tmp, "Movies", "Malayalam")
TAMIL = os.path.join(tmp, "Movies", "Tamil")
SERIES = os.path.join(tmp, "Movies", "Malayalam Series")


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


def fld(name, value, **extra):
    return {"name": name, "value": value, **extra}


def body_location(path):
    return "/UI/Dashboard" if path.startswith("/UI/Login") else "/UI/Login?ReturnUrl=%2FUI%2FDashboard"


class Stub(BaseHTTPRequestHandler):
    """Generic servarr-shaped store. Class attributes are set per server by make_stub."""

    def _send(self, code, body=None, ctype="application/json"):
        raw = b"" if body is None else (body if isinstance(body, bytes) else json.dumps(body).encode())
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(raw)))
        if self.path.startswith("/UI/Login"):
            self.send_header("Set-Cookie", "Jackett=session; Path=/")
        if code == 302:
            self.send_header("Location", body_location(self.path))
        self.end_headers()
        self.wfile.write(raw)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _auth(self):
        if self.key and self.headers.get("X-Api-Key") != self.key:
            return False
        if self.cookie_required and "Jackett=session" not in (self.headers.get("Cookie") or ""):
            return False
        return True

    def handle_any(self, method):
        raw = self._body()
        path = self.path.split("?")[0]
        self.log.append((method, path))
        # Real Jackett (no admin password): without the session cookie the Dashboard redirects
        # to /UI/Login, which sets the cookie and redirects back; a client without a cookie jar
        # never gets past it (measured live 2026-12-31: HTTP 400 at the end of the loop).
        if path == "/UI/Dashboard":
            if self.cookie_required and "Jackett=session" not in (self.headers.get("Cookie") or ""):
                return self._send(302, b"")
            return self._send(200, b"<html></html>", "text/html")
        if path == "/UI/Login":
            return self._send(302, b"")
        if path == "/api/v2/app/version":
            return self._send(200, b"v5", "text/plain")
        if not self._auth():
            return self._send(401, {"error": "Unauthorized"})
        if path == "/api/v3/system/status" or path == "/api/v1/system/status":
            return self._send(200, {})
        if path == "/api/v2/torrents/categories":
            return self._send(200, self.cats)
        if path in ("/api/v2/torrents/createCategory", "/api/v2/torrents/editCategory"):
            form = dict(p.split("=", 1) for p in raw.decode().split("&"))
            from urllib.parse import unquote_plus
            name = unquote_plus(form["category"])
            self.cats[name] = {"name": name, "savePath": unquote_plus(form["savePath"])}
            return self._send(200, b"", "text/plain")
        if path.startswith("/api/v2.0/indexers"):
            return self.jackett(method, path, raw)
        # servarr collections and singletons
        if method == "GET":
            if path in self.single:
                return self._send(200, self.single[path])
            if path.endswith("/schema"):
                return self._send(200, self.schemas.get(path[:-len("/schema")], []))
            if path in self.coll:
                items = json.loads(json.dumps(self.coll[path]))
                for it in items:  # a Servarr GET masks its secret fields
                    for fd in it.get("fields") or []:
                        if fd.get("name") in self.mask:
                            fd["value"] = "********"
                return self._send(200, items)
            return self._send(404, {})
        body = json.loads(raw) if raw else None
        if method == "POST" and path in self.coll:
            type(self).next_id += 1  # per-server counter: an instance attribute would repeat ids
            body["id"] = self.next_id
            self.coll[path].append(body)
            return self._send(201, body)
        if method == "PUT":
            base, _, ident = path.rpartition("/")
            if base in self.single or path in self.single:
                self.single[base if base in self.single else path].update(body)
                return self._send(202, body)
            if base in self.coll:
                self.coll[base] = [body if str(i.get("id")) == ident else i for i in self.coll[base]]
                return self._send(202, body)
        return self._send(404, {})

    def jackett(self, method, path, raw):
        if path == "/api/v2.0/indexers":
            return self._send(200, [{"id": i} for i in self.added])
        if path == "/api/v2.0/indexers/tamilmv/config":
            if method == "GET":
                return self._send(200, self.cfg_items)
            self.cfg_items[:] = json.loads(raw)
            if "tamilmv" not in self.added:
                self.added.append("tamilmv")
            return self._send(204)
        return self._send(404, {})

    def do_GET(self):  # noqa: N802
        self.handle_any("GET")

    def do_POST(self):  # noqa: N802
        self.handle_any("POST")

    def do_PUT(self):  # noqa: N802
        self.handle_any("PUT")

    def log_message(self, *a):
        pass


def make_stub(key=None, cookie=False, **attrs):
    cls = type("S", (Stub,), {"key": key, "cookie_required": cookie, "log": [], "next_id": 100,
                              "coll": {}, "single": {}, "schemas": {}, "cats": {}, "added": [],
                              "mask": (),
                              "cfg_items": [], **attrs})
    srv = HTTPServer((LOOPBACK := "127.0.0.1", 0), cls)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return cls, srv.server_address[1], srv


def arr_stub(app, key):
    cat, imp = ("movieCategory", "movieImportedCategory") if app == "radarr" else ("tvCategory", "tvImportedCategory")
    schemas = {
        "/api/v3/downloadclient": [{"implementation": "QBittorrent", "name": "QBittorrent", "fields": [
            fld("host", "localhost"), fld("port", 8080), fld("useSsl", False), fld("urlBase", ""),
            fld("username", ""), fld("password", ""), fld(cat, ""), fld(imp, "")]}],
        "/api/v3/importlist": [],
        "/api/v3/indexer": [{"implementation": "Torznab", "name": "Torznab", "fields": [
            fld("baseUrl", ""), fld("apiPath", "/api"), fld("apiKey", ""), fld("categories", [])]}],
    }
    if app == "radarr":
        schemas["/api/v3/importlist"] = [{"implementation": "TMDbPopularImport", "name": "TMDb Popular", "fields": [
            fld("tMDbListType", 0, selectOptions=[{"value": 0, "name": "Popular"},
                                                 {"value": 1, "name": "In Theaters"},
                                                 {"value": 2, "name": "Top"},
                                                 {"value": 3, "name": "Upcoming"}]),
            fld("filterCriteria.languageCode", -1), fld("filterCriteria.minVoteAverage", "5"),
            fld("filterCriteria.minVotes", "10")]}]
    return make_stub(
        key=key, schemas=schemas, mask=("password", "authToken"),
        single={"/api/v3/config/host": {"id": 1, "proxyEnabled": False, "proxyType": "http",
                                        "proxyHostname": "", "proxyPort": 8080,
                                        "proxyBypassLocalAddresses": False, "analyticsEnabled": True,
                                        "bindAddress": "127.0.0.1"},
                "/api/v3/config/mediamanagement": {"id": 1, "minimumFreeSpaceWhenImporting": 100,
                                                   "copyUsingHardlinks": False},
                "/api/v3/config/importlist": {"id": 1, "listSyncLevel": "logOnly"}},
        coll={"/api/v3/rootfolder": [], "/api/v3/downloadclient": [], "/api/v3/importlist": [],
              "/api/v3/indexer": [],
              "/api/v3/qualityprofile": [{"id": 7, "name": "Malayalam"}]})


def prowlarr_stub(key):
    app_schema = lambda impl: {"implementation": impl, "name": impl, "fields": [  # noqa: E731
        fld("prowlarrUrl", ""), fld("baseUrl", ""), fld("apiKey", "")]}
    return make_stub(
        key=key,
        schemas={"/api/v1/applications": [app_schema("Radarr"), app_schema("Sonarr")],
                 "/api/v1/indexer": [
                     {"implementation": "Torznab", "name": "Other", "definitionName": "x", "fields": []},
                     {"implementation": "Torznab", "name": "Generic Torznab", "definitionName": "Torznab",
                      "fields": [fld("baseUrl", ""), fld("apiPath", "/api"), fld("apiKey", "")]}]},
        coll={"/api/v1/applications": [], "/api/v1/indexer": [], "/api/v1/appprofile": [{"id": 1}],
              "/api/v1/tag": [{"id": 1, "label": "other"}], "/api/v1/command": []})


class World:
    def __init__(self):
        self.qbit = make_stub()
        self.radarr = arr_stub("radarr", KEYS["radarr"])
        self.sonarr = arr_stub("sonarr", KEYS["sonarr"])
        self.prowlarr = prowlarr_stub(KEYS["prowlarr"])
        self.jackett = make_stub(cookie=True, cfg_items=[
            {"id": "sitelink", "type": "inputstring", "value": "https://old.example/"},
            {"id": "tags", "type": "inputtags", "value": ""}])
        os.makedirs(os.path.join(tmp, "cfg"), exist_ok=True)
        self.paths = {}
        for app in ("radarr", "sonarr", "prowlarr"):
            p = os.path.join(tmp, "cfg", f"{app}-{id(self)}.xml")
            with open(p, "w") as f:
                f.write(f"<Config><ApiKey>{KEYS[app]}</ApiKey></Config>")
            self.paths[app] = p
        self.jcfg = os.path.join(tmp, "cfg", f"jackett-{id(self)}.json")
        self.write_jackett({})

    def write_jackett(self, over):
        cfg = {"APIKey": KEYS["jackett"], "ProxyType": 0, "ProxyUrl": "127.0.0.1",
               "ProxyPort": LANE, "UpdateDisabled": True, **over}
        with open(self.jcfg, "w") as f:
            json.dump(cfg, f)

    def stubs(self):
        return (self.qbit, self.radarr, self.sonarr, self.prowlarr, self.jackett)

    def argv(self, *extra, **ports):
        port = lambda cls_port, name: str(ports.get(name, cls_port))  # noqa: E731
        return [
            "--lane-port", str(LANE), "--save-path", SAVE,
            "--library-movies", MOVIES, "--library-movies-tamil", TAMIL, "--library-series", SERIES,
            "--webui-port", port(self.qbit[1], "qbit"),
            "--radarr-port", port(self.radarr[1], "radarr"), "--radarr-config", self.paths["radarr"],
            "--sonarr-port", port(self.sonarr[1], "sonarr"), "--sonarr-config", self.paths["sonarr"],
            "--prowlarr-port", port(self.prowlarr[1], "prowlarr"), "--prowlarr-config", self.paths["prowlarr"],
            "--jackett-port", port(self.jackett[1], "jackett"), "--jackett-config", self.jcfg,
            *extra]

    def clear_logs(self):
        for s in self.stubs():
            s[0].log.clear()

    def writes(self):
        return [(m, p) for s in self.stubs() for m, p in s[0].log if m != "GET"]

    def run(self, *extra, **ports):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = tls.main(self.argv(*extra, **ports))
        return rc, out.getvalue(), err.getvalue()


def field_value(item, name):
    return next((f["value"] for f in item["fields"] if f["name"] == name), None)


def lines(out):
    return [ln.split() for ln in out.splitlines() if ln.strip()]


def test_fresh_run_then_second_run_all_ok():
    w = World()
    rc, out, err = w.run()
    kinds = {ln[0] for ln in lines(out)}
    check("fresh run: exit 0, only set/ok lines", rc == 0 and kinds <= {"set", "ok", "need"} and "set" in kinds)
    keys_set = {(ln[1], ln[2]) for ln in lines(out) if ln[0] == "set"}
    want = {("radarr", "proxy"), ("sonarr", "proxy"), ("radarr", "mediamanagement"),
            ("radarr", "rootfolder"), ("sonarr", "rootfolder"), ("radarr", "downloadclient"),
            ("sonarr", "downloadclient"), ("radarr", "list-theaters"),
            ("radarr", "rootfolder-tamil"), ("radarr", "list-theaters-tamil"),
            ("radarr", "profile-name"), ("sonarr", "profile-name"),
            ("radarr", "importlist-clean"), ("sonarr", "importlist-clean"),
            ("prowlarr", "application-radarr"), ("prowlarr", "application-sonarr"),
            ("prowlarr", "indexer-tamilmv"), ("jackett", "indexer-tamilmv"), ("sonarr", "indexer-tamilmv"),
            ("qbittorrent", "category-radarr"), ("qbittorrent", "category-sonarr"),
            ("qbittorrent", "category-imported")}
    check("fresh run sets every managed key", want <= keys_set)
    check("fresh run: Sonarr TMDb list absent prints need, never creates it",
          ["need", "sonarr", "tmdb-signin"] in lines(out) and not w.sonarr[0].coll["/api/v3/importlist"])
    w.clear_logs()
    rc, out, err = w.run()
    ok_lines = [ln for ln in lines(out) if ln[0] != "need"]
    check("second run: exit 0, every line ok, zero writes",
          rc == 0 and ok_lines and all(ln[0] == "ok" for ln in ok_lines) and w.writes() == [])
    return w


def test_dry_run_makes_no_put():
    w = World()
    rc, out, err = w.run("--dry-run")
    check("dry run: exit 0, would-set lines, zero writes",
          rc == 0 and w.writes() == [] and any(ln[0] == "would-set" for ln in lines(out))
          and not any(ln[0] == "set" for ln in lines(out)))
    # An already-set stack under dry-run reports ok and still writes nothing.
    w.run()
    w.clear_logs()
    rc, out, err = w.run("--dry-run")
    check("dry run on a done stack: all ok, zero writes",
          rc == 0 and w.writes() == [] and all(ln[0] in ("ok", "need") for ln in lines(out)))


def test_lists_set_original_language_ml():
    w = World()
    w.run()
    lists = w.radarr[0].coll["/api/v3/importlist"]
    check("radarr: two TMDb lists", len(lists) == 2)
    check("radarr lists: vote floor min, released, the one quality profile",
          all(field_value(i, "filterCriteria.minVoteAverage") == "0"
              and i["minimumAvailability"] == "released" and i["qualityProfileId"] == 7
              and i["implementation"] == "TMDbPopularImport"
              for i in lists))
    check("radarr lists: In Theaters, minVotes 1, language and root per list (ml 27, ta 20)",
          [(i["name"], field_value(i, "filterCriteria.minVotes"), field_value(i, "tMDbListType"),
            field_value(i, "filterCriteria.languageCode"), i["rootFolderPath"]) for i in lists]
          == [("Malayalam In Theaters", "1", 1, 27, MOVIES), ("Tamil In Theaters", "1", 1, 20, TAMIL)])
    check("new lists: Malayalam auto-add off, Tamil on (operator 2026-12-31)",
          [i["enableAuto"] for i in lists] == [False, True])
    check("radarr: both root folders added",
          sorted(r["path"] for r in w.radarr[0].coll["/api/v3/rootfolder"]) == sorted([MOVIES, TAMIL]))
    w.run("--auto-add", "on")
    check("--auto-add on turns every radarr list's enableAuto on",
          all(i["enableAuto"] is True for i in w.radarr[0].coll["/api/v3/importlist"]))
    w.clear_logs()
    rc, out, err = w.run()
    check("a re-run without the flag preserves enableAuto: true, zero writes",
          rc == 0 and w.writes() == []
          and all(i["enableAuto"] is True for i in w.radarr[0].coll["/api/v3/importlist"]))
    w.run("--auto-add", "off")
    check("--auto-add off turns it off again",
          all(i["enableAuto"] is False for i in w.radarr[0].coll["/api/v3/importlist"]))

    # Sonarr: an existing Discover list is enforced and its masked token is sent back as read.
    w.sonarr[0].coll["/api/v3/importlist"].append({
        # Like the real one: a Sonarr import list has no `enabled` key (measured 2026-12-31).
        "id": 5, "implementation": "TmdbDiscoverImport", "name": "x",
        "enableAutomaticAdd": True, "searchForMissingEpisodes": False,
        "rootFolderPath": "/elsewhere", "qualityProfileId": 1,
        "shouldMonitor": "future",
        "fields": [fld("originalLanguage", 0), fld("authToken", "********"),
                   fld("voteCountMinimum", None), fld("voteAverageMinimum", None),
                   fld("airDateMinimumDays", None)]})
    rc, out, err = w.run()
    item = w.sonarr[0].coll["/api/v3/importlist"][0]
    # Sonarr answers HTTP 500 to a number in these textbox fields (measured live 2026-12-31).
    check("sonarr list: vote minimums are strings, air date window -60 days",
          field_value(item, "voteCountMinimum") == "1" and field_value(item, "voteAverageMinimum") == "0"
          and field_value(item, "airDateMinimumDays") == -60)
    check("sonarr list: never given an `enabled` key", "enabled" not in item)
    _, out2, _ = w.run()
    check("sonarr list: a second run reads ok", ["ok", "sonarr", "list-discover"] in lines(out2))
    check("sonarr list: language 102, root, profile, monitor all, auto-add left as it was, token as read",
          rc == 0 and field_value(item, "originalLanguage") == 102 and item["rootFolderPath"] == SERIES
          and item["qualityProfileId"] == 7 and item["shouldMonitor"] == "all"
          and item["enableAutomaticAdd"] is True and field_value(item, "authToken") == "********"
          and item.get("searchForMissingEpisodes") is True
          and ["need", "sonarr", "tmdb-signin"] not in lines(out))
    w.run("--auto-add", "off")
    check("sonarr list: --auto-add off turns it off",
          w.sonarr[0].coll["/api/v3/importlist"][0]["enableAutomaticAdd"] is False)
    return w


def test_profile_rename_and_tamil_list_leave_the_rest():
    """The live shape: Malayalam list (auto-add off) and Sonarr's list exist, the profile is
    still "Malayalam". One run renames it in place (same id), adds only the Tamil list (auto-add
    on) and touches neither existing list's auto-add."""
    w = World()
    w.run()
    w.radarr[0].coll["/api/v3/importlist"] = [i for i in w.radarr[0].coll["/api/v3/importlist"]
                                             if i["name"] == "Malayalam In Theaters"]
    for app in ("radarr", "sonarr"):
        w.__dict__[app][0].coll["/api/v3/qualityprofile"] = [{"id": 7, "name": "Malayalam"}]
    w.sonarr[0].coll["/api/v3/importlist"].append({
        "id": 5, "implementation": "TmdbDiscoverImport", "name": "x", "enableAutomaticAdd": False,
        "shouldMonitor": "all", "searchForMissingEpisodes": True, "rootFolderPath": SERIES,
        "qualityProfileId": 7,
        "fields": [fld("originalLanguage", 102), fld("authToken", "********"),
                   fld("voteCountMinimum", "1"), fld("voteAverageMinimum", "0"),
                   fld("airDateMinimumDays", -60)]})
    _, dry, _ = w.run("--dry-run")
    check("dry run on the live shape: would-set profile-name both apps, Malayalam list ok",
          ["would-set", "radarr", "profile-name"] in lines(dry)
          and ["would-set", "sonarr", "profile-name"] in lines(dry)
          and ["ok", "radarr", "list-theaters"] in lines(dry)
          and ["ok", "sonarr", "list-discover"] in lines(dry))
    w.clear_logs()
    rc, out, err = w.run()
    check("profile renamed in place, same id, both apps",
          all(w.__dict__[a][0].coll["/api/v3/qualityprofile"] == [{"id": 7, "name": "Regional"}]
              for a in ("radarr", "sonarr")))
    lists = w.radarr[0].coll["/api/v3/importlist"]
    check("only the Tamil list is written; Malayalam stays auto-add off, Sonarr stays off",
          rc == 0 and ["ok", "radarr", "list-theaters"] in lines(out)
          and ["set", "radarr", "list-theaters-tamil"] in lines(out)
          and [i["enableAuto"] for i in lists] == [False, True]
          and w.sonarr[0].coll["/api/v3/importlist"][0]["enableAutomaticAdd"] is False)
    w.clear_logs()
    rc, out, err = w.run()
    check("after the rename: all ok, zero writes", rc == 0 and w.writes() == [])


def test_missing_language_filter_fails_closed():
    # Radarr: the schema has no languageCode field. Exit 1, nothing written to the lists.
    w = World()
    sch = w.radarr[0].schemas["/api/v3/importlist"][0]
    sch["fields"] = [f for f in sch["fields"] if f["name"] != "filterCriteria.languageCode"]
    rc, out, err = w.run()
    check("radarr list without languageCode: exit 1, no POST/PUT to the lists",
          rc == 1 and "languageCode" in err
          and not [1 for m, p in w.radarr[0].log if m != "GET" and p.startswith("/api/v3/importlist")]
          and w.radarr[0].coll["/api/v3/importlist"] == [])
    # The same on an existing enabled list: it is never PUT.
    w = World()
    w.run()
    lst = w.radarr[0].coll["/api/v3/importlist"][0]
    lst["fields"] = [f for f in lst["fields"] if f["name"] != "filterCriteria.languageCode"]
    lst["enableAuto"] = False
    w.clear_logs()
    rc, out, err = w.run("--auto-add", "on")
    check("existing radarr list without languageCode: exit 1, never PUT, auto-add not turned on",
          rc == 1 and not [1 for m, p in w.radarr[0].log if m != "GET" and p.startswith("/api/v3/importlist")]
          and lst["enableAuto"] is False)
    # Sonarr: an existing Discover list without originalLanguage.
    w = World()
    w.sonarr[0].coll["/api/v3/importlist"].append({
        "id": 5, "implementation": "TmdbDiscoverImport", "name": "x",
        "enableAutomaticAdd": False, "fields": [fld("authToken", "********")]})
    rc, out, err = w.run("--auto-add", "on")
    item = w.sonarr[0].coll["/api/v3/importlist"][0]
    check("sonarr list without originalLanguage: exit 1, never PUT, still disabled",
          rc == 1 and not [1 for m, p in w.sonarr[0].log if m != "GET" and p.startswith("/api/v3/importlist")]
          and "enabled" not in item and item["enableAutomaticAdd"] is False)


def test_masked_secret_fields_are_not_changes():
    w = World()
    w.run()
    w.clear_logs()
    rc, out, err = w.run()
    check("masked password/apiKey on GET: the second run is all ok, zero writes",
          rc == 0 and w.writes() == [] and all(ln[0] in ("ok", "need") for ln in lines(out)))


def test_client_category_and_postimport():
    w = World()
    w.run()
    for app, cat, imp in (("radarr", "movieCategory", "movieImportedCategory"),
                          ("sonarr", "tvCategory", "tvImportedCategory")):
        c = getattr(w, app)[0].coll["/api/v3/downloadclient"][0]
        check(f"{app} client: loopback webui, category {app}, post-import imported, remove-completed off",
              field_value(c, "host") == "127.0.0.1" and field_value(c, "port") == w.qbit[1]
              and field_value(c, cat) == app and field_value(c, imp) == "imported"
              and c["removeCompletedDownloads"] is False and field_value(c, "username") == ""
              and field_value(c, "password") == "")
        host = getattr(w, app)[0].single["/api/v3/config/host"]
        check(f"{app}: socks5 proxy to the lane, bypass local, 50 GB floor, hardlinks",
              host["proxyEnabled"] is True and host["proxyType"] == "socks5"
              and host["proxyHostname"] == "127.0.0.1" and host["proxyPort"] == LANE
              and host["proxyBypassLocalAddresses"] is True
              and getattr(w, app)[0].single["/api/v3/config/mediamanagement"]
              == {"id": 1, "minimumFreeSpaceWhenImporting": 51200, "copyUsingHardlinks": True})
    check("qbittorrent categories: radarr/sonarr save paths under savePath",
          w.qbit[0].cats["radarr"]["savePath"] == os.path.join(SAVE, "radarr")
          and w.qbit[0].cats["sonarr"]["savePath"] == os.path.join(SAVE, "sonarr")
          and w.qbit[0].cats["imported"]["savePath"] == "")
    # Radarr's RemotePathMappingCheck errors while a category folder is missing (measured
    # 2026-12-31), so setup creates both under savePath.
    check("qbittorrent: radarr/sonarr category folders exist under savePath",
          all(os.path.isdir(os.path.join(SAVE, n)) for n in ("radarr", "sonarr")))
    check("jackett: tamilmv sitelink set", w.jackett[0].cfg_items[0]["value"] == "https://www.1tamilmv.ch/")
    pa = {a["implementation"]: a for a in w.prowlarr[0].coll["/api/v1/applications"]}
    # Sonarr refuses tamilmv from Prowlarr (its add-time test reads the latest feed, all
    # movies: measured 2026-12-31), so Prowlarr leaves Sonarr alone and setup adds it directly.
    check("prowlarr: radarr full sync, sonarr sync disabled, loopback urls",
          pa["Radarr"]["syncLevel"] == "fullSync" and pa["Sonarr"]["syncLevel"] == "disabled"
          and field_value(pa["Radarr"], "baseUrl") == f"http://127.0.0.1:{w.radarr[1]}"
          and field_value(pa["Sonarr"], "baseUrl") == f"http://127.0.0.1:{w.sonarr[1]}"
          and field_value(pa["Radarr"], "prowlarrUrl") == f"http://127.0.0.1:{w.prowlarr[1]}"
          and field_value(pa["Radarr"], "apiKey") == KEYS["radarr"])
    ix = w.prowlarr[0].coll["/api/v1/indexer"][0]
    check("prowlarr: generic Torznab pointing at Jackett's tamilmv feed on loopback",
          ix["implementation"] == "Torznab" and ix["name"] == "Jackett tamilmv"
          and field_value(ix, "baseUrl") == f"http://127.0.0.1:{w.jackett[1]}/api/v2.0/indexers/tamilmv/results/torznab/"
          and field_value(ix, "apiKey") == KEYS["jackett"] and ix["appProfileId"] == 1)
    # A tagged application syncs only indexers sharing a tag (Prowlarr ApplicationService
    # § ShouldHandleIndexer), so Radarr and Sonarr see tamilmv alone, never a general indexer
    # whose same-title English release they would grab (measured live 2026-12-31).
    tags = [t for t in w.prowlarr[0].coll["/api/v1/tag"] if t["label"] == "malayalam"]
    tid = tags[0]["id"] if len(tags) == 1 else None
    check("prowlarr: one malayalam tag, on both applications and the tamilmv indexer",
          tid is not None and pa["Radarr"].get("tags") == [tid] and pa["Sonarr"].get("tags") == [tid]
          and ix.get("tags") == [tid])
    si = w.sonarr[0].coll["/api/v3/indexer"]
    check("sonarr: one direct Torznab to Jackett's tamilmv on loopback, TV categories",
          len(si) == 1 and si[0]["implementation"] == "Torznab" and si[0]["name"] == "Jackett tamilmv"
          and field_value(si[0], "baseUrl") == f"http://127.0.0.1:{w.jackett[1]}/api/v2.0/indexers/tamilmv/results/torznab/"
          and field_value(si[0], "apiKey") == KEYS["jackett"]
          and field_value(si[0], "categories") == [2000, 5000, 5020, 5040]
          and si[0].get("enableAutomaticSearch") is True and si[0].get("enableInteractiveSearch") is True)
    check("radarr: no direct indexer (Prowlarr feeds it)", w.radarr[0].coll["/api/v3/indexer"] == [])
    cmds = [c.get("name") for c in w.prowlarr[0].coll["/api/v1/command"]]
    check("prowlarr: an indexer sync runs after a change", cmds == ["ApplicationIndexerSync"])

    # torrent-stack-check's own library classes find nothing on the result.
    findings, vacuous = [], []
    cats = w.qbit[0].cats
    for app in ("radarr", "sonarr"):
        tsc.check_arr(app, getattr(w, app)[1], w.paths[app], LANE, SAVE, lambda: cats, findings, vacuous,
                      jackett_port=w.jackett[1], prowlarr_port=w.prowlarr[1])
    tsc.check_jackett(w.jcfg, LANE, findings, vacuous)
    leftover = {f["class"] for f in findings} - {"ARR-API-DOWN"}
    check("end state satisfies torrent-stack-check's arr, category and library classes", not leftover and not [f for f in findings if f["class"] == "ARR-API-DOWN"])


def test_key_never_printed():
    w = World()
    rc1, out1, err1 = w.run()
    rc2, out2, err2 = w.run()
    w.write_jackett({"ProxyType": 2})
    rc3, out3, err3 = w.run()
    everything = "\n".join([out1, err1, out2, err2, out3, err3])
    check("fixture keys appear in neither stdout nor stderr (setup, re-run, a refusal)",
          rc1 == 0 and rc2 == 0 and rc3 == 1 and not any(k in everything for k in KEYS.values()))
    check("keys reached the apps only in bodies/headers (the fixture exercised them)",
          field_value(w.prowlarr[0].coll["/api/v1/indexer"][0], "apiKey") == KEYS["jackett"])


def test_unreachable_app_exit_78():
    w = World()
    dead = tempfile.NamedTemporaryFile()  # a free port: bind then close
    import socket
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    dead.close()
    for app in ("qbit", "radarr", "sonarr", "prowlarr", "jackett"):
        w.clear_logs()
        rc, out, err = w.run(**{app: port})
        check(f"{app} unreachable: exit 78 before any write", rc == 78 and w.writes() == [] and out == "")
    os.remove(w.paths["radarr"])
    rc, out, err = w.run()
    check("radarr config.xml missing: exit 78", rc == 78)


def test_api_errors_exit_1():
    w = World()
    w.radarr[0].coll["/api/v3/qualityprofile"].clear()
    rc, out, err = w.run()
    check("quality profile missing: exit 1 naming the fix", rc == 1 and "torrent-library-sync" in err)
    w = World()
    w.write_jackett({"ProxyPort": LANE + 1})
    rc, out, err = w.run()
    check("jackett server proxy off the lane: exit 1, one line, zero writes to every stub",
          rc == 1 and len(err.strip().splitlines()) == 1 and w.writes() == [] and out == ""
          and w.qbit[0].cats == {})
    w = World()
    w.radarr[0].key = "other"
    rc, out, err = w.run()
    check("a 401 is an API error: exit 1 exactly", rc == 1)


test_fresh_run_then_second_run_all_ok()
test_dry_run_makes_no_put()
test_lists_set_original_language_ml()
test_profile_rename_and_tamil_list_leave_the_rest()
test_missing_language_filter_fails_closed()
test_masked_secret_fields_are_not_changes()
test_client_category_and_postimport()
test_key_never_printed()
test_unreachable_app_exit_78()
test_api_errors_exit_1()

if failures:
    print(f"\n{len(failures)} FAILED")
    sys.exit(1)
print("\nall passed")
