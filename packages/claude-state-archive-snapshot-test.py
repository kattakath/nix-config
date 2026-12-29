"""Fixture test for a snapshot set (checks.<system>.claude-state-archive-snapshot-fixture).

Usage: claude-state-archive-snapshot-test.py <claude-state-archive executable> <its .py source>
Needs age, age-keygen, zstd, tar and rclone on PATH. The source is a synthetic LOCAL tree,
which is rclone's local backend: the same lsjson/copy/MD5 path the Mac runs against Drive.
Every key is a throwaway identity made here; nothing outside the temp dir is touched.

Proves (the cloud-storage plan's Verification 3-5): a missing include list or destination
refuses; the first snapshot holds exactly the include set and decrypts; its sidecar matches;
the kit is written; a second run in the same month writes nothing; keep-2 prunes the oldest
copy only after the new one is written; 30% fewer files freezes; a run while frozen writes
nothing; --accept unfreezes and the next run writes; 30% changed content freezes; --verify
catches a truncated copy; a native export missing or 0 bytes trips the guard (unit level:
the local backend has no native files); --dry-run-roundtrip works with this config.
"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile

TOOL, SRC = sys.argv[1], sys.argv[2]
failures = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures.append(what)


def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def keygen(path):
    subprocess.run(["age-keygen", "-o", path], check=True, capture_output=True)
    return subprocess.run(["age-keygen", "-y", path], check=True, capture_output=True, text=True).stdout.strip()


def members(archive, identity):
    dec = subprocess.run(["age", "-d", "-i", identity, archive], check=True, capture_output=True).stdout
    raw = subprocess.run(["zstd", "-d", "-c"], input=dec, check=True, capture_output=True).stdout
    listing = subprocess.run(["tar", "-tf", "-"], input=raw, check=True, capture_output=True).stdout
    return {m[2:] if m.startswith("./") else m for m in listing.decode().splitlines()}


tmp = tempfile.mkdtemp(prefix="snapshot-test.")
home = os.path.join(tmp, "home")
cfgdir = os.path.join(home, ".config", "nix-config")
os.makedirs(cfgdir)
src = os.path.join(tmp, "drive")
dest = os.path.join(tmp, "cloud", "Backups", "drive-critical")
os.makedirs(dest)
identity = os.path.join(tmp, "id.txt")
recip = os.path.join(tmp, "recipients.txt")
put(recip, keygen(identity) + "\n")

for i in range(20):
    put(os.path.join(src, "01", f"doc{i:02d}.txt"), f"content {i} " * 10)
put(os.path.join(src, "Machine Config", "notes.txt"), "machine notes")
put(os.path.join(src, "Machine Config", "WireGuard", "wg0.conf"), "excluded")
put(os.path.join(src, "Elsewhere", "x.txt"), "excluded")
include = os.path.join(tmp, "include.txt")
put(include, "+ /01/**\n- /Machine Config/WireGuard/**\n+ /Machine Config/**\n- **\n")

cfg = {
    "kind": "snapshot", "name": "drive-critical", "recipientsFile": recip,
    "stateDirName": "snap-state", "remote": src, "rcloneArgs": [], "tokenCommand": None,
    "includeLink": "drive-critical-include", "destLink": "drive-critical-dest",
    "keep": 2, "guard": {"countDropPct": 20, "bytesDropPct": 20, "changedPct": 20},
    "integrityDays": 28, "uploadCheck": None, "uploadWaitSeconds": 0,
    "kitDir": "../../Bootstrap", "kitText": "# Bootstrap\n",
}
cfg_path = os.path.join(tmp, "cfg.json")
with open(cfg_path, "w") as f:
    json.dump(cfg, f)
state = os.path.join(home, ".local", "state", "snap-state")


def run(*args):
    env = {"PATH": os.environ["PATH"], "HOME": home, "TMPDIR": tmp}
    return subprocess.run([TOOL, "--config", cfg_path, *args], env=env, capture_output=True, text=True)


def copies():
    return sorted(f for f in os.listdir(dest) if f.endswith(".tar.zst.age"))


def status():
    with open(os.path.join(state, "status.json")) as f:
        return json.load(f)


# refusals
r = run("--now", "2026-01-05")
check(r.returncode == 2, f"no destination link -> exit 2 (got {r.returncode})")
os.symlink(dest, os.path.join(cfgdir, "drive-critical-dest"))
r = run("--now", "2026-01-05")
check(r.returncode == 2 and not copies(), f"no include list -> exit 2, nothing written (got {r.returncode})")
os.symlink(include, os.path.join(cfgdir, "drive-critical-include"))

# first snapshot = the baseline
r = run("--now", "2026-01-05")
check(r.returncode == 0, f"first run exit 0 (got {r.returncode}: {r.stderr.strip()[-300:]})")
c = copies()
check(len(c) == 1 and c[0].startswith("drive-critical-2026-01-05"), f"one January copy (got {c})")
m = members(os.path.join(dest, c[0]), identity) if c else set()
want = {f"01/doc{i:02d}.txt" for i in range(20)} | {"Machine Config/notes.txt"}
check(want <= m, "every included file is in the copy")
check(not any("WireGuard" in x or "Elsewhere" in x for x in m), "excluded paths are absent")
side = open(os.path.join(dest, c[0] + ".sha256")).read().split()[0] if c else ""
check(side == status()["copies"][c[0]]["sha256"], "the sidecar matches the recorded SHA-256")
check(os.path.isfile(os.path.join(tmp, "cloud", "Bootstrap", "README.md")), "the kit README is written")
check(status().get("uploaded") is True and status().get("lastSuccess"), "status: uploaded and lastSuccess")
check(not [f for f in os.listdir(dest) if f.endswith(".tmp")], "no .tmp left in the destination")
check(not [f for f in os.listdir(tmp) if f.startswith("drive-critical.")], "the staging dir is removed")

r = run("--now", "2026-01-20")
check(r.returncode == 0 and copies() == c, "a second run in the same month writes nothing")

# keep-2
run("--now", "2026-02-05")
run("--now", "2026-03-05")
c = copies()
check(len(c) == 2 and c[0].startswith("drive-critical-2026-02") and c[1].startswith("drive-critical-2026-03"),
      f"keep-2 pruned January (got {c})")
check(set(status()["copies"]) == set(c), "status lists exactly the kept copies")
check(not os.path.exists(os.path.join(dest, "drive-critical-2026-01-05T1200.tar.zst.age.sha256")),
      "the pruned copy's sidecar is gone")

# guard: 30% fewer files
for i in range(6):
    os.remove(os.path.join(src, "01", f"doc{i:02d}.txt"))
r = run("--now", "2026-04-05")
check(r.returncode == 0 and copies() == c, "30% fewer files: nothing written")
check(bool(status().get("frozen")) and os.path.exists(os.path.join(state, "pending.json")), "frozen, pending kept")
r = run("--now", "2026-04-06")
check(copies() == c and "FROZEN" in r.stderr, "a run while frozen writes nothing")
r = run("--accept")
check(r.returncode == 0 and not status().get("frozen"), "--accept unfreezes")
run("--now", "2026-04-07")
check(copies()[-1].startswith("drive-critical-2026-04"), "after --accept the next run writes")

# guard: 30% changed content (same sizes, so only the MD5 sees it)
for i in range(6, 11):
    p = os.path.join(src, "01", f"doc{i:02d}.txt")
    put(p, open(p).read().replace("content", "CONTENT"))
before = copies()
run("--now", "2026-05-05")
check(copies() == before and bool(status().get("frozen")), "30% changed content freezes")
run("--accept")

# integrity
victim = os.path.join(dest, copies()[0])
with open(victim, "r+b") as f:
    f.truncate(100)
r = run("--verify")
check(r.returncode == 4 and status().get("integrityOk") is False, f"--verify catches a truncated copy (rc {r.returncode})")

# natives (unit level)
spec = importlib.util.spec_from_file_location("csa", SRC)
csa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(csa)
tree = os.path.join(tmp, "ntree")
put(os.path.join(tree, "Plan.docx"), "x")
open(os.path.join(tree, "Empty.xlsx"), "w").close()
listing = [{"Path": "Plan.docx", "Size": -1}, {"Path": "Empty.xlsx", "Size": -1},
           {"Path": "Gone.pdf", "Size": -1}, {"Path": "a.bin", "Size": 1, "Hashes": {"md5": "x"}}]
put(os.path.join(tree, "a.bin"), "1")
man = csa.build_manifest(listing, tree)
check(man["natives"] == 3 and man["zeroByteExports"] == 1 and man["missing"] == 1, f"native counts ({man})")
why = csa.guard_reasons(None, man, cfg["guard"])
check(len(why) == 2, f"a missing and a 0-byte export both trip, even with no baseline ({why})")
# An evicted iCloud copy reads short (empty) with no error: unknown, never a hash.
check(csa.sha256_file(os.path.join(tree, "a.bin"), want_bytes=999) is None,
      "a short read is unknown (None), never the hash of what came back")
check(csa.sha256_file(os.path.join(tree, "a.bin")) is not None, "a full read hashes")

r = run("--dry-run-roundtrip", "--identity", identity)
check(r.returncode == 0 and "ROUNDTRIP OK" in r.stdout, "--dry-run-roundtrip OK with this config")

print(f"{len(failures)} failure(s)")
sys.exit(1 if failures else 0)
