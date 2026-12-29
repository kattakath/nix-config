"""Tests macos-drift.py on synthetic fixtures (no defaults, lsof or firewall is run).

Usage: python3 -I macos-drift-test.py <macos-drift.py>

Every command goes through the `run` seam, stubbed here; the HM check runs on a temp tree.
Each section has a negative control, so a parser that matches nothing cannot read as clean.
"""

import importlib.util
import os
import plistlib
import sys
import tempfile

spec = importlib.util.spec_from_file_location("macos_drift", sys.argv[1])
md = importlib.util.module_from_spec(spec)
spec.loader.exec_module(md)
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


def xml(v):
    return plistlib.dumps(v).decode().strip()  # the activation script quotes it with no trailing newline


ACTIVATE = f"""
echo "writing defaults..." >&2
defaults write com.apple.dock autohide '{xml(True)}'
defaults write com.apple.dock tilesize '{xml(48)}'
launchctl asuser "$(id -u -- someone)" sudo --user=someone -- defaults write -g AppleAccentColor '{xml(4)}'
defaults write com.apple.finder FK_StandardViewSettings '{xml({"IconViewSettings": {"iconSize": 64}})}'
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled '{xml(True)}'
defaults write ~someone/Library/Preferences/ByHost/com.apple.controlcenter AirplayReceiverEnabled '{xml(False)}'
defaults write com.example.gone Key '{xml("x")}'
"""

writes = md.parse_activate(ACTIVATE)
check("parse: every defaults write, the asuser-wrapped one included", len(writes) == 7)
check("parse: domain, key and the decoded value", writes[0] == (False, "com.apple.dock", "autohide", True))
check("parse: -g is the domain of the wrapped write", writes[2][1:3] == ("-g", "AppleAccentColor"))
check("parse: no write -> nothing", md.parse_activate("echo nothing here") == [])

check("same: a bool matches its 0/1", md.same(True, 1) and md.same(False, 0))
check("same: an int matches its float", md.same(48, 48.0))
check("same: a different number differs", not md.same(48, 64))
check("same: a dict is a subset match", md.same({"a": 1}, {"a": 1, "b": 2}))
check("same: a dict missing a declared key differs", not md.same({"a": 1, "c": 3}, {"a": 1}))
check("same: a string never matches a number", not md.same("1", 1))

LIVE = {
    "com.apple.dock": {"autohide": 1, "tilesize": 64},
    "-g": {"AppleAccentColor": 4},
    "com.apple.finder": {"FK_StandardViewSettings": {"IconViewSettings": {"iconSize": 64, "x": 1}}},
    ("currentHost", "com.apple.controlcenter"): {"AirplayReceiverEnabled": 0},
}


def stub_defaults(args):
    current = "-currentHost" in args
    domain = args[-2]
    key = ("currentHost", domain) if current else domain
    if key not in LIVE:
        return 1, b""
    return 0, plistlib.dumps(LIVE[key])


sec = md.defaults_section(ACTIVATE, stub_defaults)
kinds = {(f["domain"], f["key"]): f["kind"] for f in sec["findings"]}
check("defaults: examined counts every declared write", sec["examined"] == 7)
check("defaults: a changed value is value-differs", kinds.get(("com.apple.dock", "tilesize")) == "value-differs")
check("defaults: an unreadable domain is key-missing", kinds.get(("com.example.gone", "Key")) == "key-missing")
check("defaults: the SoftwareUpdate wall is a wall, never a finding",
      sec["walls"] == [{"domain": "/Library/Preferences/com.apple.SoftwareUpdate", "key": "AutomaticCheckEnabled"}]
      and ("/Library/Preferences/com.apple.SoftwareUpdate", "AutomaticCheckEnabled") not in kinds)
check("defaults: a ByHost key held by the -currentHost copy matches",
      not any(k[1] == "AirplayReceiverEnabled" for k in kinds))
check("defaults: matching keys are not findings", len(sec["findings"]) == 2)
check("defaults: no writes -> vacuous with a reason",
      md.defaults_section("", stub_defaults)["examined"] == 0
      and md.defaults_section("", stub_defaults)["skipped"])

# ---- hm ---------------------------------------------------------------------------
with tempfile.TemporaryDirectory() as d:
    files = os.path.join(d, "store", "abc-home-manager-files")
    other = os.path.join(d, "store", "old-home-manager-files")
    gen = os.path.join(d, "gen")
    home = os.path.join(d, "home")
    for t in (files, other):
        os.makedirs(os.path.join(t, ".config", "app"))
        for rel in (".zshrc", ".config/app/conf", ".config/tool.json", ".gone", ".stale"):
            with open(os.path.join(t, rel), "w") as f:
                f.write("x")
    os.makedirs(os.path.join(files, "dirsrc"))
    os.symlink(os.path.join(files, "dirsrc"), os.path.join(files, ".linked-dir"))
    os.makedirs(gen)
    os.symlink(files, os.path.join(gen, "home-files"))
    os.makedirs(os.path.join(home, ".config", "app"))
    os.symlink(os.path.join(files, ".zshrc"), os.path.join(home, ".zshrc"))
    os.symlink(os.path.join(files, ".config/app/conf"), os.path.join(home, ".config/app/conf"))
    os.symlink(os.path.join(files, ".linked-dir"), os.path.join(home, ".linked-dir"))
    with open(os.path.join(home, ".config", "tool.json"), "w") as f:
        f.write("{}")  # a tool replaced the link with a regular file
    os.symlink(os.path.join(other, ".stale"), os.path.join(home, ".stale"))
    sec = md.hm_section(gen, home)
    got = {f["path"]: f["kind"] for f in sec["findings"]}
    check("hm: every leaf examined, a linked dir as one leaf", sec["examined"] == 6)
    check("hm: a regular file over a link is overwritten", got.get("~/.config/tool.json") == "overwritten")
    check("hm: an absent target is broken", got.get("~/.gone") == "broken")
    check("hm: another generation's link is stale, not a finding", "~/.stale" not in got and sec["stale"] == 1)
    check("hm: correct links are not findings", len(got) == 2)
    check("hm: no tree -> vacuous with a reason",
          md.hm_section(os.path.join(d, "none"), home)["examined"] == 0
          and md.hm_section(os.path.join(d, "none"), home)["skipped"])

# ---- firewall ---------------------------------------------------------------------
LISTAPPS = b"""Total number of apps = 3

1 : /Applications/Present.app
             (Allow incoming connections)
2 : /nix/store/aaaa-tool-1.0/bin/tool
             (Allow incoming connections)

3 : /Applications/With Space.app
             (Block incoming connections)
"""
check("listapps: every numbered path, spaces kept",
      md.parse_listapps(LISTAPPS.decode()) == ["/Applications/Present.app", "/nix/store/aaaa-tool-1.0/bin/tool",
                                               "/Applications/With Space.app"])
sec = md.firewall_section(lambda a: (0, LISTAPPS), exists=lambda p: not p.startswith("/nix/store/"))
check("firewall: a GC'd store path is a dead-path finding",
      sec["examined"] == 3 and sec["findings"] == [{"kind": "dead-path", "path": "/nix/store/aaaa-tool-1.0/bin/tool"}])
check("firewall: a failed listing is vacuous", md.firewall_section(lambda a: (1, b""))["skipped"])
check("firewall: an empty listing is vacuous", md.firewall_section(lambda a: (0, b"Total number of apps = 0\n"))["skipped"])

# ---- listeners --------------------------------------------------------------------
LSOF = b"p1\ncrapportd\nf3\nn*:49196\np2\nc.limactl-wrapped\nf8\nn*:53\nf9\nn127.0.0.1:49297\np3\ncGoogle Drive\nf4\nn[::1]:7679\np4\ncdev-server\nf5\nn10.0.0.9:8080\n"
check("lsof: command and address per fd", ("Google Drive", "[::1]:7679") in md.parse_lsof(LSOF.decode()))
sec = md.listeners_section(lambda a: (0, LSOF))
got = [(f["command"], f["address"]) for f in sec["findings"]]
check("listeners: a wildcard and a LAN bind are exposed", got == [(".limactl-wrapped", "*:53"), ("dev-server", "10.0.0.9:8080")])
check("listeners: loopback and expected names are not findings", sec["examined"] == 5)
check("listeners: no output is vacuous", md.listeners_section(lambda a: (1, b""))["skipped"])

if failures:
    print(f"{len(failures)} FAILED")
    sys.exit(1)
print("all ok")
