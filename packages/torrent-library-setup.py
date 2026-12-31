"""torrent-library-setup: the one-time, idempotent API setup of the library stack.

Radarr, Sonarr, Prowlarr, Jackett and the two qBittorrent categories, on loopback. Operator-run
(the GCP-backup precedent), never at activation. The Nix wrapper (torrent-library-setup.nix)
bakes every port and path in, so callers run plain `torrent-library-setup [--dry-run]
[--auto-add on|off]`. Quality profiles and custom formats are Recyclarr's
(`torrent-library-sync`, run it first): this tool needs its "Regional" profile to exist. A
profile still named "Malayalam" (its name before Tamil films joined) is renamed in place, same
id, so the lists and wanted films keep it: Recyclarr matches a profile without a trash_id by
name and would otherwise create a second one.

Idempotent: it changes only what differs. Output is `set <app> <key>` or `ok <app> <key>` per
managed key (`would-set` under --dry-run, which makes no write), plus `need sonarr
tmdb-signin` when Sonarr has no TMDb Discover list yet (the list needs the operator's TMDb
sign-in, so setup never creates it: not an error). Exit 0 done, 1 an API error, 78 an app
unreachable (checked for all of them before the first write).

--auto-add on|off is the lists' automatic add, for EVERY list. Without it a NEW list is
created with its own default (off, so the operator sees the counts first, except the Tamil
list, which the operator wanted on from creation) and an existing list is left as it is; only
a flag changes it again.

A list whose language filter field (Radarr `filterCriteria.languageCode`, Sonarr
`originalLanguage`) is absent fails closed: exit 1 before any write to that list.

Prints fixed key names only: never an API key, a title or a list name beyond the fixed ones
setup creates. Keys are read from each app's config.xml (Jackett: ServerConfig.json) in
this process and go only into a request header or body to loopback. No proxy handler is ever
installed: a loopback call must not enter the tunnel. HTTP errors print the status, never a
body. Stdlib only.
"""

import argparse
import http.cookiejar
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

LOOPBACK = "127.0.0.1"
EXIT_USAGE = 64
EXIT_UNREACHABLE = 78
PROFILE = "Regional"  # the quality profile Recyclarr's config creates (torrent-stack.nix)
# The profile's name until Tamil films joined (2026-12-31). Retire the rename step once both
# apps report "Regional".
LEGACY_PROFILE = "Malayalam"
IMPORTED = "imported"
MIN_FREE_MB = 51200  # 50 GB
TAMILMV_SITELINK = "https://www.1tamilmv.ch/"
# In Theaters only: an Upcoming list needs minVotes >= 1 (Radarr's validator) and unreleased
# films have no votes, so it offered nothing (measured 2026-12-31; operator removed it).
# (name, output key, TMDb list type word, Radarr TMDbLanguageCodes value, root flag, automatic
# add for a NEW list). The language values are the enum's positions at the pinned Radarr
# 7.0.3.10918 (ImportLists/TMDb/TMDbLanguageCodes.cs): ml 27, ta 20.
MOVIE_LISTS = (
    ("Malayalam In Theaters", "list-theaters", "theaters", 27, "library_movies", False),
    ("Tamil In Theaters", "list-theaters-tamil", "theaters", 20, "library_movies_tamil", True),
)
CLIENT_NAME = "qBittorrent"
PROWLARR_APPS = (("Radarr", "radarr"), ("Sonarr", "sonarr"))
INDEXER_NAME = "Jackett tamilmv"
TAG = "malayalam"
ARR = {
    "radarr": {"category": "movieCategory", "imported": "movieImportedCategory"},
    "sonarr": {"category": "tvCategory", "imported": "tvImportedCategory"},
}


class Unreachable(Exception):
    pass


class ApiError(Exception):
    pass


class Parser(argparse.ArgumentParser):
    """argparse with EX_USAGE instead of its default exit 2."""

    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(EXIT_USAGE, f"{self.prog}: error: {message}\n")


class Client:
    """One loopback JSON API. The key lives only in a header."""

    def __init__(self, app, port, key=None, cookies=False):
        handlers = [urllib.request.ProxyHandler({})]
        if cookies:
            handlers.append(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
        self.app, self.port, self.key = app, port, key
        self.opener = urllib.request.build_opener(*handlers)

    def call(self, method, path, body=None, form=None, expect_json=True):
        headers = {"X-Api-Key": self.key} if self.key else {}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        elif form is not None:
            data = urllib.parse.urlencode(form).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        req = urllib.request.Request(f"http://{LOOPBACK}:{self.port}{path}", data=data,
                                     method=method, headers=headers)
        try:
            with self.opener.open(req, timeout=60) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as e:
            raise ApiError(f"{self.app}: {method} answered HTTP {e.code}") from None
        except (urllib.error.URLError, OSError):
            raise Unreachable(self.app) from None
        if not expect_json or not raw.strip():
            return None
        try:
            return json.loads(raw)
        except ValueError:
            raise ApiError(f"{self.app}: {method} answered a non-JSON body") from None


def config_xml_key(path):
    """The <ApiKey> of a servarr config.xml; Unreachable-style failure when absent."""
    try:
        node = ET.parse(path).getroot().find("ApiKey")
    except (OSError, ET.ParseError):
        return ""
    return (node.text or "").strip() if node is not None else ""


def jackett_config(path):
    try:
        with open(path, encoding="utf-8") as f:
            cfg = json.load(f)
    except (OSError, ValueError):
        return None
    return cfg if isinstance(cfg, dict) else None


class Ctx:
    def __init__(self, dry):
        self.dry = dry

    def ok(self, app, key):
        print(f"ok {app} {key}", flush=True)

    writes = 0

    def apply(self, app, key, write):
        """Run `write` (a zero-argument callable) unless dry-running, then say so."""
        if self.dry:
            print(f"would-set {app} {key}", flush=True)
            return None
        result = write()
        self.writes += 1
        print(f"set {app} {key}", flush=True)
        return result


def norm(v):
    if isinstance(v, (list, dict)):
        return json.dumps(v, sort_keys=True)
    return str(v).strip().lower()


def get_field(item, name):
    for fd in item.get("fields") or []:
        if isinstance(fd, dict) and fd.get("name") == name:
            return fd
    return None


def coerce(cur, val):
    """Send `val` in the JSON type the server already holds, so a re-run compares equal."""
    if isinstance(cur, bool) or isinstance(val, bool):
        return val
    if isinstance(cur, str) and not isinstance(val, str):
        return str(val)
    if isinstance(cur, int) and isinstance(val, str) and val.lstrip("-").isdigit():
        return int(val)
    return val


MASK = "********"  # what a Servarr GET shows for a secret field; sent back it means "unchanged"
ENABLE_KEYS = frozenset({"enabled", "enableAuto", "enableAutomaticAdd"})


def apply_item(item, top, fields, create=False, required=()):
    """Set `top` keys and `fields` entries on `item`; True when anything changed.

    A `required` field the item does not carry raises ApiError before anything is written
    (the language filters: a list that cannot be filtered must never be enabled). Any other
    absent field is skipped (the app version does not know it), and so is an absent top-level
    key on an existing item (it would otherwise read `set` on every run), except the enable
    keys. A masked secret field counts as equal and is left as GET returned it."""
    for name in required:
        if get_field(item, name) is None:
            raise ApiError(f"list lacks the required {name} field: refusing to set it up")
    changed = False
    for k, v in top.items():
        if not create and k not in item and k not in ENABLE_KEYS:
            continue
        if norm(item.get(k)) != norm(v):
            item[k] = v
            changed = True
    for name, v in fields.items():
        fd = get_field(item, name)
        if fd is None or fd.get("value") == MASK:
            continue
        v = coerce(fd.get("value"), v)
        if norm(fd.get("value")) != norm(v):
            fd["value"] = v
            changed = True
    return changed


def find_schema(client, path, implementation, **match):
    for s in client.call("GET", f"{path}/schema") or []:
        if s.get("implementation") == implementation and all(s.get(k) == v for k, v in match.items()):
            return s
    raise ApiError(f"{client.app}: no {implementation} schema")


def sync_collection(ctx, client, path, key, existing, schema, top, fields, required=()):
    """Create (from `schema`) or update (`existing`) one item of a collection."""
    if existing is not None:
        if apply_item(existing, top, fields, required=required):
            ctx.apply(client.app, key, lambda: client.call(
                "PUT", f"{path}/{existing['id']}?forceSave=true", existing))
        else:
            ctx.ok(client.app, key)
        return
    item = json.loads(json.dumps(schema))
    item.pop("id", None)
    apply_item(item, top, fields, create=True, required=required)
    ctx.apply(client.app, key, lambda: client.call("POST", f"{path}?forceSave=true", item))


def sync_singleton(ctx, client, path, key, want):
    cfg = client.call("GET", path)
    if not isinstance(cfg, dict):
        raise ApiError(f"{client.app}: {path} not an object")
    if apply_item(cfg, want, {}):
        ctx.apply(client.app, key, lambda: client.call("PUT", f"{path}/{cfg['id']}", cfg))
    else:
        ctx.ok(client.app, key)


def qbittorrent(ctx, client, save_path):
    cats = client.call("GET", "/api/v2/torrents/categories")
    if not isinstance(cats, dict):
        raise ApiError("qbittorrent: categories not an object")
    for name in ("radarr", "sonarr"):
        want = os.path.join(save_path, name)
        cur = cats.get(name)
        if cur is None:
            ctx.apply("qbittorrent", f"category-{name}", lambda n=name, w=want: client.call(
                "POST", "/api/v2/torrents/createCategory",
                form={"category": n, "savePath": w}, expect_json=False))
        elif cur.get("savePath") != want:
            ctx.apply("qbittorrent", f"category-{name}", lambda n=name, w=want: client.call(
                "POST", "/api/v2/torrents/editCategory",
                form={"category": n, "savePath": w}, expect_json=False))
        else:
            ctx.ok("qbittorrent", f"category-{name}")
        # qBittorrent makes the folder only at the first download into it; until then Radarr's
        # RemotePathMappingCheck reports an error (measured 2026-12-31). `want` lies under
        # save_path, the containment root, by construction.
        if os.path.isdir(want):
            ctx.ok("qbittorrent", f"folder-{name}")
        else:
            ctx.apply("qbittorrent", f"folder-{name}", lambda w=want: os.makedirs(w, mode=0o755))
    if IMPORTED not in cats:  # the apps relabel to it after import; no save path of its own
        ctx.apply("qbittorrent", f"category-{IMPORTED}", lambda: client.call(
            "POST", "/api/v2/torrents/createCategory",
            form={"category": IMPORTED, "savePath": ""}, expect_json=False))
    else:
        ctx.ok("qbittorrent", f"category-{IMPORTED}")


def select_value(item, name, word):
    fd = get_field(item, name)
    for opt in (fd or {}).get("selectOptions") or []:
        if word in str(opt.get("name", "")).lower().replace(" ", ""):
            return opt.get("value")
    raise ApiError(f"radarr: no {word} option in {name}")


def arr_common(ctx, app, client, args, roots_wanted):
    """Proxy, minimum free space, hardlinks, the root folders, the qBittorrent client.

    `roots_wanted` is ((output key, absolute path), ...)."""
    sync_singleton(ctx, client, "/api/v3/config/host", "proxy", {
        "proxyEnabled": True, "proxyType": "socks5", "proxyHostname": LOOPBACK,
        "proxyPort": args.lane_port, "proxyBypassLocalAddresses": True,
        "analyticsEnabled": False})
    sync_singleton(ctx, client, "/api/v3/config/mediamanagement", "mediamanagement", {
        "minimumFreeSpaceWhenImporting": MIN_FREE_MB, "copyUsingHardlinks": True})
    # Radarr and Sonarr (v4+) both have the global list clean-up level. An item that rotates
    # off a list must never be removed, with its files, from the library.
    sync_singleton(ctx, client, "/api/v3/config/importlist", "importlist-clean",
                   {"listSyncLevel": "disabled"})

    roots = client.call("GET", "/api/v3/rootfolder") or []
    for rkey, root in roots_wanted:
        if any(os.path.normpath(r.get("path", "")) == os.path.normpath(root) for r in roots):
            ctx.ok(app, rkey)
        else:
            def add_root(root=root):
                os.makedirs(root, exist_ok=True)
                client.call("POST", "/api/v3/rootfolder", {"path": root})
            ctx.apply(app, rkey, add_root)

    names = ARR[app]
    clients = client.call("GET", "/api/v3/downloadclient") or []
    existing = next((c for c in clients if c.get("implementation") == "QBittorrent"), None)
    schema = None if existing else find_schema(client, "/api/v3/downloadclient", "QBittorrent")
    sync_collection(ctx, client, "/api/v3/downloadclient", "downloadclient", existing, schema,
                    {"name": CLIENT_NAME, "enable": True, "removeCompletedDownloads": False,
                     "removeFailedDownloads": False},
                    {"host": LOOPBACK, "port": args.webui_port, "useSsl": False,
                     "urlBase": "", "username": "", "password": "",
                     names["category"]: app, names["imported"]: IMPORTED})


def profile_id(ctx, client):
    """The id of PROFILE; a profile still named LEGACY_PROFILE is renamed in place first."""
    profiles = client.call("GET", "/api/v3/qualityprofile") or []
    for p in profiles:
        if p.get("name") == PROFILE:
            ctx.ok(client.app, "profile-name")
            return p["id"]
    legacy = next((p for p in profiles if p.get("name") == LEGACY_PROFILE), None)
    if legacy is not None:
        legacy["name"] = PROFILE
        ctx.apply(client.app, "profile-name", lambda: client.call(
            "PUT", f"/api/v3/qualityprofile/{legacy['id']}", legacy))
        return legacy["id"]
    raise ApiError(f"{client.app}: quality profile {PROFILE} is missing (run torrent-library-sync)")


def auto_add_value(args, existing, new_default=False):
    """The list's automatic-add setting: the flag when given, else `new_default` for a NEW
    list and untouched (None) for an existing one, so a re-run never flips it."""
    if args.auto_add is not None:
        return args.auto_add == "on"
    return new_default if existing is None else None


def radarr(ctx, args, key):
    c = Client("radarr", args.radarr_port, key)
    arr_common(ctx, "radarr", c, args, (("rootfolder", args.library_movies),
                                        ("rootfolder-tamil", args.library_movies_tamil)))
    pid = profile_id(ctx, c)
    lists = c.call("GET", "/api/v3/importlist") or []
    schema = None
    for name, key, word, lang, root_flag, auto_new in MOVIE_LISTS:
        existing = next((i for i in lists if i.get("name") == name
                         and i.get("implementation") == "TMDbPopularImport"), None)
        if existing is None and schema is None:
            schema = find_schema(c, "/api/v3/importlist", "TMDbPopularImport")
        tmpl = existing if existing is not None else schema
        top = {"name": name, "enabled": True,
               "searchOnAdd": True, "monitor": "movieOnly", "minimumAvailability": "released",
               "rootFolderPath": getattr(args, root_flag), "qualityProfileId": pid}
        auto = auto_add_value(args, existing, auto_new)
        if auto is not None:
            top["enableAuto"] = auto
        # The language filter is the safety key: a list without it fails closed (exit 1)
        # before any write to that list.
        sync_collection(
            ctx, c, "/api/v3/importlist", key, existing, schema, top,
            {"tMDbListType": select_value(tmpl, "tMDbListType", word),
             "filterCriteria.languageCode": lang,
             # New regional releases have few votes: the floor is as low as it goes, and the
             # operator sees the counts before automatic add turns on.
             "filterCriteria.minVoteAverage": "0", "filterCriteria.minVotes": "1"},
            required=("filterCriteria.languageCode",))


def sonarr(ctx, args, key, jackett_key):
    c = Client("sonarr", args.sonarr_port, key)
    arr_common(ctx, "sonarr", c, args, (("rootfolder", args.library_series),))
    pid = profile_id(ctx, c)
    # tamilmv straight to Jackett (see prowlarr()). Sonarr tests an indexer on every save, even
    # with forceSave, and needs results in its categories; the latest feed is all movies, so
    # Movies (2000) is listed too (operator decision 2026-12-31). Sonarr grabs only what parses
    # as an episode of a monitored series. TV results come from searches (10 for a TV query),
    # so the Discover list searches on add (searchForMissingEpisodes).
    indexers = c.call("GET", "/api/v3/indexer") or []
    existing_ix = next((i for i in indexers if i.get("name") == INDEXER_NAME
                        and i.get("implementation") == "Torznab"), None)
    sync_collection(
        ctx, c, "/api/v3/indexer", "indexer-tamilmv", existing_ix,
        None if existing_ix else find_schema(c, "/api/v3/indexer", "Torznab"),
        {"name": INDEXER_NAME, "enableRss": True, "enableAutomaticSearch": True,
         "enableInteractiveSearch": True},
        {"baseUrl": f"http://{LOOPBACK}:{args.jackett_port}"
                    "/api/v2.0/indexers/tamilmv/results/torznab/",
         "apiPath": "/api", "apiKey": jackett_key, "categories": [2000, 5000, 5020, 5040]})
    lists = c.call("GET", "/api/v3/importlist") or []
    existing = next((i for i in lists if i.get("implementation") == "TmdbDiscoverImport"), None)
    if existing is None:
        # The list needs the operator's TMDb sign-in (a masked authToken), so setup never
        # creates it. Once signed in, a re-run enforces it; the masked token is sent back as
        # GET returned it, which Servarr reads as unchanged.
        print("need sonarr tmdb-signin", flush=True)
        return
    # No `enabled`: Sonarr import lists have no such key (measured 2026-12-31: sending it read
    # `set` on every run); enableAutomaticAdd is the gate.
    top = {"shouldMonitor": "all", "searchForMissingEpisodes": True,
           "rootFolderPath": args.library_series, "qualityProfileId": pid}
    auto = auto_add_value(args, existing)
    if auto is not None:
        top["enableAutomaticAdd"] = auto
    # The vote minimums are textbox fields: Sonarr answers HTTP 500 to a number there
    # (measured 2026-12-31). airDateMinimumDays -60 is the ~60-day window of new series.
    sync_collection(ctx, c, "/api/v3/importlist", "list-discover", existing, None, top,
                    {"originalLanguage": 102, "voteCountMinimum": "1", "voteAverageMinimum": "0",
                     "airDateMinimumDays": -60},
                    required=("originalLanguage",))


def verify_jackett_proxy(args, cfg):
    """Jackett's server proxy is read from disk and never set over the API (ruling R7)."""
    ptype = cfg.get("ProxyType")
    if (isinstance(ptype, bool) or ptype != 0 or cfg.get("ProxyUrl") != LOOPBACK
            or str(cfg.get("ProxyPort")) != str(args.lane_port)):
        raise ApiError("jackett: server proxy is not ProxyType 0 on the lane "
                       "(ProxyType, ProxyUrl, ProxyPort)")


def jackett(ctx, args, cfg):
    """Add `tamilmv`. The server proxy was verified in the preflight (verify_jackett_proxy)."""
    ctx.ok("jackett", "server-proxy")
    c = Client("jackett", args.jackett_port, cookies=True)
    c.call("GET", "/UI/Dashboard", expect_json=False)  # the cookie session; no admin password
    configured = c.call("GET", "/api/v2.0/indexers?configured=true") or []
    is_added = any(i.get("id") == "tamilmv" for i in configured)
    items = c.call("GET", "/api/v2.0/indexers/tamilmv/config")
    if not isinstance(items, list):
        raise ApiError("jackett: indexer config not a list")
    site = next((i for i in items if i.get("id") == "sitelink"), None)
    if site is None:
        raise ApiError("jackett: indexer has no sitelink item")
    if is_added and site.get("value") == TAMILMV_SITELINK:
        ctx.ok("jackett", "indexer-tamilmv")
        return
    site["value"] = TAMILMV_SITELINK
    ctx.apply("jackett", "indexer-tamilmv", lambda: c.call(
        "POST", "/api/v2.0/indexers/tamilmv/config", items, expect_json=False))


def prowlarr(ctx, args, key, keys, jackett_key):
    """Radarr and Sonarr as applications, and the Jackett Torznab indexer.

    An application is matched by its fixed name, which is its implementation name ("Radarr",
    "Sonarr"); one renamed by hand is not found and would be created again. The apiKey is
    always part of the desired state: a masked GET value counts as equal (Servarr reads the
    mask as unchanged), so it is written on create and refreshed by a PUT only when a GET
    shows a different key."""
    c = Client("prowlarr", args.prowlarr_port, key)
    writes_before = ctx.writes
    # A tagged application syncs only the indexers sharing one of its tags (Prowlarr
    # ApplicationService § ShouldHandleIndexer; under fullSync the rest are removed from the
    # app). Radarr and Sonarr carry this tag and so does tamilmv alone: a general indexer
    # offered a same-title English film, grabbed as the Malayalam one (measured 2026-12-31).
    tag = next((t for t in c.call("GET", "/api/v1/tag") or [] if t.get("label") == TAG), None)
    if tag is None:
        tag = ctx.apply("prowlarr", f"tag-{TAG}",
                        lambda: c.call("POST", "/api/v1/tag", {"label": TAG}))
    else:
        ctx.ok("prowlarr", f"tag-{TAG}")
    tags = [tag["id"]] if tag else []  # empty only in a dry run that would create it
    apps = c.call("GET", "/api/v1/applications") or []
    for impl, app in PROWLARR_APPS:
        existing = next((a for a in apps if a.get("implementation") == impl
                         and a.get("name") == impl), None)
        schema = None if existing else find_schema(c, "/api/v1/applications", impl)
        port = getattr(args, f"{app}_port")
        # Sonarr refuses tamilmv from Prowlarr: its add-time test reads the latest feed, which
        # is all movies (measured 2026-12-31), so Prowlarr leaves Sonarr alone and sonarr()
        # adds tamilmv directly. "disabled" also stops a 6-hourly re-add warning.
        level = "fullSync" if app == "radarr" else "disabled"
        sync_collection(
            ctx, c, "/api/v1/applications", f"application-{app}", existing, schema,
            {"name": impl, "syncLevel": level, "tags": tags},
            {"prowlarrUrl": f"http://{LOOPBACK}:{args.prowlarr_port}",
             "baseUrl": f"http://{LOOPBACK}:{port}", "apiKey": keys[app]})

    indexers = c.call("GET", "/api/v1/indexer") or []
    existing = next((i for i in indexers if i.get("name") == INDEXER_NAME), None)
    schema = None
    if existing is None:
        schemas = [s for s in c.call("GET", "/api/v1/indexer/schema") or []
                   if s.get("implementation") == "Torznab"]
        generic = [s for s in schemas
                   if "generic" in str(s.get("name", "")).lower()
                   or s.get("definitionName") == "Torznab"]
        pick = (generic or schemas or [None])[0]
        if pick is None:
            raise ApiError("prowlarr: no Torznab indexer schema")
        schema = pick
    profiles = c.call("GET", "/api/v1/appprofile") or []
    top = {"name": INDEXER_NAME, "enable": True, "tags": tags}
    if profiles and existing is None:
        top["appProfileId"] = profiles[0]["id"]
    sync_collection(
        ctx, c, "/api/v1/indexer", "indexer-tamilmv", existing, schema, top,
        {"baseUrl": f"http://{LOOPBACK}:{args.jackett_port}"
                    "/api/v2.0/indexers/tamilmv/results/torznab/",
         "apiKey": jackett_key})
    # Push the change now rather than at Prowlarr's 6-hourly sync: until it runs, the apps
    # keep the general indexers they already hold.
    if ctx.writes > writes_before:
        ctx.apply("prowlarr", "indexer-sync", lambda: c.call(
            "POST", "/api/v1/command", {"name": "ApplicationIndexerSync", "forceSync": True}))


def main(argv):
    ap = Parser(prog="torrent-library-setup", description=__doc__.split("\n")[0])
    ap.add_argument("--dry-run", action="store_true", help="read only: no write of any kind")
    ap.add_argument("--auto-add", choices=("on", "off"), default=None,
                    help="the lists' automatic add; without it a new list is created off and "
                    "an existing one is left as it is")
    ap.add_argument("--lane-port", type=int, required=True)
    ap.add_argument("--webui-port", type=int, required=True)
    ap.add_argument("--save-path", required=True, help="qBittorrent's absolute default save path")
    ap.add_argument("--library-movies", required=True)
    ap.add_argument("--library-movies-tamil", required=True)
    ap.add_argument("--library-series", required=True)
    for app in ("radarr", "sonarr", "prowlarr", "jackett"):
        ap.add_argument(f"--{app}-port", type=int, required=True)
        ap.add_argument(f"--{app}-config", required=True,
                        help=f"{app}'s config.xml (jackett: ServerConfig.json)")
    args = ap.parse_args(argv)

    try:
        keys = {a: config_xml_key(getattr(args, f"{a}_config")) for a in ("radarr", "sonarr", "prowlarr")}
        jcfg = jackett_config(args.jackett_config)
        for app, k in keys.items():
            if not k:
                raise Unreachable(app)
        if jcfg is None or not jcfg.get("APIKey"):
            raise Unreachable("jackett")
        # Reachability of every app before the first write.
        for app, port, path in (("qbittorrent", args.webui_port, "/api/v2/app/version"),
                                ("radarr", args.radarr_port, "/api/v3/system/status"),
                                ("sonarr", args.sonarr_port, "/api/v3/system/status"),
                                ("prowlarr", args.prowlarr_port, "/api/v1/system/status"),
                                ("jackett", args.jackett_port, "/UI/Dashboard")):
            # Jackett's passwordless login is a cookie round trip (Dashboard -> Login -> back).
            Client(app, port, keys.get(app), cookies=app == "jackett").call(
                "GET", path, expect_json=False)
        verify_jackett_proxy(args, jcfg)  # still before the first write, qBittorrent's included

        ctx = Ctx(args.dry_run)
        qbittorrent(ctx, Client("qbittorrent", args.webui_port), args.save_path)
        jackett(ctx, args, jcfg)
        radarr(ctx, args, keys["radarr"])
        sonarr(ctx, args, keys["sonarr"], jcfg["APIKey"])
        prowlarr(ctx, args, keys["prowlarr"], keys, jcfg["APIKey"])
    except Unreachable as e:
        print(f"torrent-library-setup: {e} is unreachable", file=sys.stderr)
        return EXIT_UNREACHABLE
    except ApiError as e:
        print(f"torrent-library-setup: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
