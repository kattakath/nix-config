"""checks.<system>.raspberry-wifi-conf: the renderer against the REAL parser.

usage: raspberry-wifi-conf-test.py RENDERER WPA_SUPPLICANT WPA_PASSPHRASE

Every SSID and passphrase here is synthetic. Each generated conf is handed to
the pinned wpa_supplicant in its own validate-only mode: `-c FILE` with no
`-i` calls wpa_supplicant_parse_config (main.c -> wpa_supplicant.c), the same
wpa_config_read the Pi runs at boot, and exits 0 only if the WHOLE file
parses. `-dd -K` makes it dump what it parsed (keys included, safe for
synthetic ones), and the test compares those BYTES to what was meant: "no
error" alone would pass the old backslash-doubling bug, which parsed fine and
planted the wrong SSID. wpa_passphrase is a second, independent witness for
every PBKDF2 PMK. Two negative controls prove the instrument can fail.
"""

import hashlib
import re
import subprocess
import sys
import tempfile

RENDER, WPA, WPAP = sys.argv[1:4]
KM = {"wpa2": 0x2, "sae": 0x400}  # src/common/defs.h WPA_KEY_MGMT_PSK / _SAE
results = []


def die(msg):
    sys.stderr.write("raspberry-wifi-conf-test: FAIL: %s\n" % msg)
    sys.exit(1)


def rec(ssid, pw, sec="", band="", role=""):
    return [x.encode() if isinstance(x, str) else x
            for x in (ssid, pw, sec, band, role)]


def render(nets, country="CA"):
    data = b"".join(f + b"\0" for net in nets for f in net)
    return subprocess.run([RENDER, "--country", country], input=data,
                          capture_output=True)


def parse(conf):
    with tempfile.NamedTemporaryFile("wb", suffix=".conf") as f:
        f.write(conf)
        f.flush()
        p = subprocess.run(["timeout", "20", WPA, "-c", f.name, "-dd", "-K"],
                           capture_output=True)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def dumps(log):
    """Per network block: the parser's own view of what it read."""
    blocks = []
    lines = log.splitlines()
    i = 0
    while i < len(lines):
        ln = lines[i]
        if "start of a new network block" in ln:
            blocks.append({})
        m = re.match(r"(ssid|sae_password) - hexdump_ascii\(len=(\d+)\):$", ln)
        if m and blocks:
            n, got = int(m.group(2)), b""
            while len(got) < n:
                i += 1
                toks = lines[i].split()[:min(16, n - len(got))]
                got += bytes(int(t, 16) for t in toks)
            blocks[-1][m.group(1)] = got
        m = re.match(r"PSK(?: \(from passphrase\))? - hexdump\(len=32\):"
                     r"((?: [0-9a-f]{2}){32})$", ln)
        if m and blocks:
            blocks[-1]["pmk"] = bytes.fromhex(m.group(1).replace(" ", ""))
        m = re.match(r"(key_mgmt): 0x([0-9a-f]+)$", ln)
        if m and blocks:
            blocks[-1]["key_mgmt"] = int(m.group(2), 16)
        m = re.match(r"(priority|ieee80211w)=(-?\d+) \(", ln)
        if m and blocks:
            blocks[-1][m.group(1)] = int(m.group(2))
        i += 1
    return blocks


def witness(ssid, pw):
    """wpa_passphrase's PMK, passphrase on stdin (wpa_passphrase.c)."""
    p = subprocess.run([WPAP, ssid], input=pw + b"\n", capture_output=True)
    m = re.search(rb"^\tpsk=([0-9a-f]{64})$", p.stdout, re.M)
    if not m:
        die("wpa_passphrase gave no psk for a valid synthetic passphrase")
    return bytes.fromhex(m.group(1).decode())


def expect_blocks(nets):
    """What the parser must report, block by block, in order."""
    out = []
    for ssid, pw, sec, band, role in nets:
        kinds = {b"": ["wpa2"], b"wpa2": ["wpa2"], b"wpa3": ["sae"],
                 b"transition": ["sae", "wpa2"]}[sec]
        for k in kinds:
            e = {"ssid": ssid, "key_mgmt": KM[k]}
            if k == "sae":
                e["sae_password"] = pw
                e["ieee80211w"] = 2
            else:
                pmk = hashlib.pbkdf2_hmac("sha1", pw, ssid, 4096, 32)
                if witness(ssid, pw) != pmk:
                    die("hashlib and wpa_passphrase disagree on a PMK")
                e["pmk"] = pmk
            out.append(e)
    n = len(out)
    if n > 1:
        for j, e in enumerate(out):
            e["priority"] = n - j
    return out


def mismatches(want, got):
    if len(want) != len(got):
        return ["%d blocks parsed, %d expected" % (len(got), len(want))]
    bad = []
    for j, (w, g) in enumerate(zip(want, got), 1):
        for k, v in w.items():
            if g.get(k) != v:
                bad.append("block %d %s" % (j, k))
    return bad


def ok(name, nets, country="CA", must=()):
    p = render(nets, country)
    if p.returncode != 0:
        die("%s: renderer exited %d: %s" % (name, p.returncode,
                                           p.stderr.decode()))
    for needle in must:
        if needle.encode() not in p.stdout:
            die("%s: conf lacks %r" % (name, needle))
    rc, log = parse(p.stdout)
    if rc != 0 or "Parsing succeeded" not in log:
        die("%s: wpa_supplicant rejected the conf (rc=%d)" % (name, rc))
    bad = mismatches(expect_blocks(nets), dumps(log))
    if bad:
        die("%s: parsed bytes differ: %s" % (name, ", ".join(bad)))
    results.append("ok  parsed+bytes  %s" % name)


def refused(name, nets, idx, field, country="CA"):
    p = render(nets, country)
    err = p.stderr.decode("utf-8", "replace")
    if p.returncode != 6:
        die("%s: expected exit 6, got %d" % (name, p.returncode))
    if p.stdout:
        die("%s: printed a conf despite refusing" % name)
    if "network %d: %s" % (idx, field) not in err:
        die("%s: stderr does not name network %d %s" % (name, idx, field))
    for net in nets:
        if len(net[1]) >= 4 and net[1] in p.stderr:
            die("%s: a passphrase reached stderr" % name)
    results.append("ok  refused(6)    %s" % name)


A = "fixture-ascii"
PW = "synthetic-pass-1"
ok("ascii ssid + passphrase, wpa2 default", [rec(A, PW)],
   must=['ssid="fixture-ascii"', 'psk="synthetic-pass-1"', "key_mgmt=WPA-PSK"])
ok("explicit security=wpa2", [rec(A, PW, "wpa2")])
ok("non-ASCII passphrase -> PBKDF2 PMK", [rec(A, "synthétique-пароль-✓")])
ok("non-ASCII ssid -> hex ssid + decoded comment",
   [rec("fixture-☕-café", PW)], must=["# ssid (decoded): fixture-☕-café"])
ok("quote in ssid -> hex ssid", [rec('fix"ture', PW)])
ok("backslash in ssid and passphrase, written raw",
   [rec("fix\\ture", "pass\\word\\1")],
   must=['ssid="fix\\ture"', 'psk="pass\\word\\1"'])
ok("quote then # in passphrase -> PMK", [rec(A, 'pa"ss#word"x')])
ok("# in quoted ssid survives comment stripping", [rec("fix#ture", PW)])
ok("63-byte passphrase", [rec(A, "p" * 63)])
ok("8-byte passphrase", [rec(A, "p" * 8)])
ok("63-byte non-ASCII passphrase", [rec(A, "é" * 31 + "p")])
ok("32-byte ssid", [rec("s" * 32, PW)])
ok("wpa3 -> SAE + PMF", [rec(A, PW, "wpa3")],
   must=["key_mgmt=SAE", "ieee80211w=2", 'sae_password="synthetic-pass-1"'])
ok("wpa3 non-ASCII password -> hex sae_password",
   [rec(A, "synthétique-✓", "wpa3")])
ok("transition -> SAE block over WPA-PSK block",
   [rec(A, PW, "transition")])
ok("transition between two networks: strict priority order",
   [rec("fixture-one", PW), rec("fixture-two", PW, "transition"),
    rec("fixture-three", PW)])
ok("roster order: primary over failover",
   [rec("fixture-primary", PW, role="primary"),
    rec("fixture-☎-failover", PW, role="failover")],
   must=["# role: primary", "priority=2"])
ok("band 2.4 in CA -> channels 1-11", [rec(A, PW, band="2.4")],
   must=["freq_list=2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462\n"])
ok("band 2.4 in DE -> channels 1-13", [rec(A, PW, band="2.4")],
   country="DE", must=[" 2462 2467 2472\n"])
ok("band 5", [rec(A, PW, band="5")], must=["freq_list=5180 ", " 5825\n"])
ok("band any = no freq_list", [rec(A, PW, band="any")])
ok("newline in ssid -> hex ssid, escaped comment",
   [rec("fix\nnetwork={", PW)])

refused("7-byte passphrase", [rec(A, "p" * 7)], 1, "passphrase")
refused("64-byte passphrase", [rec(A, "p" * 64)], 1, "passphrase")
refused("control char in passphrase", [rec(A, "synthetic\tpass")], 1,
        "passphrase")
refused("empty ssid", [rec("", PW)], 1, "ssid")
refused("33-byte ssid", [rec("s" * 33, PW)], 1, "ssid")
refused("unknown security", [rec(A, PW, "wep")], 1, "security")
refused("unknown band", [rec(A, PW, band="6")], 1, "band")
refused("newline in role", [rec(A, PW, role="x\nnetwork={")], 1, "role")
p = render([rec(A, PW)], country="C1")
if p.returncode != 6 or p.stdout:
    die("bad country: expected exit 6 and no conf, got %d" % p.returncode)
results.append("ok  refused(6)    bad country")
refused("one bad block refuses the whole file",
        [rec("fixture-good", PW), rec("fixture-bad", "short")], 2,
        "passphrase")

# ---- negative controls: the instrument must be able to say no -----------------
# 1. The old generator hex-dumped a non-ASCII passphrase as `psk=<hex>`. The
#    real parser must reject it, and with it the GOOD block beside it.
old = ('country=CA\nnetwork={\n    ssid="fixture-good"\n    psk="%s"\n'
       '    priority=2\n}\nnetwork={\n    ssid="fixture-bad"\n    psk=%s\n'
       '    priority=1\n}\n' % (PW, "synthétique".encode().hex())).encode()
rc, log = parse(old)
if rc == 0 or "Parsing failed" not in log:
    die("negative control 1: the parser accepted a hex-dumped passphrase")
results.append("ok  control       old hex-passphrase conf: parse FAILED, "
               "good block lost with it")
# 2. The old quote() doubled backslashes. It parses, and the byte comparison
#    must catch the wrong SSID.
old = b'country=CA\nnetwork={\n    ssid="fix\\\\ture"\n    psk="%s"\n}\n' % (
    PW.encode())
rc, log = parse(old)
if rc != 0:
    die("negative control 2: expected the escaped conf to parse")
if not mismatches(expect_blocks([rec("fix\\ture", PW)]), dumps(log)):
    die("negative control 2: byte comparison missed a doubled backslash")
results.append("ok  control       old backslash-doubling conf: parses, "
               "bytes MISMATCH caught")

print("\n".join(results))
print("raspberry-wifi-conf: %d cases against wpa_supplicant's own parser"
      % len(results))
