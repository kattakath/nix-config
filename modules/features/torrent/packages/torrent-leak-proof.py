"""torrent-leak-proof: count the off-loopback packets a process tree sends or receives.

  torrent-leak-proof [--seconds N] [--pid PID ...] [--control] [-- CMD ARG...]

The ADR-023 § UDP reopen proof, packaged. One pktap capture over every interface except lo0
(Apple's /usr/sbin/tcpdump; nixpkgs tcpdump has no pktap) is written as pcapng with packet
metadata and attributed AFTERWARDS by the PID each packet carries. PIDs, not names: pktap's
`proc=` matches the 16-character kernel name, so a Python process (qbit_manage) or a Nix
wrapper (`.qbittorrent-wra`) slips past a name filter.

- Tracked set: CMD's whole process tree (CMD runs as the invoking user, never root) plus
  each --pid and its descendants, sampled through libproc every 20 ms for the whole window.
- Backstop for a child too short-lived to sample: a packet from a PID that did not exist when
  the window opened and was never sampled counts as UNATTRIBUTED, and the verdict is not
  CLEAN. An empty tracked set or an empty capture is VACUOUS, never clean.
- --control adds a positive control: an unproxied curl to a public address, outside the
  tracked tree. Its packets must be attributed, or the instrument is broken.
- Only tcpdump runs as root (sudo, once): it captures for --seconds (default 60) and exits by
  itself (-G/-W 1). Addresses are never printed: counts, process names and protocol/port
  pairs only. The capture file is deleted before exit.

Exit: 0 CLEAN; 1 LEAK (tracked packets); 4 UNSURE (no tracked packets, but unattributed new
PIDs sent some); 3 VACUOUS (nothing tracked, empty capture, or the control unseen); 2 usage.
"""
import collections
import ctypes
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

TCPDUMP = "/usr/sbin/tcpdump"
CONTROL_URL = "https://example.com/"
LOOPBACK = re.compile(r"IP6? (127\.[\d.]+|::1\.\d+) > (127\.[\d.]+|::1\.\d+):")
# "(proc NAME:PID, eproc NAME:PID)". A packet is credited by BOTH: inbound and some outbound
# packets carry `proc kernel_task:0` and the owner only in `eproc` (measured 2026-12-30).
PKT = re.compile(r"\be?proc ([^:,)]*):(\d+)")

_libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
PROC_PIDTBSDINFO = 3
BSDINFO_SIZE = 136  # sizeof(struct proc_bsdinfo); pbi_ppid is the u32 at offset 16


def usage(msg):
    print(f"torrent-leak-proof: {msg}", file=sys.stderr)
    print((__doc__ or "").splitlines()[2], file=sys.stderr)
    sys.exit(2)


def parse(argv):
    opts = {"seconds": 60, "pids": [], "control": False, "cmd": []}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--":
            opts["cmd"] = argv[i + 1:]
            break
        if a in ("--seconds", "--pid"):
            v = argv[i + 1] if i + 1 < len(argv) else ""
            if not v.isdigit():
                usage(f"{a} takes a number")
            if a == "--seconds":
                if not 5 <= int(v) <= 3600:
                    usage("--seconds must be 5..3600")
                opts["seconds"] = int(v)
            else:
                opts["pids"].append(int(v))
            i += 2
        elif a == "--control":
            opts["control"] = True
            i += 1
        elif a in ("-h", "--help"):
            print(__doc__)
            sys.exit(0)
        else:
            usage(f"unknown argument: {a}")
    if not (opts["cmd"] or opts["pids"]):
        usage("give --pid or -- CMD")
    return opts


def all_pids():
    """Every live pid, any user (proc_listallpids needs no privilege)."""
    n = _libproc.proc_listallpids(None, 0)
    buf = (ctypes.c_int * (n + 64))()
    n = _libproc.proc_listallpids(buf, ctypes.sizeof(buf))
    return [p for p in buf[:n] if p > 0]


def ppid_map():
    """{pid: ppid} for the processes this user may inspect, through libproc (no fork, ~1 ms).
    Other users' processes fail proc_pidinfo; none of them can be in the tracked tree."""
    info = ctypes.create_string_buffer(BSDINFO_SIZE)
    out = {}
    for pid in all_pids():
        if _libproc.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, BSDINFO_SIZE) == BSDINFO_SIZE:
            out[pid] = int.from_bytes(info.raw[16:20], "little")
    return out


def flow_key(line):
    # "...  IP a.b.c.d.sport > w.x.y.z.dport: UDP, length 12": keep proto + the lower port
    # (usually the service side) only, so no address is ever printed.
    # Cut the "(proc …)" metadata first: a name like `python3.14` read as port 14.
    pkt = line.split(")", 1)[-1]
    proto = "UDP" if "UDP" in pkt else ("TCP" if "tcp" in pkt.lower() else "other")
    ports = re.findall(r"\.(\d+)[ :]", pkt)
    return f"{proto}/{min((int(p) for p in ports), default=0)}"


def main():
    o = parse(sys.argv[1:])
    login = os.environ.get("USER") or subprocess.run(
        ["/usr/bin/id", "-un"], capture_output=True, text=True).stdout.strip()
    work = tempfile.mkdtemp(prefix="torrent-leak-proof.")
    try:
        return run(o, login, work)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def run(o, login, work):
    os.chmod(work, 0o777)  # tcpdump -Z drops to the login user before it opens the file
    cap = os.path.join(work, "cap.pcapng")
    dump = subprocess.Popen(
        # No -Q metadata filter: attribution and the lo0 cut are done in Python, where they
        # can be tested (a pid= filter misses packets owned only through eproc).
        ["/usr/bin/sudo", TCPDUMP, "-i", "pktap,all", "-P", "-U",
         "-Z", login, "-G", str(o["seconds"]), "-W", "1", "-w", cap],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    # tcpdump announces "data link type PKTAP" before "listening on ..."; wait for the latter.
    first = ""
    for _ in range(5):
        first = dump.stderr.readline() if dump.stderr else ""
        if "listening" in first or not first:
            break
    if "listening" not in first:
        print(f"torrent-leak-proof: tcpdump did not start: {first.strip()}", file=sys.stderr)
        dump.kill()
        return 3
    # Precaution: give the capture a moment after "listening" before anything starts.
    time.sleep(1)
    before = set(all_pids())
    seen = {}  # every pid ever sampled -> its ppid
    alive = set(before)  # every pid ever listed, any user
    tracked = set(o["pids"])
    cmd = subprocess.Popen(o["cmd"]) if o["cmd"] else None
    if cmd:
        tracked.add(cmd.pid)
    ctrl = None
    if o["control"]:
        ctrl = subprocess.Popen(
            ["/usr/bin/curl", "--noproxy", "*", "-sS", "-m", "8", "-o", "/dev/null", CONTROL_URL],
            stderr=subprocess.DEVNULL)
    start = time.monotonic()
    while dump.poll() is None and time.monotonic() - start < o["seconds"] + 30:
        seen.update(ppid_map())
        alive.update(all_pids())
        grew = True
        while grew:
            grew = False
            for pid, ppid in seen.items():
                if ppid in tracked and pid not in tracked:
                    tracked.add(pid)
                    grew = True
        time.sleep(0.02)
    cmd_rc = None
    for c in (cmd, ctrl):
        if c is not None:
            if c.poll() is None:
                c.terminate()
            rc = c.wait()
            if c is cmd:
                cmd_rc = rc
    ctrl_pid = ctrl.pid if ctrl else None
    tracked.discard(ctrl_pid)
    # Loopback is dropped by address (both ends 127/8 or ::1).
    lines = [x for x in subprocess.run([TCPDUMP, "-r", cap, "-nn", "-q", "-k", "NP"],
                                       capture_output=True, text=True).stdout.splitlines()
             if not LOOPBACK.search(x)]
    leak, ctrl_n, unattributed = [], 0, collections.Counter()
    for line in lines:
        owners = [(name, int(pid)) for name, pid in PKT.findall(line) if int(pid) > 0]
        pids = {pid for _, pid in owners}
        if ctrl_pid in pids:
            ctrl_n += 1
        elif pids & tracked:
            leak.append(line)
        else:
            # Never listed at all: too short-lived to sample, so possibly ours.
            missed = [name for name, pid in owners if pid not in alive]
            if missed:
                unattributed[missed[0] or "?"] += 1
    print(f"window_s={o['seconds']} tracked_pids={len(tracked)} capture_offloopback={len(lines)} "
          f"tracked_offloopback={len(leak)} unattributed_offloopback={sum(unattributed.values())}"
          + (f" control_offloopback={ctrl_n}" if ctrl else "")
          + (f" cmd_exit={cmd_rc}" if cmd_rc is not None else ""))
    if leak:
        top = collections.Counter(flow_key(line) for line in leak).most_common(5)
        print("LEAK " + " ".join(f"{k}x{n}" for k, n in top))
        return 1
    if not tracked or not lines:
        print("VACUOUS: no tracked process, or the capture saw no off-loopback traffic")
        return 3
    if ctrl and not ctrl_n:
        print("VACUOUS: the positive control's packets were not attributed")
        return 3
    if unattributed:
        print("UNSURE: new processes the sampler missed sent packets: "
              + " ".join(f"{k}x{n}" for k, n in unattributed.most_common(5)))
        return 4
    print("CLEAN")
    return 0


if __name__ == "__main__":
    sys.exit(main())
