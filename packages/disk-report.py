"""disk-report: a READ-ONLY account of where this Mac's disk went.

Per item of at least --min-gib (default 1): WHERE (path, $HOME-relative),
WHAT (category), SIZE, RECLAIM (an upper bound) and RISK (safe / ask / keep),
plus the APFS volume table, container free space, purgeable space, local
snapshots, Nix dead paths, Docker's own reclaimable figure, cloud placeholders
and sparse VM images (logical vs on disk).

It measures; it never frees. No code path here writes, moves or frees a file,
and checks.<system>.disk-report-read-only fails the build if one appears.

The walk is dua's (DUA below), run twice over the same roots: once plain (the
du-style size every other tool reports) and once with --deduplicate-apfs-clones,
which counts a fully shared clone ONCE across the whole run. The difference is
the clone overlap. Neither is APFS "private size" (what deleting one item would
free): no packaged tool exposes that on macOS yet, so RECLAIM is an upper bound.

Client folders: never named here. List them, one per line or colon-separated,
in $DISK_REPORT_KEEP_PATHS, or as `keep = [...]` in
~/.config/disk-report/rules.toml (which may also add [[rule]] tables with
glob/category/risk/note). Both live outside the repo.
"""
import argparse
import json
import os
import re
import stat
import subprocess
import sys
import time
import tomllib
from pathlib import Path

DUA = "@dua@"
GIB = 1024 ** 3
HOME = str(Path.home())
SF_DATALESS = 0x40000000  # sys/stat.h: the file's data lives in the cloud
CATEGORIES = [
    "cache", "build output", "VM disk", "Nix store", "container images",
    "user data", "client data", "cloud placeholder", "app", "system",
]
RISKS = ["safe", "ask", "keep"]

# Generic rules, first match wins. A glob is matched segment by segment
# (`*` = one segment, `**` = any number), `~` = $HOME. Nothing here names a
# person, a client or a host; the operator's own additions go in rules.toml.
RULES = [
    # cloud placeholders: the bytes are mostly in the cloud, never a cleanup target
    ("~/Library/CloudStorage/*", "cloud placeholder", "keep", "File Provider sync root"),
    ("~/Library/Mobile Documents", "cloud placeholder", "keep", "iCloud Drive"),
    ("~/Library/Application Support/Google/DriveFS", "cloud placeholder", "keep", "Drive for desktop cache + offline files"),
    # coding-agent state: transcripts and history are kept by policy
    ("~/.claude*/projects", "user data", "keep", "agent transcripts"),
    ("~/.claude*/file-history", "user data", "keep", "agent file history"),
    ("~/.claude*/jobs", "user data", "ask", "agent job dirs"),
    ("**/.claude/worktrees", "build output", "ask", "agent worktrees: check git status first"),
    # VM disks
    ("~/.tart/vms/*", "VM disk", "keep", "Tart VM (a CI base is live)"),
    ("~/.tart/cache", "VM disk", "ask", "Tart OCI cache, re-pullable"),
    ("~/.android/avd", "VM disk", "ask", "Android emulator: stateful device"),
    ("~/.colima", "container images", "ask", "Colima VM disks; see Docker"),
    ("~/Library/Containers/com.docker.docker", "container images", "ask", "Docker Desktop disk"),
    ("/private/var/lib/linux-builder", "VM disk", "ask", "nix-darwin linux-builder disk"),
    ("~/.local/state/nixos", "VM disk", "keep", "build-vm root disk (persists by design)"),
    ("~/Library/Developer/CoreSimulator/Devices", "VM disk", "ask", "simulator devices"),
    ("/System/Volumes/Data/System/Library/AssetsV2/*", "system", "ask", "OS assets incl. simulator runtimes"),
    # models
    ("~/.ollama", "app", "ask", "Ollama models: re-pull 3-20 GB each, a local build cannot be"),
    ("/private/var/lib/ollama", "app", "ask", "Ollama models: re-pull 3-20 GB each, a local build cannot be"),
    # caches: regenerable
    ("~/Library/Caches/*", "cache", "safe", "app cache"),
    ("~/.cache/*", "cache", "safe", "XDG cache"),
    ("~/.npm/*", "cache", "safe", "npm / npx cache"),
    ("~/Library/Developer/Xcode/DerivedData", "build output", "safe", "Xcode build cache"),
    ("~/Library/Developer/CoreSimulator/Caches", "cache", "safe", "simulator caches"),
    ("/Library/Developer/CoreSimulator/Caches", "cache", "safe", "simulator dyld caches"),
    ("~/go/pkg/mod", "cache", "safe", "Go module cache"),
    ("~/.cargo/registry", "cache", "safe", "Cargo registry"),
    ("~/.gradle/caches", "cache", "safe", "Gradle cache"),
    ("~/.m2/repository", "cache", "safe", "Maven cache"),
    ("~/.bun/install/cache", "cache", "safe", "Bun cache"),
    ("~/Library/pnpm/store", "cache", "safe", "pnpm store"),
    ("~/.Trash", "cache", "safe", "Trash"),
    ("/private/var/folders", "cache", "ask", "per-user temp + caches (mostly unreadable)"),
    ("**/node_modules", "build output", "safe", "reinstallable"),
    ("**/.venv", "build output", "safe", "reinstallable (often APFS clones of a uv cache)"),
    ("**/.direnv", "build output", "safe", "direnv cache"),
    ("**/target", "build output", "ask", "build tree (Rust/Maven)"),
    # backups and personal data
    ("**/*Backup*", "user data", "ask", "backups: confirm another copy exists"),
    ("**/*backup*", "user data", "ask", "backups: confirm another copy exists"),
    ("~/Library/Metadata", "system", "keep", "Spotlight index"),
    ("~/Downloads", "user data", "ask", "review by hand"),
    ("~/Documents", "user data", "keep", "personal files"),
    ("~/Desktop", "user data", "keep", "personal files"),
    ("~/Pictures", "user data", "keep", "photo library"),
    ("~/Movies", "user data", "keep", "media"),
    ("~/Music", "user data", "keep", "media"),
    ("~/Library/Group Containers/*", "app", "ask", "app data (clear caches in the app)"),
    ("~/Library/Containers/*", "app", "ask", "sandboxed app data"),
    ("~/Library/Application Support/*", "app", "ask", "app data, not a cache"),
    ("/Applications/*", "app", "ask", "installed app"),
    ("/Library/*", "system", "ask", "system-wide data"),
    ("/opt/*", "app", "ask", "Homebrew / third-party prefix"),
]
# Personal names stay out of the output when --redact is given.
REDACT_UNDER = ["~/Documents", "~/Desktop", "~/Library/CloudStorage", "~/Library/Mobile Documents"]
FDA_PROBES = ["~/Library/Mail", "~/Library/Safari", "~/Library/Messages",
              "~/Library/Application Support/com.apple.TCC"]


def tilde(p):
    return "~" + p[len(HOME):] if p == HOME or p.startswith(HOME + "/") else p


def expand(p):
    return HOME + p[1:] if p.startswith("~") else p


def glob_match(pattern, path):
    pat = [s for s in pattern.split("/") if s]
    seg = [s for s in path.split("/") if s]

    def m(i, j):
        if i == len(pat):
            return j == len(seg)
        if pat[i] == "**":
            return any(m(i + 1, k) for k in range(j, len(seg) + 1))
        return j < len(seg) and fnseg(pat[i], seg[j]) and m(i + 1, j + 1)
    return m(0, 0)


def fnseg(p, s):
    rx = "".join(".*" if c == "*" else "." if c == "?" else re.escape(c) for c in p)
    return re.fullmatch(rx, s) is not None


def run(cmd, timeout):
    """(stdout, error) — never raises; a missing tool or timeout is an error string."""
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:
        return "", f"{cmd[0]}: {type(e).__name__}"
    return r.stdout, (None if r.returncode == 0 else f"{cmd[0]}: exit {r.returncode}")


def plist(verb, target=None, timeout=30):
    out, err = run(verb + ["-plist"] + ([target] if target else []), timeout)
    if err or not out:
        return None
    import plistlib
    try:
        return plistlib.loads(out.encode())
    except Exception:
        return None


# ---- rules --------------------------------------------------------------------------

def load_rules():
    keep = [p for chunk in os.environ.get("DISK_REPORT_KEEP_PATHS", "").replace("\n", ":").split(":")
            if (p := chunk.strip())]
    extra, warn = [], None
    cfg = Path(os.environ.get("XDG_CONFIG_HOME", HOME + "/.config")) / "disk-report" / "rules.toml"
    if cfg.is_file():
        try:
            data = tomllib.loads(cfg.read_bytes().decode())
            keep += data.get("keep", [])
            for r in data.get("rule", []):
                if r.get("category") in CATEGORIES and r.get("risk") in RISKS and r.get("glob"):
                    extra.append((r["glob"], r["category"], r["risk"], r.get("note", "operator rule")))
        except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
            warn = f"{tilde(str(cfg))}: {e}"
    client = [(tilde(os.path.abspath(expand(k))), "client data", "keep", "client data (operator list)")
              for k in keep]
    return client + extra + RULES, [c[0] for c in client], {r[0] for r in client + extra}, warn


def classify(path, rules):
    tp = tilde(path)
    for glob, cat, risk, note in rules:
        if glob_match(glob, tp):
            return {"category": cat, "risk": risk, "note": note, "rule": glob}
    return None


# ---- the walk (dua) -----------------------------------------------------------------

LINE = re.compile(r"^\s*(\d+) b (\s*)(.*?)(?:\s+<(\d+) IO Errors?>)?$")


def dua_tree(roots, depth, dedupe, apparent=False, ignore=()):
    """{abs path: bytes} for each root and its entries down to `depth` levels below it
    (None = the roots only), + the IO error count dua appends to its total line."""
    cmd = [DUA, "-x", "-f", "bytes"]
    for d in ignore:
        cmd += ["-i", d]
    if dedupe:
        cmd.append("--deduplicate-apfs-clones")
    if apparent:
        cmd.append("-A")
    single = len(roots) == 1
    # dua counts the inputs as level 1 when there are several; one input is replaced by
    # its children (and its size is the total line).
    levels = (depth or 0) + (0 if single else 1)
    cmd += ["aggregate", "--no-sort"] + (["--depth", str(levels)] if levels else []) + roots
    out, err = run(cmd, 1800)
    sizes, errors, total_seen = {}, 0, False
    stack = [roots[0]] if single else []
    shift = 1 if single else 0
    for line in out.splitlines():
        m = LINE.match(line)
        if not m:
            continue
        size, indent, name, ioerr = int(m[1]), len(m[2]) // 2, m[3], m[4]
        if indent == 0 and name == "total":
            errors, total_seen = int(ioerr or 0), True
            if single:
                sizes[roots[0]] = size
            continue
        stack = stack[:indent + shift] + [name]
        sizes[os.path.join(*stack)] = size
    # dua exits 1 whenever it met an unreadable entry; with its total printed that is a
    # partial walk (counted in `errors`), not a failed one.
    if err and total_seen and errors and err.endswith("exit 1"):
        err = None
    return sizes, errors, err


def deeper_rule(path, rules):
    """True when a rule names something BELOW path (so a broad `/Library/*` match does not
    hide `/Library/Developer/CoreSimulator/Caches`). `**` rules do not count: they would
    make every directory drill to the depth limit."""
    seg = [s for s in tilde(path).split("/") if s]
    for glob, *_ in rules:
        pat = [s for s in glob.split("/") if s]
        if "**" in pat or len(pat) <= len(seg):
            continue
        if all(fnseg(pat[i], seg[i]) for i in range(len(seg))):
            return True
    return False


def children_index(sizes):
    kids = {}
    for p in sizes:
        kids.setdefault(os.path.dirname(p), []).append(p)
    return kids


def select(roots, sizes, kids, rules, min_bytes, max_depth):
    """Walk the measured tree; report a node where a rule matches, else drill into it."""
    items = []

    def fallback(path):
        if path == HOME or path.startswith(HOME + "/"):
            return {"category": "user data", "risk": "ask", "note": "unclassified", "rule": None}
        if path.startswith("/Applications"):
            return {"category": "app", "risk": "ask", "note": "unclassified", "rule": None}
        return {"category": "system", "risk": "ask", "note": "unclassified", "rule": None}

    def visit(path, depth, inherited=None):
        size = sizes.get(path, 0)
        if size < min_bytes:
            return 0
        rule = classify(path, rules)
        sub = kids.get(path, [])
        can_drill = depth < max_depth and sub
        if rule and not (can_drill and deeper_rule(path, rules)):
            items.append(dict(path=path, size=size, **rule))
            return size
        here = rule or inherited
        if can_drill:
            covered = sum(visit(c, depth + 1, here) for c in sub)
            rest = size - covered
            if rest >= min_bytes:
                # the leftovers are classified as an unnamed child would be: what is left in
                # ~/Library/Caches is still cache
                kid = classify(os.path.join(path, "(other)"), rules)
                items.append(dict(path=path, size=rest, residual=True, **(kid or here or fallback(path))))
            return size
        items.append(dict(path=path, size=size, **(here or fallback(path))))
        return size

    for r in roots:
        visit(r, 0)
    return items


# ---- probes ---------------------------------------------------------------------------

def fda_probe():
    seen = []
    for p in FDA_PROBES:
        full = expand(p)
        try:
            os.listdir(full)
            seen.append((p, "readable"))
        except PermissionError:
            seen.append((p, "denied"))
        except FileNotFoundError:
            seen.append((p, "absent"))
        except OSError as e:
            seen.append((p, f"error {e.errno}"))
    states = {s for _, s in seen}
    state = "denied" if "denied" in states else "granted" if "readable" in states else "inconclusive"
    return {"state": state, "probes": dict(seen)}


def volumes():
    info = plist(["diskutil", "info"], "/") or {}
    ref = info.get("APFSContainerReference")
    apfs = plist(["diskutil", "apfs", "list"]) or {}
    for c in apfs.get("Containers", []):
        if c.get("ContainerReference") != ref:
            continue
        vols = [{"device": v.get("DeviceIdentifier"), "name": v.get("Name"),
                 "roles": v.get("Roles", []), "used": v.get("CapacityInUse", 0)}
                for v in c.get("Volumes", [])]
        vols.sort(key=lambda v: -v["used"])
        return {"container": ref, "ceiling": c.get("CapacityCeiling"),
                "free": c.get("CapacityFree"), "volumes": vols}
    return {"container": ref, "error": "diskutil apfs list: container not found"}


def purgeable(free):
    """Apple's 'available for important usage' minus container free (what Finder adds)."""
    js = ('ObjC.import("Foundation");var r=$.NSURL.fileURLWithPath("/").resourceValuesForKeysError('
          '$(["NSURLVolumeAvailableCapacityForImportantUsageKey"]),null);'
          'JSON.stringify(ObjC.deepUnwrap(r))')
    out, err = run(["/usr/bin/osascript", "-l", "JavaScript", "-e", js], 30)
    try:
        important = json.loads(out)["NSURLVolumeAvailableCapacityForImportantUsageKey"]
    except (ValueError, KeyError, TypeError):
        return {"error": err or "osascript: no value"}
    return {"available_important": important, "purgeable": max(0, important - (free or 0))}


def snapshots(data_dev):
    out, err = run(["tmutil", "listlocalsnapshots", "/"], 30)
    tm = [ln for ln in out.splitlines() if ln.startswith("com.apple")]
    snaps = plist(["diskutil", "apfs", "listSnapshots"], data_dev) if data_dev else None
    apfs = None if snaps is None else len(snaps.get("Snapshots", []))
    return {"tmutil": None if err else len(tm), "data_volume": apfs, "error": err}


def nix_dead():
    out, err = run(["nix-store", "--gc", "--print-dead"], 600)
    if err and not out:
        return {"error": err}
    paths = [p for p in out.splitlines() if p.startswith("/nix/store/") and os.path.lexists(p)]
    total = 0
    for i in range(0, len(paths), 400):
        sizes, _, _ = dua_tree(paths[i:i + 400], 0, dedupe=False)
        total += sum(sizes.get(p, 0) for p in paths[i:i + 400])
    return {"paths": len(paths), "bytes": total}


def docker_df():
    out, err = run(["docker", "system", "df", "--format", "json"], 30)
    if err:
        return {"error": err}
    rows, total = [], 0
    for ln in out.splitlines():
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        rec = parse_human(r.get("Reclaimable", "0B").split(" ")[0])
        total += rec
        rows.append({"type": r.get("Type"), "size": parse_human(r.get("Size", "0B")), "reclaimable": rec})
    return {"rows": rows, "reclaimable": total}


def parse_human(s):
    m = re.fullmatch(r"([\d.]+)\s*([kKMGT]?)B", s.strip())
    if not m:
        return 0
    mult = {"": 1, "k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12}[m[2]]
    return int(float(m[1]) * mult)


def dataless_scan(root, budget_s):
    """lstat only, never open; a dataless DIRECTORY is not entered (listing could fetch it)."""
    files = nbytes = on_disk = 0
    stack, start, partial = [root], time.monotonic(), False
    while stack:
        if time.monotonic() - start > budget_s:
            partial = True
            break
        d = stack.pop()
        try:
            with os.scandir(d) as it:
                for e in it:
                    try:
                        st = e.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    flags = getattr(st, "st_flags", 0)
                    if stat.S_ISDIR(st.st_mode):
                        if not flags & SF_DATALESS:
                            stack.append(e.path)
                    elif flags & SF_DATALESS:
                        files += 1
                        nbytes += st.st_size
                    else:
                        on_disk += st.st_blocks * 512
        except OSError:
            continue
    return {"dataless_files": files, "dataless_bytes": nbytes, "on_disk": on_disk, "partial": partial}


# ---- report -----------------------------------------------------------------------------

ROOTS = [HOME, "/Applications", "/Library", "/opt", "/Users/Shared", "/usr/local",
         "/private/var/folders", "/private/var/lib", "/System/Volumes/Data/System/Library/AssetsV2"]
# Walked separately with lstat only (dataless_scan); dua would list their directories.
CLOUD_ROOTS = ["~/Library/CloudStorage", "~/Library/Mobile Documents"]


def build(args):
    rules, client_roots, operator_globs, rules_warn = load_rules()
    roots = [r for r in ROOTS if os.path.isdir(r)]
    cloud = [expand(c) for c in CLOUD_ROOTS if os.path.isdir(expand(c))]
    depth = 8 if args.deep else 4
    # A keep path below the walk depth would fold into its parent as "ask": walk to it.
    for k in client_roots:
        full = expand(k)
        for r in roots:
            if full.startswith(r.rstrip("/") + "/"):
                depth = max(depth, full[len(r.rstrip("/")):].count("/"))
    min_bytes = int(args.min_gib * GIB)
    t0 = time.monotonic()
    sizes, io_errors, dua_err = dua_tree(roots, depth, dedupe=False, ignore=cloud)
    dedup, _, dedup_err = dua_tree(roots, depth, dedupe=True, ignore=cloud)
    dua_err = dua_err or dedup_err
    if not sizes or not dedup:
        dua_err = dua_err or "dua: no output"
    walk_s = time.monotonic() - t0
    kids = children_index(sizes)
    items = select(roots, sizes, kids, rules, min_bytes, depth)
    for it in items:
        if not it.get("residual"):
            it["clones_elsewhere"] = max(0, it["size"] - dedup.get(it["path"], it["size"]))
    # sparse images: logical vs on disk, for VM-ish items only
    vm = [it["path"] for it in items if it["category"] in ("VM disk", "container images") and not it.get("residual")]
    if vm:
        logical, _, _ = dua_tree(vm, 0, dedupe=False, apparent=True)
        for it in items:
            if it["path"] in logical:
                it["logical"] = logical[it["path"]]
    # One row per File Provider sync root, one for iCloud Drive as a whole.
    cloud_roots = []
    for c in cloud:
        if c.endswith("/CloudStorage") and os.access(c, os.R_OK):
            cloud_roots += [os.path.join(c, e) for e in sorted(os.listdir(c))
                            if os.path.isdir(os.path.join(c, e)) and not os.path.islink(os.path.join(c, e))]
        else:
            cloud_roots.append(c)
    cloud_rows = [{"path": p, **dataless_scan(p, 600 if args.deep else 60)} for p in cloud_roots]
    for row in cloud_rows:
        if row["on_disk"] >= min_bytes:
            rule = classify(row["path"], rules) or {"category": "cloud placeholder", "risk": "keep",
                                                    "note": "cloud sync root", "rule": None}
            items.append(dict(path=row["path"], size=row["on_disk"], **rule))
    vol = volumes()
    data_dev = next((v["device"] for v in vol.get("volumes", []) if "Data" in v["roles"]), None)
    data_used = next((v["used"] for v in vol.get("volumes", []) if "Data" in v["roles"]), None)
    nix_vol = next((v["used"] for v in vol.get("volumes", []) if v["name"] == "Nix Store"), None)
    nix = nix_dead()
    nix_item = {"path": "/nix/store", "size": nix_vol or 0, "category": "Nix store", "risk": "safe",
                "note": "dead paths only, via the configured GC", "rule": None,
                "reclaim": nix.get("bytes", 0)}
    if nix_vol:
        items.append(nix_item)
    docker = docker_df()
    for it in items:
        if it["category"] == "container images" and "reclaimable" in docker:
            # Docker's own figure; it frees host space only once the VM disk is trimmed
            it["reclaim"] = docker["reclaimable"]
            it["note"] += "; RECLAIM is Docker's figure, inside the VM disk"
        it.setdefault("reclaim", 0 if it["risk"] == "keep" else it["size"])
    items.sort(key=lambda i: -i["size"])
    walked_dedup = sum(dedup.get(r, 0) for r in roots)
    walked = walked_dedup + sum(row["on_disk"] for row in cloud_rows)
    summary = {
        "by_category": {}, "reclaim_by_risk": {r: 0 for r in RISKS}, "count_by_risk": {r: 0 for r in RISKS},
    }
    for it in items:
        c = summary["by_category"].setdefault(it["category"], {"size": 0, "reclaim": 0, "items": 0})
        c["size"] += it["size"]
        c["reclaim"] += it["reclaim"]
        c["items"] += 1
        summary["reclaim_by_risk"][it["risk"]] += it["reclaim"]
        summary["count_by_risk"][it["risk"]] += 1
    summary["clone_overlap"] = sum(sizes.get(r, 0) for r in roots) - walked_dedup
    summary["walked_dedup"] = walked
    summary["data_volume_used"] = data_used
    summary["unattributed"] = (data_used - walked) if data_used else None
    report = {
        "mode": "deep" if args.deep else "fast", "depth": depth, "min_gib": args.min_gib,
        "walk_seconds": round(walk_s, 1), "dua_io_errors": io_errors, "dua_error": dua_err,
        "full_disk_access": fda_probe(), "volumes": vol,
        "purgeable": purgeable(vol.get("free")), "snapshots": snapshots(data_dev),
        "nix": nix, "docker": docker, "cloud": cloud_rows, "items": items, "summary": summary,
        "rules_warning": rules_warn,
    }
    if args.redact:
        redact(report, client_roots, operator_globs)
    for it in report["items"]:
        it["path"] = tilde(it["path"])
    for row in report["cloud"]:
        row["path"] = tilde(row["path"])
    return report


def redact(report, client_roots, operator_globs):
    hidden = [expand(r) for r in client_roots + REDACT_UNDER]
    for i, it in enumerate(report["items"]):
        if it.get("rule") in operator_globs:
            it["rule"], it["note"] = "(operator rule)", "operator rule"
        for h in hidden:
            if it["path"] == h or it["path"].startswith(h + "/"):
                it["path"] = f"<{it['category']} #{i + 1}>"
                break
    for i, row in enumerate(report["cloud"]):
        row["path"] = f"<cloud root #{i + 1}>"


def g(n):
    return "-" if n is None else f"{n / GIB:7.1f}"


def text(r):
    out = []
    fda = r["full_disk_access"]
    out.append(f"Full Disk Access: {fda['state']} (" + ", ".join(f"{k} {v}" for k, v in fda["probes"].items()) + ")")
    if fda["state"] != "granted":
        bar = "!" * 78
        head = ("UNDERCOUNT: no Full Disk Access" if fda["state"] == "denied"
                else "Full Disk Access UNKNOWN: no probe path exists; the walk may undercount")
        out += [bar, f"!! {head}. Protected app",
                "!! data (Mail, Messages, Safari, other apps' containers) is NOT counted.",
                "!! Granting FDA to the terminal app is the operator's call.", bar]
    if r["dua_error"]:
        out.append(f"!! WALK FAILED ({r['dua_error']}): sizes below are incomplete or missing.")
    if r["dua_io_errors"]:
        out.append(f"!! dua could not read {r['dua_io_errors']} entries: their bytes are missing below.")
    v = r["volumes"]
    out.append(f"\nAPFS container {v.get('container')}: free {g(v.get('free'))} GiB of {g(v.get('ceiling'))} GiB")
    p = r["purgeable"]
    out.append(f"purgeable (Finder's extra): {g(p.get('purgeable'))} GiB" + (f"  [{p['error']}]" if "error" in p else ""))
    s = r["snapshots"]

    def n(x):
        return "unavailable" if x is None else x
    out.append(f"local snapshots: tmutil {n(s['tmutil'])}, Data volume {n(s['data_volume'])}")
    out.append("\n  VOLUME                       USED GiB")
    for vol in v.get("volumes", []):
        out.append(f"  {vol['device']:<8} {vol['name'][:18]:<18} {g(vol['used'])}")
    out.append(f"\nITEMS >= {r['min_gib']} GiB ({r['mode']}, depth {r['depth']}, walk {r['walk_seconds']} s)")
    out.append(f"  {'SIZE':>7} {'RECLAIM':>7} {'RISK':<4}  {'CATEGORY':<17} WHERE  [note]")
    for it in r["items"]:
        extra = []
        if it.get("clones_elsewhere", 0) >= GIB // 10:
            extra.append(f"{it['clones_elsewhere'] / GIB:.1f} GiB are clones counted elsewhere")
        if "logical" in it and it["logical"] > it["size"] * 1.1:
            extra.append(f"sparse: logical {it['logical'] / GIB:.1f} GiB")
        if it.get("residual"):
            extra.append("files not in a listed child")
        note = "; ".join([it["note"]] + extra)
        out.append(f"  {g(it['size'])} {g(it['reclaim'])} {it['risk']:<4}  {it['category']:<17} {it['path']}  [{note}]")
    n = r["nix"]
    out.append(f"\nNix dead paths: {n.get('paths', '-')} paths, {g(n.get('bytes'))} GiB"
               + (f"  [{n['error']}]" if "error" in n else "  (dua sum: over-counts files hardlinked to live paths)"))
    d = r["docker"]
    out.append(f"Docker reclaimable (inside its VM disk): {g(d.get('reclaimable'))} GiB"
               + (f"  [unavailable: {d['error']}]" if "error" in d else ""))
    for row in r["cloud"]:
        out.append(f"cloud placeholders {row['path']}: {row['dataless_files']} files, "
                   f"{g(row['dataless_bytes'])} GiB NOT on disk" + ("  (scan cut short)" if row["partial"] else ""))
    sm = r["summary"]
    out.append("\nSUMMARY")
    for cat, c in sorted(sm["by_category"].items(), key=lambda kv: -kv[1]["size"]):
        out.append(f"  {cat:<17} {g(c['size'])} GiB  reclaim <= {g(c['reclaim'])} GiB  ({c['items']} items)")
    for risk in RISKS:
        out.append(f"  {risk:<5} {sm['count_by_risk'][risk]:3} items, reclaim <= {g(sm['reclaim_by_risk'][risk])} GiB")
    out.append(f"  APFS clone overlap across the walk: {g(sm['clone_overlap'])} GiB; walked (clones once): "
               f"{g(sm['walked_dedup'])} GiB; Data volume used: {g(sm['data_volume_used'])} GiB; "
               f"not attributed: {g(sm['unattributed'])} GiB")
    out.append("  RECLAIM is an upper bound: APFS private size is not measured, so a clone's bytes")
    out.append("  free only when every copy goes. Unreadable paths are missing, never zero.")
    if r.get("rules_warning"):
        out.append(f"  rules.toml ignored: {r['rules_warning']}")
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(prog="disk-report", description="Read-only disk usage report for this Mac.")
    ap.add_argument("--deep", action="store_true", help="walk depth 8 instead of 4 (finds node_modules, .venv, worktrees)")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    ap.add_argument("--min-gib", type=float, default=1.0, help="smallest item to list (GiB, default 1)")
    ap.add_argument("--redact", action="store_true", help="hide names under client folders, Documents, Desktop and cloud roots")
    args = ap.parse_args()
    if sys.platform != "darwin":
        print("disk-report: macOS only (APFS, diskutil, tmutil)", file=sys.stderr)
        return 2
    r = build(args)
    print(json.dumps(r, indent=2) if args.json else text(r))
    return 1 if r["dua_error"] else 0


if __name__ == "__main__":
    sys.exit(main())
