"""residue-gate: no retired identifier survives in any fleet repo's default branch.

Reads docs/retire/*.toml (the retired identifiers and the allowlist) and the fleet
manifest, shallow-clones every repo at its default branch, and runs
`git grep -n -F -e <identifier> HEAD` in each clone, so only COMMITTED files on the
origin's default branch are searched, never a working tree that can lag.

Exit codes: 0 clean, 1 residue found, 2 a repo could not be scanned.
Read-only: it clones into --clone-root and reports; it changes no repo.
"""
import argparse
import fnmatch
import os
import re
import subprocess
import sys
import tempfile
import tomllib
from typing import NamedTuple

GIT = "git"

# Paths that may always name a retired identifier: the retire files themselves and
# this gate's own test. Globs use fnmatch, where `*` also crosses `/`.
DEFAULT_ALLOW = ["docs/retire/**", "packages/residue-gate-test.py"]
MANIFEST = ".claude/skills/fleet-doctor/fleet-repos.txt"
RETIRE_DIR = "docs/retire"
KINDS = {
    "path", "option", "plugin-id", "launchd-label", "job-name",
    "secret-handle", "shared-copy", "check-name",
}
GREP_LINE = re.compile(r"^(.*?):(\d+):")


class RepoRef(NamedTuple):
    name: str  # owner/repo, as printed in the report
    url: str


class Retired(NamedTuple):
    identifier: str
    kind: str
    replacement: str
    phase: str


class Hit(NamedTuple):
    repo: str
    path: str
    line: int
    identifier: str
    phase: str
    replacement: str


class ScanError(Exception):
    def __init__(self, repo, reason):
        super().__init__(f"{repo}: {reason}")
        self.repo = repo
        self.reason = reason


def git(args, cwd=None):
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
    return subprocess.run([GIT, *args], cwd=cwd, env=env, capture_output=True, text=True)


def load_retired(retire_dir):
    """Return (retired entries, allow globs) from every *.toml under retire_dir."""
    retired, allow = [], list(DEFAULT_ALLOW)
    if not os.path.isdir(retire_dir):
        return retired, allow
    for name in sorted(os.listdir(retire_dir)):
        if not name.endswith(".toml"):
            continue
        with open(os.path.join(retire_dir, name), "rb") as f:
            doc = tomllib.load(f)
        for e in doc.get("retired", []):
            if e["kind"] not in KINDS:
                raise ValueError(f"{name}: unknown kind {e['kind']!r}")
            retired.append(Retired(e["identifier"], e["kind"], e["replacement"], e["phase"]))
        allow += doc.get("allow", {}).get("paths", [])
    return retired, allow


def load_manifest(path, url_base=None):
    """Parse fleet-repos.txt lines `<forge>/<owner>/<repo>` into RepoRefs."""
    repos = []
    with open(path) as f:
        for raw in f:
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            forge, owner, repo = line.split("/", 2)
            base = url_base.rstrip("/") if url_base else f"https://{forge}"
            repos.append(RepoRef(f"{owner}/{repo}", f"{base}/{owner}/{repo}"))
    return repos


def allowed(path, allow):
    return any(fnmatch.fnmatchcase(path, g) for g in allow)


def clone(repo, clone_root):
    dest = os.path.join(clone_root, repo.name.replace("/", "__"))
    r = git(["clone", "--quiet", "--depth", "1", repo.url, dest])
    if r.returncode != 0:
        raise ScanError(repo.name, (r.stderr.strip().splitlines() or ["clone failed"])[-1])
    return dest


def grep(repo, dest, item):
    # -I skips binary files; exit 1 means no match, anything above is an error.
    r = git(["grep", "-n", "-I", "-F", "-e", item.identifier, "HEAD"], cwd=dest)
    if r.returncode == 1:
        return []
    if r.returncode != 0:
        raise ScanError(repo.name, (r.stderr.strip().splitlines() or ["git grep failed"])[-1])
    found = []
    for out in r.stdout.splitlines():
        m = GREP_LINE.match(out.removeprefix("HEAD:"))
        if m:
            found.append((m.group(1), int(m.group(2))))
    return found


def scan_repo(repo, retired, allow, clone_root):
    dest = clone(repo, clone_root)
    hits = []
    for item in retired:
        for path, line in grep(repo, dest, item):
            if not allowed(path, allow):
                hits.append(Hit(repo.name, path, line, item.identifier, item.phase, item.replacement))
    return hits


def scan(repos, retired, allow, clone_root=None):
    """Hits for every retired identifier outside the allowlist; ScanError if a repo fails."""
    with tempfile.TemporaryDirectory() as tmp:
        root = clone_root or tmp
        os.makedirs(root, exist_ok=True)
        hits = []
        for repo in repos:
            hits += scan_repo(repo, retired, allow, root)
        return hits


def main(argv):
    p = argparse.ArgumentParser(prog="residue-gate", description=__doc__.splitlines()[0])
    p.add_argument("--phase", help="only identifiers retired in this phase")
    p.add_argument("--clone-root", help="directory for the shallow clones (default: a temp dir)")
    p.add_argument("--manifest", default=MANIFEST, help=argparse.SUPPRESS)
    p.add_argument("--retire-dir", default=RETIRE_DIR, help=argparse.SUPPRESS)
    p.add_argument("--url-base", help=argparse.SUPPRESS)
    args = p.parse_args(argv)

    retired, allow = load_retired(args.retire_dir)
    if args.phase:
        retired = [r for r in retired if r.phase == args.phase]
    repos = load_manifest(args.manifest, args.url_base)

    hits, failed = [], []
    with tempfile.TemporaryDirectory() as tmp:
        root = args.clone_root or tmp
        os.makedirs(root, exist_ok=True)
        for repo in repos:
            try:
                hits += scan_repo(repo, retired, allow, root)
            except ScanError as e:
                failed.append(e)
    for e in failed:
        print(f"could not scan {e.repo}: {e.reason}")
    for h in hits:
        print(f"RESIDUE {h.repo}:{h.path}:{h.line} {h.identifier} (retired in {h.phase}, use {h.replacement})")
    if failed:
        return 2
    if hits:
        return 1
    print(f"residue-gate: {len(repos)} repo(s), 0 hit(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
