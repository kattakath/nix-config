"""Tests uplink-watchdog-announce (modules/nixos/uplink-watchdog.nix), the deployed derivation.

Usage: python3 -I uplink-watchdog-announce-test.py <uplink-watchdog-announce> <redactions.json>

Proves: one WARNING line per primary<->fallback change and none per tick, a fresh boot is
silent, the exact stable shape a LogQL rule matches, and that the shipper's redactions
(modules/_lib/log-redactions.nix, applied by Alloy before Loki) leave every line byte
for byte. Python's `re` stands in for RE2 here; the patterns use no construct where the
two differ.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

ANNOUNCE, REDACTIONS = sys.argv[1], sys.argv[2]
SHAPE = re.compile(r"^<4>uplink-watchdog: state=(primary|fallback) iface=[a-z0-9]+$")
failures = []
state_dir = tempfile.mkdtemp()


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


def say(state):
    r = subprocess.run([ANNOUNCE, state], env=dict(os.environ, UPLINK_WATCHDOG_STATE_DIR=state_dir),
                       capture_output=True, text=True)
    return r.returncode, r.stdout


check("fresh boot, healthy: silent", say("primary") == (0, ""))
rc, first = say("fallback")
check("primary -> fallback: one line, exact shape",
      rc == 0 and first == "<4>uplink-watchdog: state=fallback iface=wlan0\n")
check("fallback again (every tick of an outage): silent", say("fallback") == (0, ""))
rc, back = say("primary")
check("fallback -> primary: one line, exact shape",
      rc == 0 and back == "<4>uplink-watchdog: state=primary iface=end0\n")
check("primary again: silent", say("primary") == (0, ""))
check("an unknown state is a usage error, and prints nothing on stdout", say("degraded") == (64, ""))

# The lines the shipper sees: the announcer's two, and the two action lines whose shape
# uplink-watchdog.nix spells out (heal_wifi, wifi-reject-bounce).
lines = [first.rstrip("\n"), back.rstrip("\n"),
         "<4>uplink-watchdog: action=wifi-heal iface=wlan0",
         "<4>wifi-reject-bounce: action=reject-bounce iface=wlan0 next_gap_s=60"]
check("state lines match the stable LogQL shape", all(SHAPE.match(x) for x in lines[:2]))
with open(REDACTIONS) as f:
    redactions = json.load(f)
check("the redaction list is not empty (else the next check proves nothing)", len(redactions) >= 4)
def redact(text):
    for r in redactions:
        text = re.sub(r["expr"], lambda m, rep=r["replace"]: m.group(0).replace(m.group(1), rep), text)
    return text


check("negative control: an address in the same shape IS rewritten",
      redact("uplink-watchdog: state=fallback iface=10.0.0.38") != "uplink-watchdog: state=fallback iface=10.0.0.38")
for line in lines:
    body = line[3:]  # journald strips the `<4>` before Alloy reads MESSAGE
    check(f"survives redaction unchanged: {body}", redact(body) == body)

if failures:
    print(f"\n{len(failures)} failure(s)")
    sys.exit(1)
print("\nuplink-watchdog-announce: all checks passed")
