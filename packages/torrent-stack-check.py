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

Prints finding classes, key names and port numbers only. Prowlarr's API key is read from its
config.xml in this process and goes only into one request header: never argv, never the
environment, never output.
"""

import argparse
import configparser
import json
import sys
import urllib.error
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


def fetch_host_config(port, key):
    """Prowlarr's /api/v1/config/host as a dict, or None. The key lives only in this header.
    No proxy handler: a loopback call must never be sent into the tunnel."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(f"http://{LOOPBACK}:{port}/api/v1/config/host",
                                 headers={"X-Api-Key": key})
    try:
        with opener.open(req, timeout=10) as resp:
            body = json.loads(resp.read())
    except (urllib.error.URLError, OSError, ValueError):
        return None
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
    # One flag surface for every caller (start gate, plugin). Nothing here reads the Web UI
    # over HTTP: E15 checks its bind in the ini only.
    ap.add_argument("--webui-port", type=int, required=True)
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
