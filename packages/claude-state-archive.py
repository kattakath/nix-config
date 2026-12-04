"""claude-state-archive: age-encrypted archives of Claude Code state, to a Drive folder.

The design is the recovery study's § 3 "Claude state" (2026-12-03): per profile, a
SEALED archive for every finished calendar month, kept forever, plus ONE month-to-date
(MTD) archive that every run rewrites. Pipeline, streamed with no plaintext on disk:

    tar (file list on stdin) | zstd -6 | age -R <recipients>  ->  <dest>/<profile>/<name>.tmp -> rename

  claude-<profile>-YYYY-MM.sealed.tar.zst.age
      every DATED file (config `dated`, minus `datedExclude`) whose mtime falls in that
      month. Catch-up: every run seals each finished month, from the month of the oldest
      dated file to last month, that has no sealed file yet, so a Mac that was off on the
      1st loses nothing. A month with no such file gets no archive. A sealed file is never
      rewritten, so a file that ARRIVES later carrying an mtime inside an already-sealed
      month (copied in with its old date) is in no archive until it is modified again.
  claude-<profile>-mtd.tar.zst.age
      dated files modified since the 1st, PLUS the small set in full (config `full`,
      relative to the profile root, globs allowed; `extra`, absolute paths such as
      ~/.claude.json and the gcp-foundation tfstate). Written only AFTER every missing
      month is sealed, so day 1 never replaces last month's only copy.

Memory sits in the small set and in `datedExclude`: it restores from the MTD alone, so a
memory file the operator deleted does not come back from an old sealed month.

Archive paths are relative to $HOME, so a restore is `tar -x -C ~` (sealed months
oldest-first, then the MTD). The file list goes to tar on a pipe and is never written
or logged: project directory names are data. Output is names of archives, counts and sizes.

Config (--config, JSON, rendered by modules/home/claude-state-archive.nix): recipientsFile,
stateDirName, profiles[{name, root, dated, datedExclude, full, extra}]. With no --config the
tool refuses to run, so a stray invocation can never pick a tree on its own.

Destination: CLAUDE_STATE_ARCHIVE_DEST, else $XDG_CONFIG_HOME/nix-config/claude-state-archive-dest,
a symlink the operator points at the Drive folder. Absent or not a directory = exit 2.
Status: $XDG_STATE_HOME/<stateDirName>/status.json (per-profile lastSuccess, destTotalBytes, destOnDiskBytes),
which fleet-gauges re-sends hourly.

--dry-run-roundtrip encrypts a small synthetic payload to the configured recipients and
decrypts it with --identity (default ~/.config/age/yubikey-agenix-primary.txt; the YubiKey
asks for PIN and touch at a TTY). It prints ROUNDTRIP OK or ROUNDTRIP FAIL and removes its
temporary files. It reads and writes no Claude state.
"""

import argparse
import datetime
import fcntl
import fnmatch
import glob
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

SUFFIX = ".tar.zst.age"
DEST_LINK = "claude-state-archive-dest"


def log(msg):
    print(f"claude-state-archive: {msg}", file=sys.stderr, flush=True)


def home():
    return os.environ["HOME"]


def xdg(var, default):
    return os.environ.get(var) or os.path.join(home(), default)


def dest_root():
    """The resolved destination directory, or SystemExit(2). Never a silent fallback."""
    link = os.environ.get("CLAUDE_STATE_ARCHIVE_DEST") or os.path.join(
        xdg("XDG_CONFIG_HOME", ".config"), "nix-config", DEST_LINK)
    if not os.path.lexists(link):
        log(f"FAILED: destination {link} does not exist. Point it at the archive's Drive "
            f"folder (docs/new-mac-runbook.md, hand-placed files): ln -s '<folder>' {link}")
        raise SystemExit(2)
    real = os.path.realpath(link)
    if not os.path.isdir(real):
        log(f"FAILED: destination {link} does not resolve to a directory (Drive not mounted?)")
        raise SystemExit(2)
    return real


# ---- months ---------------------------------------------------------------------------

def month_key(ts):
    d = datetime.datetime.fromtimestamp(ts)
    return (d.year, d.month)


def month_bounds(ym):
    y, m = ym
    start = datetime.datetime(y, m, 1).timestamp()
    ny, nm = (y + 1, 1) if m == 12 else (y, m + 1)
    return start, datetime.datetime(ny, nm, 1).timestamp()


def months_between(first, last):
    """Inclusive (y, m) range."""
    y, m = first
    while (y, m) <= last:
        yield (y, m)
        y, m = (y + 1, 1) if m == 12 else (y, m + 1)


def prev_month(ym):
    y, m = ym
    return (y - 1, 12) if m == 1 else (y, m - 1)


def sealed_name(profile, ym):
    return f"claude-{profile}-{ym[0]:04d}-{ym[1]:02d}.sealed{SUFFIX}"


def mtd_name(profile):
    return f"claude-{profile}-mtd{SUFFIX}"


# ---- selection ------------------------------------------------------------------------

def rel_home(path):
    """Path relative to $HOME, or None when it lies outside (tar -C ~ cannot hold it)."""
    rel = os.path.relpath(os.path.abspath(path), home())
    return None if rel == ".." or rel.startswith("../") else rel


def walk_files(top):
    """Regular files and symlinks under top (a symlink is archived as a link, never followed)."""
    if os.path.islink(top) or os.path.isfile(top):
        yield top
        return
    for dp, dns, fns in os.walk(top):
        for n in list(dns):
            if os.path.islink(os.path.join(dp, n)):
                yield os.path.join(dp, n)
        for n in fns:
            yield os.path.join(dp, n)


def expand(root, patterns):
    out = []
    for pat in patterns:
        out.extend(sorted(glob.glob(os.path.join(root, pat))))
    return out


def excluded(rel_to_root, patterns):
    parts = rel_to_root.split(os.sep)
    for pat in patterns:
        n = len(pat.split("/"))
        if len(parts) >= n and fnmatch.fnmatchcase("/".join(parts[:n]), pat):
            return True
    return False


def dated_files(profile):
    """[(path, mtime)] of the dated set."""
    root = profile["root"]
    out = []
    for top in expand(root, profile.get("dated", [])):
        for p in walk_files(top):
            if excluded(os.path.relpath(p, root), profile.get("datedExclude", [])):
                continue
            try:
                out.append((p, os.lstat(p).st_mtime))
            except OSError:
                continue  # vanished between listing and stat
    return out


def full_files(profile):
    out = []
    for top in expand(profile["root"], profile.get("full", [])):
        out.extend(walk_files(top))
    for p in profile.get("extra", []):
        if os.path.lexists(p):
            out.extend(walk_files(p))
        else:
            log(f"{profile['name']}: small-set path absent, skipped: {rel_home(p) or p}")
    return out


# ---- the pipeline ---------------------------------------------------------------------

def write_archive(paths, final, recipients_file):
    """tar | zstd | age into final.tmp, then rename. Returns the file count."""
    rels = sorted({r for r in (rel_home(p) for p in paths) if r is not None})
    tmp = final + ".tmp"
    tar = subprocess.Popen(
        ["tar", "-C", home(), "--null", "--no-recursion", "--ignore-failed-read",
         "-T", "-", "-cf", "-"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    zst = subprocess.Popen(["zstd", "-q", "-T0", "-6", "-c"], stdin=tar.stdout, stdout=subprocess.PIPE)
    tar.stdout.close()
    age = subprocess.Popen(["age", "-R", recipients_file, "-o", tmp], stdin=zst.stdout)
    zst.stdout.close()
    try:
        tar.stdin.write(b"".join(r.encode() + b"\0" for r in rels))
    except BrokenPipeError:
        pass
    tar.stdin.close()
    rc = (tar.wait(), zst.wait(), age.wait())
    # GNU tar exit 1 = "some files differ": a live transcript grew while it was read.
    # The archive holds a consistent prefix of it; the next run takes the rest.
    if rc[0] not in (0, 1) or rc[1] or rc[2]:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise RuntimeError(f"pipeline failed (tar {rc[0]}, zstd {rc[1]}, age {rc[2]})")
    os.replace(tmp, final)
    return len(rels)


def archive_profile(profile, dest, recipients_file, now):
    name = profile["name"]
    outdir = os.path.join(dest, name)
    os.makedirs(outdir, exist_ok=True)
    for f in os.listdir(outdir):
        if f.endswith(".tmp"):  # a run that died mid-write; never a final name
            os.remove(os.path.join(outdir, f))
    dated = dated_files(profile)
    this_month = month_key(now)
    last = prev_month(this_month)
    if dated:
        first = min(month_key(m) for _, m in dated)
        for ym in months_between(first, last):
            final = os.path.join(outdir, sealed_name(name, ym))
            if os.path.exists(final):
                continue
            lo, hi = month_bounds(ym)
            month = [p for p, m in dated if lo <= m < hi]
            if not month:  # nothing changed that month (or a stray old mtime): no archive
                continue
            n = write_archive(month, final, recipients_file)
            log(f"{name}: sealed {os.path.basename(final)}: {n} files, {os.path.getsize(final)} bytes")
    lo, _ = month_bounds(this_month)
    paths = [p for p, m in dated if m >= lo] + full_files(profile)
    final = os.path.join(outdir, mtd_name(name))
    n = write_archive(paths, final, recipients_file)
    log(f"{name}: wrote {os.path.basename(final)}: {n} files, {os.path.getsize(final)} bytes")


def tree_bytes(top):
    """(apparent st_size, on-disk st_blocks*512). The pool guard reads apparent: an
    online-only Drive file has ~0 blocks. On-disk ~= apparent means the folder is still
    kept on the Mac's disk (the runbook's Online-only click is missing)."""
    total = disk = 0
    for dp, _, fns in os.walk(top):
        for n in fns:
            try:
                st = os.lstat(os.path.join(dp, n))
            except OSError:
                continue
            total += st.st_size
            disk += st.st_blocks * 512
    return total, disk


def save_status(path, profiles, ok, dest):
    try:
        with open(path) as f:
            status = json.load(f)
    except (OSError, ValueError):
        status = {}
    prev = status.get("profiles", {})
    now = time.time()
    status["profiles"] = {p: {"lastSuccess": now if ok.get(p) else (prev.get(p) or {}).get("lastSuccess")}
                          for p in profiles}
    status["destTotalBytes"], status["destOnDiskBytes"] = tree_bytes(dest)
    status["updated"] = now
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(status, f, indent=2)
    os.replace(tmp, path)


def run(cfg, now):
    dest = dest_root()
    state = os.path.join(xdg("XDG_STATE_HOME", ".local/state"), cfg["stateDirName"])
    os.makedirs(state, mode=0o700, exist_ok=True)
    lock = open(os.path.join(state, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("another run holds the lock; nothing to do")
        return 0
    ok = {}
    for profile in cfg["profiles"]:
        try:
            if not os.path.isdir(profile["root"]):
                raise RuntimeError("profile root is not a directory")
            archive_profile(profile, dest, cfg["recipientsFile"], now)
            ok[profile["name"]] = True
        except Exception as e:  # noqa: BLE001 - one profile's failure must not stop the other
            ok[profile["name"]] = False
            log(f"FAILED {profile['name']}: {type(e).__name__}: {e}")
    save_status(os.path.join(state, "status.json"), [p["name"] for p in cfg["profiles"]], ok, dest)
    failed = [p for p, v in ok.items() if not v]
    log(f"done: {len(ok) - len(failed)} profile(s) ok, {len(failed)} failed")
    return 1 if failed else 0


def roundtrip(cfg, identity):
    tmp = tempfile.mkdtemp(prefix="claude-state-roundtrip.")
    try:
        payload = b"claude-state-archive roundtrip " + secrets.token_hex(32).encode() + b"\n"
        enc, dec = os.path.join(tmp, "p.age"), os.path.join(tmp, "p.out")
        e = subprocess.run(["age", "-R", cfg["recipientsFile"], "-o", enc], input=payload)
        d = subprocess.run(["age", "-d", "-i", identity, "-o", dec, enc]) if e.returncode == 0 else e
        good = d.returncode == 0 and open(dec, "rb").read() == payload
    except Exception as ex:  # noqa: BLE001
        log(f"{type(ex).__name__}")
        good = False
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("ROUNDTRIP OK" if good else "ROUNDTRIP FAIL")
    return 0 if good else 1


def main(argv=None):
    ap = argparse.ArgumentParser(prog="claude-state-archive", description=__doc__.split("\n")[0])
    ap.add_argument("--config", help="the JSON config (the Nix wrapper passes it)")
    ap.add_argument("--now", help="YYYY-MM-DD, for tests: the run's date")
    ap.add_argument("--dry-run-roundtrip", action="store_true",
                    help="encrypt a synthetic payload to the real recipients, decrypt it with --identity")
    ap.add_argument("--identity", default=os.path.join(home(), ".config", "age", "yubikey-agenix-primary.txt"))
    a = ap.parse_args(argv)
    if not a.config:
        log("no --config: refusing to guess which trees to archive")
        return 2
    with open(a.config) as f:
        cfg = json.load(f)
    if a.dry_run_roundtrip:
        return roundtrip(cfg, a.identity)
    now = (datetime.datetime.strptime(a.now, "%Y-%m-%d").timestamp() + 43200) if a.now else time.time()
    return run(cfg, now)


if __name__ == "__main__":
    sys.exit(main())
