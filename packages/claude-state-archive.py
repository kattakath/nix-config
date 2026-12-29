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

SNAPSHOT SETS (config `kind: "snapshot"`, e.g. drive-critical; the cloud-storage plan's
Step 3, 2026-12-29). A different shape from the sealed+MTD profiles above: each run that
finds no copy for the current month takes a WHOLE snapshot of an rclone source, and the
destination keeps the `keep` newest copies. One code path serves both source kinds: an
rclone remote (`:drive:` with an impersonated token from `tokenCommand`) or a local tree
(any local path is rclone's local backend, which also has MD5, so the fixture runs the
same code the Mac runs).

    rclone lsjson + copy (filter = the hand-placed include file) -> 0700 staging
    -> damage guard vs the last ACCEPTED manifest
    -> tar | zstd | age into staging -> SHA-256 -> copy into <dest>/.<name>.tmp -> rename
    -> wait for the upload-confirmed signal -> only then prune copies past `keep`

  The include file ($XDG_CONFIG_HOME/nix-config/<includeLink>) is an rclone filter file
  (`+ /01/**`, `- **`), hand-placed by the operator: folder names are data. The
  destination is <destLink>, as for the profiles. Either absent or dangling = exit 2.

  DAMAGE GUARD, against accepted.json (the last snapshot written, or the one the operator
  accepted). It trips when the file count or the bytes drop by more than guard.countDropPct
  / bytesDropPct, when more than guard.changedPct of the accepted files that carry an MD5
  changed it, when a native Google file (rclone lists it with size -1 and no hash) has no
  export in staging, or when any export is 0 bytes. Tripped = FROZEN: nothing is written or
  pruned, the candidate manifest is kept as pending.json, and every later run stays frozen
  (exit 0; the -frozen gauge is the alert) until `--accept` promotes pending to accepted.
  With no accepted.json (the first run), the snapshot is written and becomes the baseline.

  Each run also re-hashes every copy it recorded against its SHA-256 once the last check
  is older than integrityDays (`--verify` forces it); a mismatch or a missing copy sets
  integrityOk false. An EVICTED iCloud copy reads as empty under launchd with no error, so
  each copy is first brought back (`materialize`, brctl download) and a short read counts
  as unknown (exit 5 with --verify), never as corrupt. Each copy also gets a `<name>.sha256`
  sidecar (shasum format) beside it, so a restore can check it with no state from this Mac.

  status.json (gauges): lastSuccess, frozen, uploaded (the newest copy confirmed by
  uploadCheck), integrityOk, lastIntegrityCheck, destBytes (this set's own files: the
  pool guard), copies. Exit: 0 ok or frozen, 1 a run failure, 2 a missing link, 4 --verify
  found a bad copy, 5 --verify could not read one in full.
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
PREFIX = ["claude-state-archive"]  # a snapshot set logs under its own name


def log(msg):
    print(f"{PREFIX[0]}: {msg}", file=sys.stderr, flush=True)


def home():
    return os.environ["HOME"]


def xdg(var, default):
    return os.environ.get(var) or os.path.join(home(), default)


def dest_root(link_name=DEST_LINK, env_name="CLAUDE_STATE_ARCHIVE_DEST", where="Drive"):
    """The resolved destination directory, or SystemExit(2). Never a silent fallback."""
    link = (os.environ.get(env_name) if env_name else None) or os.path.join(
        xdg("XDG_CONFIG_HOME", ".config"), "nix-config", link_name)
    if not os.path.lexists(link):
        log(f"FAILED: destination {link} does not exist. Point it at the archive's {where} "
            f"folder (docs/new-mac-runbook.md, hand-placed files): ln -s '<folder>' {link}")
        raise SystemExit(2)
    real = os.path.realpath(link)
    if not os.path.isdir(real):
        log(f"FAILED: destination {link} does not resolve to a directory ({where} not mounted?)")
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


# ---- snapshot sets (drive-critical) -----------------------------------------------------

def load_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def save_json(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2, sort_keys=True)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def sha256_file(path, want_bytes=None):
    """Hex SHA-256, or None when fewer bytes came back than st_size says: an EVICTED iCloud
    file reads as EMPTY under launchd, with no error (measured 2026-12-29: SHA-256 of b"")."""
    import hashlib
    h = hashlib.sha256()
    n = 0
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
            n += len(chunk)
    if n != (os.path.getsize(path) if want_bytes is None else want_bytes):
        return None
    return h.hexdigest()


def include_file(cfg):
    link = os.path.join(xdg("XDG_CONFIG_HOME", ".config"), "nix-config", cfg["includeLink"])
    if not os.path.isfile(link):  # follows the link: absent and dangling both land here
        log(f"FAILED: include list {link} is absent or does not resolve to a file. Place it "
            f"(docs/new-mac-runbook.md, hand-placed files).")
        raise SystemExit(2)
    return link


def rclone_env(cfg):
    """The environment rclone runs with. With a tokenCommand, its stdout (an rclone token
    JSON) goes into RCLONE_DRIVE_TOKEN through this dict only: never argv, never a log."""
    env = dict(os.environ, RCLONE_CONFIG=os.devnull)
    if cfg.get("tokenCommand"):
        r = subprocess.run([cfg["tokenCommand"]], capture_output=True, text=True, timeout=120)
        if r.returncode != 0:
            raise RuntimeError(f"tokenCommand exited {r.returncode}: {r.stderr.strip()[-300:]}")
        env["RCLONE_DRIVE_TOKEN"] = r.stdout.strip()
    return env


def rclone(cfg, env, *args, capture=False):
    argv = ["rclone", *args, *cfg.get("rcloneArgs", [])]
    r = subprocess.run(argv, env=env, capture_output=capture, text=True)
    if r.returncode != 0:
        tail = (r.stderr or "").strip()[-400:] if capture else ""
        raise RuntimeError(f"rclone {args[0]} exited {r.returncode} {tail}")
    return r.stdout


def build_manifest(listing, tree):
    """listing (rclone lsjson) + the staged tree -> the manifest the guard compares.

    files: {path: [staged size, md5 or None]}. natives: listed entries with size -1 and no
    hash (Google-native files rclone exported), checked for a non-empty staged export."""
    files, natives, missing, empty = {}, 0, [], 0
    for e in listing:
        if e.get("IsDir"):
            continue
        path = e["Path"]
        md5 = (e.get("Hashes") or {}).get("md5") or None
        native = e.get("Size", 0) < 0 and md5 is None
        staged = os.path.join(tree, path)
        try:
            size = os.lstat(staged).st_size
        except OSError:
            size = None
        if native:
            natives += 1
            if size is None:
                missing.append(path)
                continue
            if size == 0:
                empty += 1
        if size is None:
            missing.append(path)
            continue
        files[path] = [size, md5]
    return {"files": files, "count": len(files), "bytes": sum(v[0] for v in files.values()),
            "natives": natives, "zeroByteExports": empty, "missing": len(missing)}


def guard_reasons(accepted, cand, g):
    """Why the candidate must not replace the accepted state ([] = safe). Counts only."""
    why = []
    if cand["missing"]:
        why.append(f"{cand['missing']} listed file(s) missing from staging (a native without an export?)")
    if cand["zeroByteExports"]:
        why.append(f"{cand['zeroByteExports']} native export(s) are 0 bytes")
    if not accepted:
        return why

    def drop(a, b):
        return 0 if a <= 0 else 100.0 * (a - b) / a
    d = drop(accepted["count"], cand["count"])
    if d > g["countDropPct"]:
        why.append(f"file count down {d:.0f}% ({accepted['count']} -> {cand['count']})")
    d = drop(accepted["bytes"], cand["bytes"])
    if d > g["bytesDropPct"]:
        why.append(f"bytes down {d:.0f}% ({accepted['bytes']} -> {cand['bytes']})")
    hashed = {p: v[1] for p, v in accepted["files"].items() if v[1]}
    if hashed:
        changed = sum(1 for p, h in hashed.items()
                      if p in cand["files"] and cand["files"][p][1] and cand["files"][p][1] != h)
        pct = 100.0 * changed / len(hashed)
        if pct > g["changedPct"]:
            why.append(f"content changed on {pct:.0f}% of hashed files ({changed}/{len(hashed)})")
    return why


def copy_names(dest, name):
    return sorted(f for f in os.listdir(dest) if f.startswith(name + "-") and f.endswith(SUFFIX))


def uploaded(cfg, path):
    """True once the upload-confirmed signal says so (fileproviderctl's `isUploaded = 1`).
    uploadCheck null = a destination with no sync (the fixture): written = uploaded."""
    check = cfg.get("uploadCheck")
    if not check:
        return True
    r = subprocess.run([*check, path], capture_output=True, text=True, timeout=60)
    return r.returncode == 0 and "isUploaded = 1" in r.stdout


def wait_uploaded(cfg, path):
    deadline = time.time() + cfg.get("uploadWaitSeconds", 0)
    while True:
        if uploaded(cfg, path):
            return True
        if time.time() >= deadline:
            return False
        time.sleep(15)


def materialize(cfg, path):
    """Bring an evicted copy back to local disk before it is read. `brctl download` works
    under launchd (measured 2026-12-29: local again in 4 s); `fileproviderctl evaluate`'s
    `isDownloaded = 1` says when. materialize null = a destination that never evicts."""
    cmd = cfg.get("materialize")
    if not cmd:
        return
    subprocess.run([*cmd, path], capture_output=True, timeout=60)
    deadline = time.time() + cfg.get("materializeWaitSeconds", 600)
    while time.time() < deadline:
        r = subprocess.run([*cfg["uploadCheck"], path], capture_output=True, text=True, timeout=60)
        if "isDownloaded = 1" in r.stdout:
            return
        time.sleep(5)


def verify_copies(cfg, dest, status):
    """Re-hash every recorded copy: True = all present and matching, False = one missing or
    changed, None = one could not be read in full (still evicted): unknown, retried next run."""
    ok = True
    for name, rec in sorted(status.get("copies", {}).items()):
        p = os.path.join(dest, name)
        if not os.path.isfile(p):
            log(f"INTEGRITY: {name} is missing")
            ok = False
            continue
        materialize(cfg, p)
        got = sha256_file(p)
        if got is None:
            log(f"integrity: {name} could not be read in full (still evicted?); unknown, retried next run")
            if ok:
                ok = None
        elif got != rec["sha256"]:
            log(f"INTEGRITY: {name} does not match its recorded SHA-256")
            ok = False
    return ok


def write_kit(cfg, dest):
    if not cfg.get("kitDir") or not cfg.get("kitText"):
        return
    kit = os.path.normpath(os.path.join(dest, cfg["kitDir"]))
    if not os.path.isdir(os.path.dirname(kit)):
        log("kit: its parent folder is absent; skipped")
        return
    os.makedirs(kit, exist_ok=True)
    readme = os.path.join(kit, "README.md")
    try:
        with open(readme) as f:
            if f.read() == cfg["kitText"]:
                return
    except OSError:
        pass
    tmp = os.path.join(kit, ".README.md.tmp")
    with open(tmp, "w") as f:
        f.write(cfg["kitText"])
    os.replace(tmp, readme)
    log("kit: README.md written")


def prune(cfg, dest, status, keep_from):
    """Remove copies older than the `keep` newest, but only those older than keep_from's."""
    names = copy_names(dest, cfg["name"])
    for old in names[:-cfg["keep"]]:
        if old >= keep_from:
            continue
        for f in (old, old + ".sha256"):
            if os.path.lexists(os.path.join(dest, f)):
                os.remove(os.path.join(dest, f))
        status.get("copies", {}).pop(old, None)
        log(f"pruned {old}")


def snapshot(cfg, dest, include, state, status, now):
    """One whole snapshot. Returns the new copy's name, or None when the guard froze."""
    name = cfg["name"]
    staging = tempfile.mkdtemp(prefix=f"{name}.")
    os.chmod(staging, 0o700)
    try:
        tree = os.path.join(staging, "tree")
        os.mkdir(tree, 0o700)
        env = rclone_env(cfg)
        flt = ["--filter-from", include]
        listing = json.loads(rclone(cfg, env, "lsjson", cfg["remote"], "-R", "--files-only",
                                    "--hash", "--hash-type", "md5", *flt, capture=True) or "[]")
        rclone(cfg, env, "copy", cfg["remote"], tree, *flt, capture=True)
        cand = build_manifest(listing, tree)
        accepted = load_json(os.path.join(state, "accepted.json"), None)
        why = guard_reasons(accepted, cand, cfg["guard"])
        if why:
            save_json(os.path.join(state, "pending.json"), cand)
            status["frozen"] = {"since": now, "reasons": why}
            log("FROZEN by the damage guard, nothing written or pruned: " + "; ".join(why))
            log(f"check the source, then run `{name} --accept` to take this state as the new baseline")
            return None
        stamp = datetime.datetime.fromtimestamp(now).strftime("%Y-%m-%dT%H%M")
        final = f"{name}-{stamp}{SUFFIX}"
        built = os.path.join(staging, final)
        tar = subprocess.Popen(["tar", "-C", tree, "--sort=name", "-cf", "-", "."], stdout=subprocess.PIPE)
        zst = subprocess.Popen(["zstd", "-q", "-T0", "-6", "-c"], stdin=tar.stdout, stdout=subprocess.PIPE)
        tar.stdout.close()
        age = subprocess.Popen(["age", "-R", cfg["recipientsFile"], "-o", built], stdin=zst.stdout)
        zst.stdout.close()
        rc = (tar.wait(), zst.wait(), age.wait())
        if any(rc):
            raise RuntimeError(f"pipeline failed (tar {rc[0]}, zstd {rc[1]}, age {rc[2]})")
        digest = sha256_file(built)
        tmp = os.path.join(dest, f".{final}.tmp")
        shutil.copyfile(built, tmp)
        os.replace(tmp, os.path.join(dest, final))
        with open(os.path.join(dest, f".{final}.sha256.tmp"), "w") as f:
            f.write(f"{digest}  {final}\n")
        os.replace(os.path.join(dest, f".{final}.sha256.tmp"), os.path.join(dest, final + ".sha256"))
        status.setdefault("copies", {})[final] = {"sha256": digest, "bytes": os.path.getsize(built),
                                                  "written": now}
        save_json(os.path.join(state, "accepted.json"), cand)
        log(f"wrote {final}: {cand['count']} files ({cand['natives']} native exports), "
            f"{cand['bytes']} bytes in, {os.path.getsize(built)} bytes out")
        return final
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def set_bytes(dest, name):
    return sum(os.lstat(os.path.join(dest, f)).st_size for f in os.listdir(dest)
               if f.startswith(name + "-"))


def run_snapshot(cfg, now, accept=False, verify=False):
    PREFIX[0] = cfg["name"]
    state = os.path.join(xdg("XDG_STATE_HOME", ".local/state"), cfg["stateDirName"])
    os.makedirs(state, mode=0o700, exist_ok=True)
    lock = open(os.path.join(state, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("another run holds the lock; nothing to do")
        return 0
    spath = os.path.join(state, "status.json")
    status = load_json(spath, {})
    dest = dest_root(cfg["destLink"], None, where="iCloud Drive")
    rc = 0
    try:
        if accept:
            pending = load_json(os.path.join(state, "pending.json"), None)
            if not status.get("frozen") or pending is None:
                log("not frozen: nothing to accept")
            else:
                save_json(os.path.join(state, "accepted.json"), pending)
                os.remove(os.path.join(state, "pending.json"))
                status["frozen"] = None
                log("accepted the pending state as the new baseline; the next run writes")
            return 0
        if verify or now - (status.get("lastIntegrityCheck") or 0) > cfg["integrityDays"] * 86400:
            verdict = verify_copies(cfg, dest, status)
            if verdict is not None:  # unknown keeps the last verdict and retries next run
                status["integrityOk"] = verdict
                status["lastIntegrityCheck"] = now
            if verify:
                return {True: 0, False: 4, None: 5}[verdict]
        names = copy_names(dest, cfg["name"])
        newest = names[-1] if names else None
        month = datetime.datetime.fromtimestamp(now).strftime("%Y-%m")
        if status.get("frozen"):
            log(f"FROZEN since {datetime.datetime.fromtimestamp(status['frozen']['since']):%Y-%m-%d}: "
                + "; ".join(status["frozen"]["reasons"]) + f". Run `{cfg['name']} --accept` once checked.")
        elif newest is None or not newest.startswith(f"{cfg['name']}-{month}"):
            include = include_file(cfg)
            made = snapshot(cfg, dest, include, state, status, now)
            if made:
                newest = made
                status["lastSuccess"] = now
            write_kit(cfg, dest)
        if newest:
            status["uploaded"] = wait_uploaded(cfg, os.path.join(dest, newest))
            if status["uploaded"] and not status.get("frozen"):
                prune(cfg, dest, status, newest)
            elif not status["uploaded"]:
                log(f"{newest} is not confirmed uploaded yet; no copy pruned")
    except SystemExit:
        raise
    except Exception as e:  # noqa: BLE001 - recorded, then a non-zero exit for the heartbeat
        log(f"FAILED: {type(e).__name__}: {e}")
        rc = 1
    finally:
        status["destBytes"] = set_bytes(dest, cfg["name"])
        status["updated"] = now
        save_json(spath, status)
    return rc


def main(argv=None):
    ap = argparse.ArgumentParser(prog=PREFIX[0], description=__doc__.split("\n")[0])
    ap.add_argument("--config", help="the JSON config (the Nix wrapper passes it)")
    ap.add_argument("--now", help="YYYY-MM-DD, for tests: the run's date")
    ap.add_argument("--dry-run-roundtrip", action="store_true",
                    help="encrypt a synthetic payload to the real recipients, decrypt it with --identity")
    ap.add_argument("--identity", default=os.path.join(home(), ".config", "age", "yubikey-agenix-primary.txt"))
    ap.add_argument("--accept", action="store_true",
                    help="snapshot set: take the frozen candidate as the new baseline (after checking it)")
    ap.add_argument("--verify", action="store_true",
                    help="snapshot set: re-hash every recorded copy now; exit 4 on a bad one")
    a = ap.parse_args(argv)
    if not a.config:
        log("no --config: refusing to guess which trees to archive")
        return 2
    with open(a.config) as f:
        cfg = json.load(f)
    if a.dry_run_roundtrip:
        return roundtrip(cfg, a.identity)
    now = (datetime.datetime.strptime(a.now, "%Y-%m-%d").timestamp() + 43200) if a.now else time.time()
    if cfg.get("kind") == "snapshot":
        return run_snapshot(cfg, now, accept=a.accept, verify=a.verify)
    return run(cfg, now)


if __name__ == "__main__":
    sys.exit(main())
