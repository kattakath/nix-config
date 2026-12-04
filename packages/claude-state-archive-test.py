"""Fixture test for claude-state-archive (checks.<system>.claude-state-archive-fixture).

Usage: claude-state-archive-test.py <claude-state-archive executable>
Needs age, age-keygen, zstd and tar on PATH. Every tree is synthetic and every key is a
throwaway identity made here; nothing outside the sandbox's temp dir is read or written.

Proves: a bare run (no --config) refuses; a missing destination fails non-zero; the first
run seals every finished month (catch-up from the oldest file); a later run seals the month
that is now missing and never rewrites an existing sealed file; each archive decrypts with
the test identity; the excluded trees are absent; memory is only in the month-to-date
archive; the small set (history, .claude.json, the tfstate) is in it; no .tmp is left;
status.json carries both profiles; and --dry-run-roundtrip reports OK with the right
identity and FAIL with a wrong one.
"""

import datetime
import json
import os
import subprocess
import sys
import tempfile

TOOL = sys.argv[1]
failures = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures.append(what)


def ts(y, m, d):
    return datetime.datetime(y, m, d, 12).timestamp()


def put(path, text, when):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.utime(path, (when, when))


def keygen(path):
    subprocess.run(["age-keygen", "-o", path], check=True, capture_output=True)
    return subprocess.run(["age-keygen", "-y", path], check=True, capture_output=True, text=True).stdout.strip()


def members(archive, identity):
    dec = subprocess.run(["age", "-d", "-i", identity, archive], check=True, capture_output=True).stdout
    raw = subprocess.run(["zstd", "-d", "-c"], input=dec, check=True, capture_output=True).stdout
    listing = subprocess.run(["tar", "-tf", "-"], input=raw, check=True, capture_output=True).stdout
    return set(listing.decode().split())


def run(home, env_extra, *args):
    env = {"PATH": os.environ["PATH"], "HOME": home, **env_extra}
    return subprocess.run([TOOL, *args], env=env, capture_output=True, text=True)


t = tempfile.mkdtemp()
home = os.path.join(t, "home")
dest = os.path.join(t, "drive", "claude-state")
ident = os.path.join(t, "id.txt")
other = os.path.join(t, "other.txt")
rcpt = os.path.join(t, "recipients.txt")
with open(rcpt, "w") as f:
    f.write(keygen(ident) + "\n")
keygen(other)

P, W = os.path.join(home, ".claude"), os.path.join(home, ".claude-work")
AUG, OCT, NOV, DEC = ts(2026, 8, 3), ts(2026, 10, 9), ts(2026, 11, 20), ts(2026, 12, 2)
# personal: one transcript per month (and none in September, a gap month), a subagent and
# a tool result, memory, the small set
put(f"{P}/projects/p1/s-aug.jsonl", "aug\n", AUG)
put(f"{P}/projects/p1/s-oct.jsonl", "oct\n", OCT)
put(f"{P}/projects/p1/s-nov.jsonl", "nov\n", NOV)
put(f"{P}/projects/p1/s-nov/subagents/a.jsonl", "sub\n", NOV)
put(f"{P}/projects/p1/s-dec.jsonl", "dec\n", DEC)
put(f"{P}/projects/p1/s-dec/tool-results/r.txt", "tr\n", DEC)
put(f"{P}/projects/p1/memory/MEMORY.md", "mem\n", OCT)
put(f"{P}/history.jsonl", "h\n", OCT)
put(f"{P}/plans/plan.md", "plan\n", NOV)
put(f"{P}/skills/x/SKILL.md", "s\n", OCT)
put(f"{home}/.claude.json", "{}\n", DEC)
put(f"{home}/.local/state/nix-config-gcp-foundation/terraform.tfstate", "enc\n", OCT)
# rebuildable / disposable: must never appear
EXCLUDED = ["jobs/j/tmp/x", "plugins/cache/p/x", "file-history/f/x", "shell-snapshots/s.sh",
            "security/venv/x", "cache/c", "debug/d.txt", "telemetry/t", "paste-cache/p", "settings.json"]
for e in EXCLUDED:
    put(f"{P}/{e}", "x\n", NOV)
    put(f"{W}/{e}", "x\n", NOV)
# work: own transcripts and config, skills a symlink to personal's (as claude-profiles does)
put(f"{W}/projects/w1/s-nov.jsonl", "wnov\n", NOV)
put(f"{W}/projects/w1/memory/MEMORY.md", "wmem\n", NOV)
put(f"{W}/history.jsonl", "wh\n", NOV)
put(f"{W}/.claude.json", "{}\n", NOV)
put(f"{W}/plans/big.md", "wplan\n", NOV)
os.symlink(f"{P}/skills", f"{W}/skills")

MEM = ["projects/*/memory"]
cfg = {
    "recipientsFile": rcpt,
    "stateDirName": "nix-config-claude-state-archive",
    "profiles": [
        {"name": "personal", "root": P, "dated": ["projects", "plans"], "datedExclude": MEM,
         "full": MEM + ["history.jsonl", "skills", "plans"],
         "extra": [f"{home}/.claude.json", f"{home}/.local/state/nix-config-gcp-foundation/terraform.tfstate"]},
        {"name": "work", "root": W, "dated": ["projects", "plans"], "datedExclude": MEM,
         "full": MEM + ["history.jsonl", "skills"], "extra": [f"{W}/.claude.json"]},
    ],
}
cfgf = os.path.join(t, "cfg.json")
with open(cfgf, "w") as f:
    json.dump(cfg, f)
ENV = {"CLAUDE_STATE_ARCHIVE_DEST": os.path.join(t, "drive-link")}

# 1. refusals
r = run(home, ENV, "--now", "2026-11-15")
check(r.returncode == 2, "no --config: refuses (exit 2)")
r = run(home, ENV, "--config", cfgf, "--now", "2026-11-15")
check(r.returncode == 2 and "does not exist" in r.stderr, "missing destination: exit 2, loud message")
os.symlink(os.path.join(t, "nowhere"), ENV["CLAUDE_STATE_ARCHIVE_DEST"])
r = run(home, ENV, "--config", cfgf, "--now", "2026-11-15")
check(r.returncode == 2 and "does not resolve" in r.stderr, "dangling destination link: exit 2")
os.remove(ENV["CLAUDE_STATE_ARCHIVE_DEST"])
os.makedirs(dest)
os.symlink(dest, ENV["CLAUDE_STATE_ARCHIVE_DEST"])

# 2. first run in November: catch-up from the oldest file's month (Aug), skipping the empty
#    September, then the MTDs
r = run(home, ENV, "--config", cfgf, "--now", "2026-11-15")
check(r.returncode == 0, f"November run exits 0 ({r.returncode}: {r.stderr.strip()[-300:]})")
pd = os.path.join(dest, "personal")
check(sorted(os.listdir(pd)) == ["claude-personal-2026-08.sealed.tar.zst.age", "claude-personal-2026-10.sealed.tar.zst.age",
                                  "claude-personal-mtd.tar.zst.age"],
      f"November: personal holds Aug + Oct sealed (Sep, empty, gets none) + MTD ({sorted(os.listdir(pd))})")
oct_sealed = os.path.join(pd, "claude-personal-2026-10.sealed.tar.zst.age")
oct_stat = os.stat(oct_sealed)

# 3. December run: catch-up seals the now-missing November; October is not rewritten
r = run(home, ENV, "--config", cfgf, "--now", "2026-12-15")
check(r.returncode == 0, f"December run exits 0 ({r.returncode}: {r.stderr.strip()[-300:]})")
check(os.path.exists(os.path.join(pd, "claude-personal-2026-11.sealed.tar.zst.age")), "catch-up sealed the missing November")
s2 = os.stat(oct_sealed)
check((s2.st_ino, s2.st_mtime) == (oct_stat.st_ino, oct_stat.st_mtime), "October sealed file is never rewritten")
check(not any(f.endswith(".tmp") for d in os.listdir(dest) for f in os.listdir(os.path.join(dest, d))), "no .tmp left")

octm = members(oct_sealed, ident)
novm = members(os.path.join(pd, "claude-personal-2026-11.sealed.tar.zst.age"), ident)
mtd = members(os.path.join(pd, "claude-personal-mtd.tar.zst.age"), ident)
check(octm == {".claude/projects/p1/s-oct.jsonl"}, f"October holds only October's dated files ({sorted(octm)})")
check({".claude/projects/p1/s-nov.jsonl", ".claude/projects/p1/s-nov/subagents/a.jsonl", ".claude/plans/plan.md"} <= novm, "November holds its transcript, subagent, plan")
check(not any("/memory/" in m for m in octm | novm), "memory is in no sealed month")
want = {".claude/projects/p1/s-dec.jsonl", ".claude/projects/p1/s-dec/tool-results/r.txt", ".claude/projects/p1/memory/MEMORY.md",
        ".claude/history.jsonl", ".claude/skills/x/SKILL.md", ".claude/plans/plan.md", ".claude.json",
        ".local/state/nix-config-gcp-foundation/terraform.tfstate"}
check(want <= mtd, f"MTD holds December + the small set (missing: {sorted(want - mtd)})")
check(".claude/projects/p1/s-nov.jsonl" not in mtd, "MTD holds no earlier month's transcript")
allm = octm | novm | mtd
check(not any(m.startswith(f".claude/{e.split('/')[0]}") for e in EXCLUDED for m in allm), "personal: every excluded tree is absent")

wd = os.path.join(dest, "work")
wn = members(os.path.join(wd, "claude-work-2026-11.sealed.tar.zst.age"), ident)
wm = members(os.path.join(wd, "claude-work-mtd.tar.zst.age"), ident)
check({".claude-work/projects/w1/s-nov.jsonl", ".claude-work/plans/big.md"} <= wn, "work November sealed holds its transcript and plan")
check({".claude-work/projects/w1/memory/MEMORY.md", ".claude-work/history.jsonl", ".claude-work/.claude.json", ".claude-work/skills"} <= wm,
      "work MTD holds memory, history, .claude.json, the skills link")
check(".claude-work/plans/big.md" not in wm, "work plans/ is not in the daily full set")
check(not any(m.startswith(f".claude-work/{e.split('/')[0]}") for e in EXCLUDED for m in wn | wm), "work: every excluded tree is absent")

with open(os.path.join(home, ".local/state/nix-config-claude-state-archive/status.json")) as f:
    st = json.load(f)
check(all(st["profiles"][p]["lastSuccess"] for p in ("personal", "work")), "status.json: both profiles succeeded")
real = sum(os.path.getsize(os.path.join(dp, n)) for dp, _, ns in os.walk(dest) for n in ns)
check(st["destTotalBytes"] == real, f"status.json: destTotalBytes = the tree's apparent size ({real})")
blocks = sum(os.lstat(os.path.join(dp, n)).st_blocks * 512 for dp, _, ns in os.walk(dest) for n in ns)
check(st["destOnDiskBytes"] == blocks, f"status.json: destOnDiskBytes = the tree's st_blocks*512 ({blocks})")

# 4. a broken profile fails the run but not the other profile
bad = dict(cfg, profiles=cfg["profiles"] + [{"name": "ghost", "root": os.path.join(home, "absent"), "dated": [], "full": []}])
with open(cfgf, "w") as f:
    json.dump(bad, f)
r = run(home, ENV, "--config", cfgf, "--now", "2026-12-16")
with open(os.path.join(home, ".local/state/nix-config-claude-state-archive/status.json")) as f:
    st = json.load(f)
check(r.returncode == 1 and st["profiles"]["ghost"]["lastSuccess"] is None and st["profiles"]["personal"]["lastSuccess"],
      "one failing profile: exit 1, its lastSuccess null, the others still stamped")
with open(cfgf, "w") as f:
    json.dump(cfg, f)

# 5. the roundtrip mode
r = run(home, ENV, "--config", cfgf, "--dry-run-roundtrip", "--identity", ident)
check(r.returncode == 0 and r.stdout.strip() == "ROUNDTRIP OK", "roundtrip with the right identity: ROUNDTRIP OK")
r = run(home, ENV, "--config", cfgf, "--dry-run-roundtrip", "--identity", other)
check(r.returncode == 1 and r.stdout.strip() == "ROUNDTRIP FAIL", "roundtrip with a wrong identity: ROUNDTRIP FAIL")

print(f"{len(failures)} failure(s)")
sys.exit(1 if failures else 0)
