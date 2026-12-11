"""disk-report: a READ-ONLY account of where this Mac's disk went.

Per item of at least --min-gib (default 1): WHERE (path, $HOME-relative),
WHAT (category), SIZE, RECLAIM (an upper bound) and RISK (safe / ask / keep),
plus the APFS volume table, container free space, purgeable space, local
snapshots, Nix dead paths, Docker's own reclaimable figure, cloud placeholders
and sparse VM images (logical vs on disk).

It measures; it never frees. No code path here writes, moves or frees a file,
and checks.<system>.disk-report-read-only fails the build if one appears.

Each item also carries a `cleaner`: the native command that would free it, or
null with `cleaner_null` saying why none is safe. They are DATA, read from
disk-report-rules.toml and printed for an operator (or the disk-cleanup skill)
to approve; this program never runs one, and checks.<system>.disk-report-cleaners
proves no cleaner reaches a subprocess.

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
import shlex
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
# The fields a rule may carry besides glob/category/risk/note (see the rules file).
SPEC_KEYS = ("cleaner", "cleaner_null", "engine", "probe", "reclaim")
SPEC_INTS = ("min_age_days",)

# Generic rules: category, risk AND cleaner per glob, first match wins. They live in
# disk-report-rules.toml (the one home, filled at build time); this file holds no list
# of its own. Nothing there names a person, a client or a host; the operator's own
# additions go in rules.toml.
RULES_FILE = "@rules@"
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

def rule(r, note):
    """A rules-file table as a rule dict; None when it lacks a valid glob/category/risk."""
    if not (r.get("glob") and r.get("category") in CATEGORIES and r.get("risk") in RISKS):
        return None
    out = {"glob": r["glob"], "category": r["category"], "risk": r["risk"], "note": r.get("note", note)}
    out.update({k: r[k] for k in SPEC_KEYS if isinstance(r.get(k), str)})
    out.update({k: r[k] for k in SPEC_INTS if isinstance(r.get(k), int) and not isinstance(r.get(k), bool)})
    return out


def shipped_rules():
    data = tomllib.loads(Path(RULES_FILE).read_bytes().decode())
    return [x for r in data.get("rule", []) if (x := rule(r, "rule"))]


def stale_after_days():
    """The fleet retention window (`keepSince`, e.g. "3d"), from the rules file's [gcroots]."""
    raw = tomllib.loads(Path(RULES_FILE).read_bytes().decode()).get("gcroots", {}).get("stale_after", "")
    mt = re.fullmatch(r"\s*(\d+)\s*([hdw])\s*", raw)
    if not mt:
        return None
    return int(mt[1]) * {"h": 1 / 24, "d": 1, "w": 7}[mt[2]]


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
                if x := rule(r, "operator rule"):
                    x.setdefault("cleaner_null", "operator rule without a cleaner")
                    extra.append(x)
        except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
            warn = f"{tilde(str(cfg))}: {e}"
    # Each kept path twice: the exact glob makes the walk drill down to it (deeper_rule
    # ignores `**`), and `/**` keeps everything BELOW it, so a narrower shipped rule
    # (a cache, a backup dir) can never offer a cleaner inside a kept tree.
    globs = [tilde(os.path.abspath(expand(k))) for k in keep]
    client = [{"glob": g + tail, "category": "client data", "risk": "keep",
               "note": "client data (operator list)"} for g in globs for tail in ("", "/**")]
    rules = client + extra + shipped_rules()
    return rules, globs, {r["glob"] for r in client + extra}, warn


def classify(path, rules):
    tp = tilde(path)
    for r in rules:
        if glob_match(r["glob"], tp):
            return {"category": r["category"], "risk": r["risk"], "note": r["note"], "rule": r["glob"],
                    "spec": {k: r[k] for k in SPEC_KEYS + SPEC_INTS if k in r}}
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
    for r in rules:
        pat = [s for s in r["glob"].split("/") if s]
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
            covered = [c for c in sub if visit(c, depth + 1, here)]
            rest = size - sum(sizes[c] for c in covered)
            if rest >= min_bytes:
                # the leftovers are classified as an unnamed child would be: what is left in
                # ~/Library/Caches is still cache
                kid = classify(os.path.join(path, "(other)"), rules)
                cls = kid or here or fallback(path)
                # A child under --min-gib whose OWN rule differs from the residual's class
                # (a keep dir inside an ask residual, a cache inside user data) gets its own
                # row instead of taking the residual's risk; the sizes still add up. Under a
                # tenth of --min-gib it stays folded in: such rows are noise, not risk.
                for c in sub:
                    r = None if c in covered or sizes.get(c, 0) < min_bytes / 10 else classify(c, rules)
                    if r and (r["category"], r["risk"]) != (cls["category"], cls["risk"]):
                        items.append(dict(path=c, size=sizes[c], below_min=True, **r))
                        covered.append(c)
                        rest -= sizes[c]
                items.append(dict(path=path, size=rest, residual=True, _covered=covered, **cls))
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


STORE = "/nix/store"


def nix_dead():
    """Bytes a GC of the dead paths would free, hard-link aware. With auto-optimise every
    store file is hard-linked into STORE/.links, and a summed walk counted a file shared
    with a LIVE path in full, over-counting by about 2x. An inode counts only when every
    link but at most one (its .links entry) sits in the dead set. Assumption: the store's
    only cross-path hard links are optimise's (Nix creates no others)."""
    out, err = run(["nix-store", "--gc", "--print-dead"], 600)
    if err and not out:
        return {"error": err}
    paths = [p for p in out.splitlines() if p.startswith(STORE + "/") and os.path.lexists(p)]
    seen = {}  # (dev, ino) -> [bytes on disk, st_nlink, links seen in the dead set, is dir]

    def note(st):
        key = (st.st_dev, st.st_ino)
        if key in seen:
            seen[key][2] += 1
        else:
            seen[key] = [st.st_blocks * 512, st.st_nlink, 1, stat.S_ISDIR(st.st_mode)]

    for p in paths:
        try:
            note(os.lstat(p))
        except OSError:
            continue
        stack = [p] if os.path.isdir(p) and not os.path.islink(p) else []
        while stack:
            try:
                with os.scandir(stack.pop()) as it:
                    for e in it:
                        try:
                            st = e.stat(follow_symlinks=False)
                        except OSError:
                            continue
                        note(st)
                        if stat.S_ISDIR(st.st_mode):
                            stack.append(e.path)
            except OSError:
                continue
    freed = shared = 0
    for size, nlink, k, isdir in seen.values():
        if isdir or nlink <= k + 1:
            freed += size
        else:
            shared += size
    return {"paths": len(paths), "bytes": freed, "shared_with_live": shared}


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


def docker_engine():
    """The running engine's name (`colima`, `docker-desktop`), which decides whose disk a
    Docker cleaner would act on: DOCKER_HOST can point at Colima while Docker Desktop's
    disk still exists (both true on 2026-12-03)."""
    out, err = run(["docker", "info", "--format", "{{.Name}}"], 30)
    return None if err else (out.strip() or None)


def version_key(v):
    return tuple(int(x) for x in re.findall(r"\d+", v or ""))


def sim_runtimes():
    """{asset dir name: runtime} from simctl (read-only). /usr/bin/xcrun on purpose: the
    Nix xcbuild xcrun earlier on PATH cannot find the SDK (measured 2026-12-03). Each
    runtime is marked `newest` when no runtime of its platform has a higher version, so
    a tie keeps both."""
    out, err = run(["/usr/bin/xcrun", "simctl", "runtime", "list", "-j"], 60)
    try:
        data = json.loads(out) if out else None
    except ValueError:
        data = None
    if not isinstance(data, dict):
        return {"error": err or "simctl: no JSON"}
    rows = {}
    for key, r in data.items():
        if not isinstance(r, dict) or not r.get("path"):
            continue
        asset = os.path.basename(os.path.dirname(r["path"].rstrip("/")))
        rows[asset] = {"id": r.get("identifier", key), "platform": r.get("platformIdentifier"),
                       "version": r.get("version"), "build": r.get("build"),
                       "deletable": r.get("deletable", False)}
    top = {}
    for r in rows.values():
        top[r["platform"]] = max(top.get(r["platform"], ()), version_key(r["version"]))
    for r in rows.values():
        r["newest"] = version_key(r["version"]) >= top[r["platform"]]
    # Two builds of one version tie on `newest` (seen 2026-12-11: a beta build beside the
    # release), so neither was ever offered. The tie breaks on the build each installed SDK
    # actually picks: `match list`'s chosenRuntimeBuild (defaultBuild is only the SDK's
    # preference and may not be installed). Its platform ids name the device SDK
    # (iphoneos), not the runtime's (iphonesimulator), so the match is by build, which is
    # unique across platforms. No match list: the tie stands and both are kept.
    out, _ = run(["/usr/bin/xcrun", "simctl", "runtime", "match", "list", "-j"], 60)
    try:
        chosen = {v.get("chosenRuntimeBuild") for v in json.loads(out).values() if isinstance(v, dict)}
    except (ValueError, AttributeError):
        chosen = set()
    for plat in top:
        tied = [r for r in rows.values() if r["platform"] == plat and r["newest"]]
        if len(tied) > 1 and any(r["build"] in chosen for r in tied):
            for r in tied:
                r["newest"] = r["build"] in chosen
    return {"runtimes": rows}


def sim_devices():
    """The unavailable simulator devices (runtime no longer installed): the only ones the
    Devices rule's cleaner frees. simctl's own `dataPathSize`, so no walk of a tree that can
    hold an iCloud File Provider mirror (readdir stalls there); a lower bound for the same
    reason."""
    out, err = run(["/usr/bin/xcrun", "simctl", "list", "devices", "-j"], 60)
    try:
        devs = json.loads(out)["devices"]
    except (ValueError, KeyError, TypeError):
        return {"error": err or "simctl: no JSON"}
    gone = [d for ds in devs.values() for d in ds if isinstance(d, dict) and d.get("isAvailable") is False]
    return {"unavailable": len(gone), "bytes": sum(int(d.get("dataPathSize") or 0) for d in gone)}


GUEST_TEMP = ["/var/folders", "/tmp"]


def colima_guest():
    """Guest-side bytes Docker's own figures cannot see. A host TMPDIR passed into a
    container lands under the guest's /var/folders (not shared with the host), so files a
    tool leaks there grow the VM's root disk invisibly (measured 2026-12-11). Plus whether
    the root is mounted `discard` (then freed guest blocks return to the host sparse disk
    on their own). Called only when Colima is the running engine, so it never boots a VM."""
    out, err = run(["colima", "ssh", "--", "sudo", "-n", "du", "-sxk"] + GUEST_TEMP, 120)
    temp = {}
    for ln in out.splitlines():
        kb, _, path = ln.partition("\t")
        if kb.isdigit() and path in GUEST_TEMP:
            temp[path] = int(kb) * 1024
    if not temp:
        return {"error": err or "colima ssh: no du output"}
    opts, _ = run(["colima", "ssh", "--", "findmnt", "-no", "OPTIONS", "/"], 60)
    return {"guest_temp": temp, "root_discard": ("discard" in opts.strip().split(",")) if opts.strip() else None}


GCROOTS_AUTO = "/nix/var/nix/gcroots/auto"


def stale_gcroots(limit=25):
    """Indirect GC roots (gcroots/auto -> a link somewhere -> a store path) whose link is
    older than the fleet retention window yet still in place, with their closure size.
    nh's daily run ages generations and many roots, but some roots outlive it (seen
    2026-12-11: one from a config retired months earlier). Profile generations are left
    out (their retention is the generation count). INFORMATION ONLY: closures overlap, so
    the sizes are upper bounds and never enter RECLAIM."""
    days = stale_after_days()
    if days is None:
        return {"error": "no [gcroots] stale_after in the rules file"}
    try:
        names = sorted(os.listdir(GCROOTS_AUTO))
    except OSError as e:
        return {"error": f"{GCROOTS_AUTO}: {e.strerror}"}
    now, rows = time.time(), []
    for n in names:
        try:
            link = os.readlink(os.path.join(GCROOTS_AUTO, n))
            age = (now - os.lstat(link).st_mtime) / 86400
            store = os.path.realpath(link)
        except OSError:
            continue  # dangling (the GC ignores it) or unreadable
        if "/profiles/" in link or not store.startswith(STORE + "/") or age <= days:
            continue
        rows.append({"link": link, "age_days": int(age), "store_path": store})
    if rows:
        out, _ = run(["nix", "path-info", "--closure-size", "--json"] + sorted({r["store_path"] for r in rows}), 120)
        try:
            info = json.loads(out)
        except ValueError:
            info = {}
        # nix 2.19+ prints {path: {...}}; older releases a list of {"path": ...}
        if isinstance(info, list):
            info = {x.get("path"): x for x in info if isinstance(x, dict)}
        for r in rows:
            r["closure_bytes"] = (info.get(r["store_path"]) or {}).get("closureSize")
    rows.sort(key=lambda r: -(r.get("closure_bytes") or 0))
    return {"stale_after_days": days, "count": len(rows), "roots": rows[:limit]}


def newest_mtime(path, budget_s=10):
    """The newest mtime under path (lstat only), or None when the scan ran out of time."""
    newest, stack, start = os.lstat(path).st_mtime, [path], time.monotonic()
    while stack:
        if time.monotonic() - start > budget_s:
            return None
        try:
            with os.scandir(stack.pop()) as it:
                for e in it:
                    try:
                        st = e.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    newest = max(newest, st.st_mtime)
                    if stat.S_ISDIR(st.st_mode):
                        stack.append(e.path)
        except OSError:
            continue
    return newest


def attach_cleaner(it, ctx):
    """Sets `cleaner` (a command string, or None), `cleaner_null` (why None) and
    `needs_individual_approval` from the item's rule. The string is only ever stored."""
    spec = it.pop("spec", None)
    it["needs_individual_approval"] = it["risk"] == "ask"
    cmd, why = None, None
    if it["risk"] == "keep":
        why = "keep: never offered"
    elif it.get("residual"):
        why = "residual: files spread across the folder, no single target"
    elif spec is None:
        why = "unclassified: review by hand"
    elif not spec.get("cleaner"):
        why = spec.get("cleaner_null") or "the rule names no cleaner"
    elif spec.get("engine") and ctx.get("engine") != spec["engine"]:
        why = f"the running Docker engine is {ctx.get('engine') or 'unknown'}, not {spec['engine']}"
    elif spec.get("probe") == "simruntime":
        sims = ctx.get("sims", {})
        rt = sims.get("runtimes", {}).get(os.path.basename(it["path"]))
        if "error" in sims:
            why = f"runtime list unavailable: {sims['error']}"
        elif rt is None:
            why = "not in simctl's runtime list"
        elif rt["newest"]:
            why = f"newest runtime for its platform ({rt['version']})"
        elif not rt["deletable"]:
            why = "simctl marks it not deletable"
        else:
            it["runtime_version"] = rt["version"]
            cmd = spec["cleaner"].replace("{id}", shlex.quote(rt["id"]))
    elif spec.get("probe") == "simdevices" and ctx.get("devices", {}).get("unavailable") == 0:
        why = "no unavailable simulator devices"
    elif spec.get("min_age_days"):
        days = spec["min_age_days"]
        try:
            newest = newest_mtime(it["path"])
        except OSError:
            newest = None
        if newest is None or time.time() - newest < days * 86400:
            why = f"modified within {days} days (or not fully scanned): may belong to a running session"
        else:
            cmd = spec["cleaner"].replace("{path}", shlex.quote(it["path"]))
    else:
        cmd = spec["cleaner"].replace("{path}", shlex.quote(it["path"]))
    it["cleaner"], it["cleaner_null"] = cmd, why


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

# The system trees after /private/var/lib sit on the Data volume too; unwalked, their bytes
# landed in `unattributed` (their rules: keep or ask, never a cleaner).
ROOTS = [HOME, "/Applications", "/Library", "/opt", "/Users/Shared", "/usr/local",
         "/private/var/folders", "/private/var/lib", "/System/Volumes/Data/System/Library/AssetsV2",
         "/private/var/db", "/private/var/vm", "/private/var/log", "/private/var/protected", "/private/tmp",
         "/System/Volumes/Data/macOS Install Data"]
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
        covered = it.pop("_covered", None)
        if not it.get("residual"):
            it["clones_elsewhere"] = max(0, it["size"] - dedup.get(it["path"], it["size"]))
        elif it["path"] in dedup:
            # the residual's deduplicated share: the folder's, less its listed children's
            rest = dedup[it["path"]] - sum(dedup.get(c, sizes.get(c, 0)) for c in covered)
            it["clones_elsewhere"] = max(0, it["size"] - rest)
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
    nix_rule = classify("/nix/store", rules) or {"category": "Nix store", "risk": "ask",
                                                 "note": "no rule", "rule": None}
    if nix_vol:
        items.append(dict(path="/nix/store", size=nix_vol, reclaim=nix.get("bytes", 0), **nix_rule))
    docker = docker_df()
    docker["engine"] = docker_engine()
    ctx = {"engine": docker["engine"], "sims": sim_runtimes(), "devices": sim_devices()}
    colima = colima_guest() if docker["engine"] == "colima" else None
    for it in items:
        spec = it.get("spec") or {}
        engine = spec.get("engine")
        if it["category"] == "container images" and "reclaimable" in docker and engine == docker["engine"]:
            # Docker's own figure, for the running engine's disk only; it frees host
            # space only once the VM disk is trimmed
            it["reclaim"] = docker["reclaimable"]
            it["note"] += "; RECLAIM is Docker's figure, inside the VM disk"
        if engine == "colima" and colima and "guest_temp" in colima:
            it["note"] += (f"; guest temp {sum(colima['guest_temp'].values()) / GIB:.1f} GiB is guest"
                           " filesystem data, outside Docker's figure and its cleaner")
        if spec.get("reclaim") == "none":
            it["reclaim"] = 0
        elif spec.get("probe") == "simdevices" and "bytes" in ctx["devices"]:
            it["reclaim"] = min(it["size"], ctx["devices"]["bytes"])
        # Bytes that are APFS clones counted under another item free nothing here, so the
        # JSON's RECLAIM nets them out (the text report already printed the share).
        it.setdefault("reclaim", 0 if it["risk"] == "keep" else max(0, it["size"] - it.get("clones_elsewhere", 0)))
        attach_cleaner(it, ctx)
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
        "nix": nix, "docker": docker, "simulator_runtimes": ctx["sims"], "cloud": cloud_rows, "items": items, "summary": summary,
        "rules_warning": rules_warn, "simulator_devices": ctx["devices"], "colima": colima,
        "gcroots": stale_gcroots(),
    }
    if args.redact:
        redact(report, client_roots, operator_globs)
    for it in report["items"]:
        it["path"] = tilde(it["path"])
    for row in report["gcroots"].get("roots", []):
        row["link"] = tilde(row["link"])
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
                hidden_as = f"<{it['category']} #{i + 1}>"
                if it.get("cleaner"):
                    it["cleaner"] = it["cleaner"].replace(shlex.quote(it["path"]), hidden_as)
                it["path"] = hidden_as
                break
    for i, row in enumerate(report["cloud"]):
        row["path"] = f"<cloud root #{i + 1}>"
    # A root's link and its store path's name both carry project names: keep the hash only.
    for i, row in enumerate((report.get("gcroots") or {}).get("roots", [])):
        row["link"] = f"<gcroot #{i + 1}>"
        row["store_path"] = row["store_path"][:len(STORE) + 33]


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
    out.append(f"  {'SIZE':>7} {'RECLAIM':>7} {'RISK':<4}  {'CL':<3} {'CATEGORY':<17} WHERE  [note]")
    cmds = []
    for it in r["items"]:
        extra = []
        if it.get("clones_elsewhere", 0) >= GIB // 10:
            extra.append(f"{it['clones_elsewhere'] / GIB:.1f} GiB are clones counted elsewhere")
        if "logical" in it and it["logical"] > it["size"] * 1.1:
            extra.append(f"sparse: logical {it['logical'] / GIB:.1f} GiB")
        if it.get("residual"):
            extra.append("files not in a listed child")
        note = "; ".join([it["note"]] + extra)
        ref = "-"
        if it.get("cleaner"):
            cmds.append(it["cleaner"])
            ref = f"#{len(cmds)}"
        out.append(f"  {g(it['size'])} {g(it['reclaim'])} {it['risk']:<4}  {ref:<3} {it['category']:<17} {it['path']}  [{note}]")
    if cmds:
        out.append("\n  CL = the native command that frees the item (`--json`: `cleaner`, or `cleaner_null`")
        out.append("  with the reason). Printed for approval only: this report runs none of them.")
        out += [f"  #{n:<3} {c}" for n, c in enumerate(cmds, 1)]
    n = r["nix"]
    out.append(f"\nNix dead paths: {n.get('paths', '-')} paths, {g(n.get('bytes'))} GiB"
               + (f"  [{n['error']}]" if "error" in n else
                  f"  (hard-link aware; {g(n.get('shared_with_live'))} GiB more stay linked from live paths)"))
    d = r["docker"]
    out.append(f"Docker reclaimable (inside its VM disk): {g(d.get('reclaimable'))} GiB"
               + (f"  [unavailable: {d['error']}]" if "error" in d else ""))
    c = r.get("colima")
    if c:
        out.append("Colima guest temp (not Docker data): "
                   + (", ".join(f"{p} {g(b)} GiB" for p, b in c["guest_temp"].items())
                      + f"; root mounted discard: {c['root_discard']}" if "guest_temp" in c else f"[{c['error']}]"))
    sd = r.get("simulator_devices") or {}
    if "unavailable" in sd:
        out.append(f"Simulator devices without a runtime: {sd['unavailable']}, {g(sd['bytes'])} GiB of data")
    gr = r.get("gcroots") or {}
    if gr.get("roots"):
        out.append(f"GC roots older than the {gr['stale_after_days']:g}-day retention window and still in place: "
                   f"{gr['count']} (closures overlap: upper bounds, not in RECLAIM)")
        out += [f"  {g(x.get('closure_bytes'))} GiB  {x['age_days']:4} d  {x['link']}" for x in gr["roots"]]
    elif "error" in gr:
        out.append(f"GC roots: [{gr['error']}]")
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
