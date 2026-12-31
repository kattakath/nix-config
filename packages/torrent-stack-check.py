"""torrent-stack-check: is qBittorrent (and Prowlarr) on the wg-egress torrent lane?

Extracted from fleet-doctor E15 so the doctor, the fleet-gauges push, the torrent-ops start
gate and the plugin's `doctor` run ONE implementation. The Nix wrapper
(torrent-stack-check.nix) supplies every flag, so callers run plain
`torrent-stack-check [--json] [--ini-only]`.

Exit 0 CLEAN, 1 FINDINGS, 2 VACUOUS (something could not be measured; counts as not clean),
64 a usage error (EX_USAGE, never argparse's own 2, which would read as VACUOUS). FINDINGS
outranks VACUOUS. An uncaught exception exits 1, the same as FINDINGS: a caller keys on the
JSON `status`, never the exit code alone.

--json prints one object, every key always present:
  {"status": "CLEAN"|"FINDINGS"|"VACUOUS",
   "findings": [{"class": <one of CLASSES>, "detail": str}, ...],
   "vacuous": [str, ...]}     # why a check could not be measured; non-empty iff something
                              # was skipped (status is VACUOUS unless a finding outranks it)

Finding classes are E15's, verbatim (the table in .claude/skills/fleet-doctor/SKILL.md § E15;
the fixture test pins the two together).

Prints finding classes, key names, port numbers and (for ARR-INDEXER-NOT-TAMILMV) an
indexer's name only, never a URL. Prowlarr's, Radarr's and Sonarr's API
keys are read from their config.xml in this process and go only into one request header: never
argv, never the environment, never output. The library flags (--radarr-port, --sonarr-port,
--jackett-port, their config paths, --save-path, --library-movies, --library-series) are all
optional, and each app is checked only when its flags are given. Jackett is read from its
ServerConfig.json on disk, with no API call.
"""

import argparse
import configparser
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

CLASSES = frozenset({
    "NO-SOCKS5-PROXY", "NOT-LOOPBACK-PROXY", "PORT-DRIFT",
    "BT-NOT-PROXIED", "MISC-NOT-PROXIED", "RSS-NOT-PROXIED", "PEERS-NOT-PROXIED",
    "LOCAL-DNS", "PORT-MAPPING-ON", "DHT-ON", "PEX-ON", "LSD-ON", "ANONYMOUS-MODE-OFF",
    "AUTH-ON", "CREDENTIAL-KEY-PRESENT",
    "WEBUI-NOT-LOOPBACK", "WEBUI-TEMP-PASSWORD",
    "PROWLARR-API-DOWN", "PROWLARR-NO-PROXY", "PROWLARR-NOT-SOCKS5",
    "PROWLARR-NOT-LOOPBACK-PROXY", "PROWLARR-PORT-DRIFT", "PROWLARR-LOCAL-VIA-PROXY",
    "PROWLARR-NOT-LOOPBACK", "PROWLARR-ANALYTICS-ON",
    "ARR-API-DOWN", "ARR-NO-PROXY", "ARR-PORT-DRIFT", "ARR-LOCAL-VIA-PROXY",
    "ARR-NOT-LOOPBACK", "ARR-ANALYTICS-ON", "ARR-CLIENT-NOT-LOOPBACK",
    "ARR-REMOVE-COMPLETED-ON", "ARR-POSTIMPORT-CATEGORY", "ARR-CATEGORY-OUTSIDE-SAVEPATH",
    "LIBRARY-INSIDE-SAVEPATH", "ARR-LIST-NOT-ML", "ARR-LIST-CLEAN-ON",
    "ARR-INDEXER-NOT-TAMILMV",
    "JACKETT-NO-PROXY", "JACKETT-UPDATES-ON",
})

LOOPBACK = "127.0.0.1"
EXIT_USAGE = 64  # EX_USAGE


class Parser(argparse.ArgumentParser):
    """argparse with EX_USAGE instead of its default exit 2 (2 is VACUOUS here)."""

    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(EXIT_USAGE, f"{self.prog}: error: {message}\n")


def read_ini(path):
    """The app's ini, or None when unreadable. Interpolation off: values hold '%'. Keys keep
    their case and their literal backslashes (`Proxy\\Type`)."""
    cp = configparser.ConfigParser(interpolation=None, strict=False, allow_no_value=True,
                                   delimiters=("=",))
    cp.optionxform = str
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            cp.read_file(f)
    except (OSError, configparser.Error):
        return None
    return cp


def check_ini(ini, lane_port, lane_kind, findings, vacuous):
    def kv(section, key):
        return (ini.get(section, key, fallback="") or "").strip()

    def has(section, key):
        return ini.has_option(section, key)

    def need(ok, cls, detail=""):
        if not ok:
            findings.append({"class": cls, "detail": detail})

    need(kv("Network", "Proxy\\Type") == "SOCKS5", "NO-SOCKS5-PROXY")
    need(kv("Network", "Proxy\\IP") == LOOPBACK, "NOT-LOOPBACK-PROXY")
    port = kv("Network", "Proxy\\Port")
    if not port.isdigit():
        port = "unread"
    if lane_port is None:
        vacuous.append("no torrent lane port: PORT-DRIFT not checked")
    else:
        need(port == str(lane_port), "PORT-DRIFT", f"ini :{port}, roster :{lane_port}")
    need(kv("Network", "Proxy\\AuthEnabled") != "true", "AUTH-ON")  # absent = false
    need(kv("Network", "Proxy\\Profiles\\BitTorrent") == "true", "BT-NOT-PROXIED")
    need(kv("Network", "Proxy\\Profiles\\Misc") == "true", "MISC-NOT-PROXIED")
    need(kv("Network", "Proxy\\Profiles\\RSS") == "true", "RSS-NOT-PROXIED")
    need(kv("BitTorrent", "Session\\ProxyPeerConnections") == "true", "PEERS-NOT-PROXIED")
    need(kv("Network", "Proxy\\HostnameLookupEnabled") == "true", "LOCAL-DNS")
    need(kv("Network", "PortForwardingEnabled") == "false", "PORT-MAPPING-ON")
    # DHT and PeX ride UDP, which only a socks5-udp lane carries. An unread kind counts as
    # CONNECT-only: fail safe.
    if lane_kind != "socks5-udp":
        need(kv("BitTorrent", "Session\\DHTEnabled") == "false", "DHT-ON")
        need(kv("BitTorrent", "Session\\PeXEnabled") == "false", "PEX-ON")
    need(kv("BitTorrent", "Session\\LSDEnabled") == "false", "LSD-ON")
    need(kv("BitTorrent", "Session\\AnonymousModeEnabled") == "true", "ANONYMOUS-MODE-OFF")
    for key in ("Proxy\\Username", "Proxy\\Password"):  # presence only, never read
        need(not has("Network", key), "CREDENTIAL-KEY-PRESENT", key)
    # 5.3.1 reads top-level WebUI/*, i.e. section [WebUI]; a [Preferences] WebUI\* key is ignored.
    need(kv("WebUI", "Address") == LOOPBACK, "WEBUI-NOT-LOOPBACK")
    need(has("WebUI", "Password_PBKDF2"), "WEBUI-TEMP-PASSWORD")


def prowlarr_key(path):
    """The API key, or "" when config.xml has none. Raises OSError/ParseError otherwise."""
    node = ET.parse(path).getroot().find("ApiKey")
    return (node.text or "").strip() if node is not None else ""


def fetch_json(port, path, key=None):
    """One loopback GET as parsed JSON, or None (refused, timeout, non-2xx, not JSON). The key
    lives only in this header. No proxy handler: a loopback call must never be sent into the
    tunnel."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(f"http://{LOOPBACK}:{port}{path}",
                                 headers={"X-Api-Key": key} if key else {})
    try:
        with opener.open(req, timeout=10) as resp:
            return json.loads(resp.read())
    except (urllib.error.URLError, OSError, ValueError):
        return None


def fetch_host_config(port, key):
    """Prowlarr's /api/v1/config/host as a dict, or None."""
    body = fetch_json(port, "/api/v1/config/host", key)
    return body if isinstance(body, dict) else None


def check_prowlarr(config_path, port, lane_port, findings, vacuous):
    try:
        key = prowlarr_key(config_path)
    except FileNotFoundError:
        vacuous.append("no Prowlarr config.xml: Prowlarr not checked")
        return
    except (OSError, ET.ParseError):
        key = ""
    hc = fetch_host_config(port, key) if key else None
    if hc is None:
        findings.append({"class": "PROWLARR-API-DOWN", "detail": ""})
        return

    def need(ok, cls, detail=""):
        if not ok:
            findings.append({"class": cls, "detail": detail})

    need(hc.get("proxyEnabled") is True, "PROWLARR-NO-PROXY")
    need(hc.get("proxyType") == "socks5", "PROWLARR-NOT-SOCKS5")
    need(hc.get("proxyHostname") == LOOPBACK, "PROWLARR-NOT-LOOPBACK-PROXY")
    if lane_port is not None:
        got = "".join(c for c in str(hc.get("proxyPort")) if c.isdigit())
        need(got == str(lane_port), "PROWLARR-PORT-DRIFT", f"db :{got}, roster :{lane_port}")
    need(hc.get("proxyBypassLocalAddresses") is True, "PROWLARR-LOCAL-VIA-PROXY")
    need(hc.get("bindAddress") == LOOPBACK, "PROWLARR-NOT-LOOPBACK")
    need(hc.get("analyticsEnabled") is False, "PROWLARR-ANALYTICS-ON")


# The per-app download-client field names that carry the qBittorrent category.
ARR_FIELDS = {
    "radarr": {"category": "movieCategory", "imported": "movieImportedCategory"},
    "sonarr": {"category": "tvCategory", "imported": "tvImportedCategory"},
}
IMPORTED_CATEGORY = "imported"


def field(item, *names):
    """The value of the first of a *arr item's `fields` entries called one of `names`."""
    for fd in item.get("fields") or []:
        if isinstance(fd, dict) and fd.get("name") in names:
            return fd.get("value")
    return None


def inside(path, root):
    """Is `path` at or under `root`? Resolved, and compared by path component: /a/torrents-x is
    not inside /a/torrents."""
    p, r = os.path.realpath(path), os.path.realpath(root)
    return p == r or p.startswith(r.rstrip(os.sep) + os.sep)


def list_enabled(item):
    """Radarr says `enabled`, Sonarr `enableAutomaticAdd` (and `enabled`): any true counts."""
    return item.get("enabled") is True or item.get("enableAutomaticAdd") is True


def list_is_malayalam(app, item):
    # Radarr: TMDb Popular filtered on language 27 (Malayalam) or 20 (Tamil, films only);
    # Sonarr: TMDb Discover on language 102 (Malayalam). The values are each app's own enum,
    # compared as text (the API may send either type).
    if app == "radarr":
        if item.get("implementation") != "TMDbPopularImport":
            return False
        val = field(item, "filterCriteria.languageCode", "languageCode")
        return str(val) in ("27", "20")
    if item.get("implementation") != "TmdbDiscoverImport":
        return False
    return str(field(item, "originalLanguage")) == "102"


TAMILMV_PATH = "/api/v2.0/indexers/tamilmv/results/torznab/"
PROWLARR_TAMILMV_NAME = "Jackett tamilmv (Prowlarr)"  # Prowlarr's sync suffixes the app's copy


def indexer_enabled(item):
    return any(item.get(k) is True for k in ("enable", "enableRss", "enableAutomaticSearch"))


def indexer_is_tamilmv(item, jackett_port, prowlarr_port):
    """Judged by the Torznab baseUrl, never the name alone. Allowed: Jackett's tamilmv on
    loopback (Sonarr's direct indexer), or Prowlarr's loopback proxy (/<id>/) when the item
    is named as Prowlarr's synced tamilmv (Radarr's). Ports are compared when known."""
    try:
        u = urllib.parse.urlparse(str(field(item, "baseUrl") or ""))
        host, port = u.hostname, u.port
    except ValueError:
        return False
    if host != LOOPBACK:
        return False
    if u.path == TAMILMV_PATH:
        return jackett_port is None or port == jackett_port
    proxied = (u.path.strip("/").isdigit() and item.get("name") == PROWLARR_TAMILMV_NAME)
    return proxied and (prowlarr_port is None or port == prowlarr_port)


def check_arr(app, port, config_path, lane_port, save_path, qbit, findings, vacuous,
              jackett_port=None, prowlarr_port=None):
    """Radarr or Sonarr over its loopback API. `qbit` is the lazy qBittorrent categories fetch."""
    try:
        key = prowlarr_key(config_path)  # the same <ApiKey> element in every *arr config.xml
    except FileNotFoundError:
        vacuous.append(f"no {app} config.xml: {app} not checked")
        return
    except (OSError, ET.ParseError):
        key = ""
    hc = fetch_json(port, "/api/v3/config/host", key) if key else None
    if not isinstance(hc, dict):
        findings.append({"class": "ARR-API-DOWN", "detail": app})
        return

    def need(ok, cls, detail=""):
        if not ok:
            findings.append({"class": cls, "detail": f"{app}: {detail}" if detail else app})

    need(hc.get("proxyEnabled") is True, "ARR-NO-PROXY", "proxyEnabled")
    if lane_port is not None:
        got = "".join(c for c in str(hc.get("proxyPort")) if c.isdigit())
        need(got == str(lane_port), "ARR-PORT-DRIFT", f"proxyPort :{got}, roster :{lane_port}")
    need(hc.get("proxyBypassLocalAddresses") is True, "ARR-LOCAL-VIA-PROXY",
         "proxyBypassLocalAddresses")
    need(hc.get("bindAddress") == LOOPBACK, "ARR-NOT-LOOPBACK", "bindAddress")
    need(hc.get("analyticsEnabled") is False, "ARR-ANALYTICS-ON", "analyticsEnabled")

    names = ARR_FIELDS[app]
    clients = fetch_json(port, "/api/v3/downloadclient", key)
    if not isinstance(clients, list):
        findings.append({"class": "ARR-API-DOWN", "detail": f"{app}: downloadclient"})
    else:
        for c in (c for c in clients if isinstance(c, dict)):
            need(field(c, "host") == LOOPBACK, "ARR-CLIENT-NOT-LOOPBACK", "downloadclient host")
            need(c.get("removeCompletedDownloads") is not True, "ARR-REMOVE-COMPLETED-ON",
                 "removeCompletedDownloads")
            need(field(c, names["imported"]) == IMPORTED_CATEGORY, "ARR-POSTIMPORT-CATEGORY",
                 names["imported"])
            if save_path and c.get("implementation") == "QBittorrent":
                cats = qbit()
                if cats is None:
                    continue
                for fname in (names["category"], names["imported"]):
                    name = field(c, fname)
                    where = (cats.get(name) or {}).get("savePath") if name else ""
                    # "" is qBittorrent's default save path, which lies inside savePath.
                    if where and not inside(where, save_path):
                        need(False, "ARR-CATEGORY-OUTSIDE-SAVEPATH", f"{fname} save path")

    roots = fetch_json(port, "/api/v3/rootfolder", key)
    if not isinstance(roots, list):
        findings.append({"class": "ARR-API-DOWN", "detail": f"{app}: rootfolder"})
    elif save_path:
        for r in (r for r in roots if isinstance(r, dict) and r.get("path")):
            need(not inside(r["path"], save_path), "LIBRARY-INSIDE-SAVEPATH", "rootfolder")

    lists = fetch_json(port, "/api/v3/importlist", key)
    if not isinstance(lists, list):
        findings.append({"class": "ARR-API-DOWN", "detail": f"{app}: importlist"})
    else:
        for item in (i for i in lists if isinstance(i, dict) and list_enabled(i)):
            if not list_is_malayalam(app, item):  # the implementation, never the list's name
                need(False, "ARR-LIST-NOT-ML", f"list {item.get('implementation')}")

    # The app's global list clean-up level: anything but "disabled" removes (with its files, or
    # unmonitors) an item that rotates off a list. A GET only; setup is the writer.
    sync = fetch_json(port, "/api/v3/config/importlist", key)
    if not isinstance(sync, dict):
        findings.append({"class": "ARR-API-DOWN", "detail": f"{app}: config/importlist"})
    else:
        need(sync.get("listSyncLevel") == "disabled", "ARR-LIST-CLEAN-ON", "listSyncLevel")

    # Both apps search tamilmv only: a general indexer offers a same-title English film that
    # the app would grab as the Malayalam one. The detail is the indexer's name (not a title).
    indexers = fetch_json(port, "/api/v3/indexer", key)
    if not isinstance(indexers, list):
        findings.append({"class": "ARR-API-DOWN", "detail": f"{app}: indexer"})
    else:
        for item in (i for i in indexers if isinstance(i, dict) and indexer_enabled(i)):
            if not indexer_is_tamilmv(item, jackett_port, prowlarr_port):
                need(False, "ARR-INDEXER-NOT-TAMILMV", f"indexer {item.get('name')}")


def check_jackett(config_path, lane_port, findings, vacuous):
    """Jackett's ServerConfig.json, from disk. Proxy type 0 is HTTP: Jackett's SOCKS5 bridge
    fails (spike 2026-12-31), so the lane's mixed inbound serves it as HTTP CONNECT."""
    try:
        with open(config_path, encoding="utf-8") as f:
            cfg = json.load(f)
        if not isinstance(cfg, dict):
            raise ValueError
    except FileNotFoundError:
        vacuous.append("no Jackett ServerConfig.json: Jackett not checked")
        return
    except (OSError, ValueError):
        vacuous.append("unreadable Jackett ServerConfig.json: Jackett not checked")
        return
    ptype = cfg.get("ProxyType")
    proxied = (ptype == 0 and not isinstance(ptype, bool)
               and cfg.get("ProxyUrl") == LOOPBACK
               and (lane_port is None or str(cfg.get("ProxyPort")) == str(lane_port)))
    if not proxied:
        findings.append({"class": "JACKETT-NO-PROXY",
                         "detail": "jackett: ProxyType, ProxyUrl, ProxyPort"})
    if cfg.get("UpdateDisabled") is not True:
        findings.append({"class": "JACKETT-UPDATES-ON", "detail": "jackett: UpdateDisabled"})


def check_library(args, findings, vacuous):
    """The library apps, each only when its flags are given."""
    cache = {}

    def qbit():
        # qBittorrent's categories, fetched once: its loopback API takes no auth from localhost.
        if "c" not in cache:
            body = fetch_json(args.webui_port, "/api/v2/torrents/categories")
            cache["c"] = body if isinstance(body, dict) else None
            if cache["c"] is None:
                vacuous.append("qBittorrent categories unreadable: "
                               "ARR-CATEGORY-OUTSIDE-SAVEPATH not checked")
        return cache["c"]

    asked = False
    for app, port, cfg in (("radarr", args.radarr_port, args.radarr_config),
                           ("sonarr", args.sonarr_port, args.sonarr_config)):
        if port is None:
            continue
        asked = True
        if cfg is None:
            vacuous.append(f"no {app} config path: {app} not checked")
            continue
        check_arr(app, port, cfg, args.lane_port, args.save_path, qbit, findings, vacuous,
                  jackett_port=args.jackett_port, prowlarr_port=args.prowlarr_port)
    if args.jackett_port is not None:
        asked = True
        if args.jackett_config is None:
            vacuous.append("no jackett config path: jackett not checked")
        else:
            check_jackett(args.jackett_config, args.lane_port, findings, vacuous)
    if asked and not args.save_path:
        vacuous.append("no --save-path: category and library-root checks skipped")
    # The configured library roots must not sit inside savePath either (--rem-orphaned sweeps it).
    if args.save_path:
        for app, root in (("radarr", args.library_movies), ("sonarr", args.library_series)):
            if root and inside(root, args.save_path):
                findings.append({"class": "LIBRARY-INSIDE-SAVEPATH",
                                 "detail": f"{app}: configured root"})


def main(argv):
    ap = Parser(prog="torrent-stack-check", description=__doc__.split("\n")[0])
    ap.add_argument("--json", action="store_true", help="machine-readable verdict")
    ap.add_argument("--ini-only", action="store_true",
                    help="read the ini only: no HTTP call, Prowlarr included")
    ap.add_argument("--ini", required=True, help="qBittorrent.ini path")
    ap.add_argument("--prowlarr-config", required=True, help="Prowlarr config.xml path")
    ap.add_argument("--lane-port", type=int, help="the roster's torrent listener port")
    ap.add_argument("--lane-kind", default="", help="the roster's torrent listener kind")
    ap.add_argument("--prowlarr-port", type=int, required=True)
    # One flag surface for every caller (start gate, plugin). E15 checks the Web UI's bind in
    # the ini; the only HTTP read is the library check's loopback category list.
    ap.add_argument("--webui-port", type=int, required=True)
    # Library apps: all optional, and an app is checked only when its flags are given.
    for app in ("radarr", "sonarr", "jackett"):
        ap.add_argument(f"--{app}-port", type=int)
        ap.add_argument(f"--{app}-config", help=f"{app}'s config.xml (jackett: ServerConfig.json)")
    ap.add_argument("--save-path", help="qBittorrent's absolute default save path")
    ap.add_argument("--library-movies", help="Radarr's configured library root, absolute")
    ap.add_argument("--library-series", help="Sonarr's configured library root, absolute")
    args = ap.parse_args(argv)

    findings, vacuous = [], []
    ini = read_ini(args.ini)
    if ini is None:
        vacuous.append("no readable qBittorrent.ini: nothing was read")
    else:
        check_ini(ini, args.lane_port, args.lane_kind, findings, vacuous)
        if not args.ini_only:
            check_prowlarr(args.prowlarr_config, args.prowlarr_port, args.lane_port,
                           findings, vacuous)
            check_library(args, findings, vacuous)

    status = "FINDINGS" if findings else "VACUOUS" if vacuous else "CLEAN"
    if args.json:
        print(json.dumps({"status": status, "findings": findings, "vacuous": vacuous}))
    else:
        print(status)
        for f in findings:
            print(f["class"] + (f": {f['detail']}" if f["detail"] else ""))
        for v in vacuous:
            print(f"vacuous: {v}")
    return {"CLEAN": 0, "FINDINGS": 1, "VACUOUS": 2}[status]


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
