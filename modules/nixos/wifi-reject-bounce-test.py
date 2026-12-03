"""Tests wifi-reject-bounce (modules/nixos/uplink-watchdog.nix), the deployed derivation.

Usage: python3 -I wifi-reject-bounce-test.py <wifi-reject-bounce> <wpa_cli>

Part 1, the rate limit, uses a fake clock (WIFI_BOUNCE_NOW) and a stub wpa_cli that logs
its arguments. Part 2 runs the REAL wpa_cli in interactive mode against a fake control
socket that speaks wpa_ctrl's datagram protocol (PING/ATTACH, then pushes `<3>` events),
proving the stdin-held-open + line-buffered pipe reaches the handler and the bounce
reaches the socket. No radio, so not proven: that the real supplicant emits the event in
this exact shape (taken from wpa_supplicant 2.12's WPA_EVENT_ASSOC_REJECT).
"""

import os
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

BOUNCE, WPA_CLI = sys.argv[1], sys.argv[2]
REJECT16 = "<3>CTRL-EVENT-ASSOC-REJECT bssid=02:00:00:00:00:01 status_code=16"
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


# ---- Part 1: decision logic, fake clock, stub wpa_cli ---------------------------
work = tempfile.mkdtemp()
calls = os.path.join(work, "calls")
stub = os.path.join(work, "stub.py")
with open(stub, "w") as f:
    f.write("import sys\nopen(sys.argv[1], 'a').write(' '.join(sys.argv[2:]) + '\\n')\n")


def event(t, line):
    env = dict(os.environ, WIFI_BOUNCE_NOW=str(t), WIFI_BOUNCE_STATE_DIR=work)
    r = subprocess.run(
        [BOUNCE, "--event", line, "--", sys.executable, "-I", stub, calls, "-i", "wlan0"],
        env=env, capture_output=True, text=True, check=True,
    )
    return r.stdout


def bounces():
    try:
        return open(calls).read().splitlines()
    except FileNotFoundError:
        return []


def gap():
    return int(open(os.path.join(work, "uplink-watchdog.wifi-bounce-gap")).read())


out = event(1000, REJECT16)
check("first reject bounces: disconnect then reconnect",
      bounces() == ["-i wlan0 disconnect", "-i wlan0 reconnect"])
check("one WARNING journal line per bounce, stable shape, no SSID/BSSID",
      out == "<4>wifi-reject-bounce: action=reject-bounce iface=wlan0 next_gap_s=60\n" and "02:00" not in out)
event(1030, REJECT16)
check("reject at +30 s is suppressed", len(bounces()) == 2)
event(1061, REJECT16)
check("reject at +61 s bounces", len(bounces()) == 4)
check("backoff doubled to 120 s", gap() == 120)
event(1100, "<3>CTRL-EVENT-ASSOC-REJECT bssid=02:00:00:00:00:01 status_code=160")
event(1101, "<3>CTRL-EVENT-ASSOC-REJECT bssid=02:00:00:00:00:01 status_code=17")
check("status 160 and 17 never bounce", len(bounces()) == 4)

# A CONNECTED that does NOT hold keeps the backoff.
event(1110, "<3>CTRL-EVENT-CONNECTED - Connection to 02:00:00:00:00:01 completed")
event(1181, REJECT16)  # 1181 - 1061 = 120: allowed, and the 71 s link did not hold
check("short-lived CONNECTED keeps the ladder: gap now 240", gap() == 240)

# Walk to the cap (wifiHealBackoff = 1800 by default): 480, 960, 1800, 1800.
t, expect = 1181, []
for g in (240, 480, 960, 1800):
    t += g
    event(t, REJECT16)
    expect.append(gap())
check("backoff caps at wifiHealBackoff (1800)", expect == [480, 960, 1800, 1800])

# A CONNECTED that holds resets to the first-bounce state.
event(t + 10, "<3>CTRL-EVENT-CONNECTED - Connection to 02:00:00:00:00:01 completed")
event(t + 400, "<3>CTRL-EVENT-DISCONNECTED bssid=02:00:00:00:00:01 reason=3")
n = len(bounces())
event(t + 401, REJECT16)
check("held CONNECTED resets: next reject bounces at once", len(bounces()) == n + 2)
check("held CONNECTED resets: gap back to 60", gap() == 60)
event(t + 431, REJECT16)
check("after reset, +30 s is suppressed again", len(bounces()) == n + 2)

# ---- Part 2: real wpa_cli, interactive mode, fake control socket ----------------
ctrl = os.path.join(work, "ctrl")
os.makedirs(os.path.join(ctrl, "client"))
srv = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
srv.bind(os.path.join(ctrl, "wlan0"))
attached, commands = set(), []
OK_CMDS = {"ATTACH", "DETACH", "DISCONNECT", "RECONNECT"}


def serve():
    while True:
        try:
            data, addr = srv.recvfrom(4096)
        except OSError:
            return
        cmd = data.decode(errors="replace").strip()
        commands.append(cmd)
        # FAIL for anything else, as a real supplicant answers an unknown command; an
        # OK to STA-FIRST/STA-NEXT makes interactive wpa_cli enumerate stations forever.
        reply = "PONG\n" if cmd == "PING" else "OK\n" if cmd in OK_CMDS else "FAIL\n"
        if cmd == "ATTACH":
            attached.add(addr)
        elif cmd == "DETACH":
            attached.discard(addr)
        try:
            srv.sendto(reply.encode(), addr)
        except OSError:
            pass


threading.Thread(target=serve, daemon=True).start()
state2 = os.path.join(work, "state2")
os.makedirs(state2)
proc = subprocess.Popen(
    [BOUNCE, "--", WPA_CLI, "-p", ctrl, "-s", os.path.join(ctrl, "client"), "-i", "wlan0"],
    env=dict(os.environ, WIFI_BOUNCE_STATE_DIR=state2, HOME=work),
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True,
)


def wait(pred, secs=15):
    end = time.time() + secs
    while time.time() < end:
        if pred():
            return True
        time.sleep(0.1)
    return False


check("interactive wpa_cli ATTACHes to the control socket", wait(lambda: attached))
for a in list(attached):
    srv.sendto(REJECT16.encode(), a)
check("real event stream: DISCONNECT then RECONNECT reach the socket",
      wait(lambda: "DISCONNECT" in commands and "RECONNECT" in commands)
      and commands.index("DISCONNECT") < commands.index("RECONNECT"))
check("monitor still running after the bounce", proc.poll() is None)
os.killpg(proc.pid, signal.SIGTERM)
log = proc.communicate(timeout=10)[0]
check("monitor logged the bounce", "<4>wifi-reject-bounce: action=reject-bounce iface=wlan0" in log)
srv.close()

if failures:
    print(f"{len(failures)} failed: {failures}\nsocket saw: {commands[:40]}\nmonitor output:\n{log}",
          file=sys.stderr)
    sys.exit(1)
print("wifi-reject-bounce: all cases pass")
