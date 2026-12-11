"""Drift check: disk-report still offers what the pinned kattakath/skills `disk-cleanup`
plugin uses. Run by checks.<system>.skills-cli-contracts. Usage:

  skills-cli-contracts.py <skills plugins dir> <disk-report.py> <disk-report bin> <extractor.py>

The CONTRACT IS READ FROM THE PINNED PLUGIN, never restated here (one source):
  - every `disk-report --flag` its skill uses exists in `disk-report --help`;
  - every per-item field its README's Requires line names in backticks (`cleaner`) is set
    on an item by disk-report's own attach_cleaner (what `--json` emits per item).
A pin bump that needs a flag or field disk-report lacks turns this RED, and so does a
disk-report change that drops one the plugin still uses. (gif-meme's contract with
media-gif lives in the media-cli capsule, which owns media-gif.)

The skill-flag extractor is NOT written here: <extractor.py> is the media-cli capsule's
gif-meme-contract.py, whose `flags_on_lines` / `help_flags` both checks use.
"""
import importlib.machinery
import importlib.util
import re
import sys

plugins, dr_py, dr_bin, extractor_py = sys.argv[1:5]
fails = []


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


extractor = load("skill_flags", extractor_py)


def check(cond, what):
    print(("  ok    " if cond else "  FAIL  ") + what)
    if not cond:
        fails.append(what)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


print("disk-cleanup -> disk-report")
skill = read(f"{plugins}/disk-cleanup/skills/disk-cleanup/SKILL.md")
readme = read(f"{plugins}/disk-cleanup/README.md")
used = extractor.flags_on_lines(skill, "disk-report")
offered = extractor.help_flags(dr_bin)
check(bool(used), f"the skill invokes disk-report with flags ({', '.join(sorted(used)) or 'none found'})")
for f in sorted(used):
    check(f in offered, f"disk-report offers {f}")

req = [ln for ln in readme.split("## Requires", 1)[-1].splitlines() if "disk-report" in ln and "field" in ln]
fields = sorted({t for ln in req for t in re.findall(r"`([a-z_]+)`", ln) if t != "disk-report"})
check(bool(fields), f"README Requires names the item field(s): {', '.join(fields) or 'none found'}")
m = load("disk_report", dr_py)
it = dict(path="/x", size=1, category="cache", risk="safe", note="n", rule="r", spec={"cleaner": "trash {path}"})
m.attach_cleaner(it, {"engine": None, "sims": {"runtimes": {}}})
for f in fields:
    check(f in it, f"attach_cleaner sets `{f}` on an item (what `--json` emits per item)")

print(f"{'FAIL' if fails else 'ok'}: {len(fails)} contract failure(s)")
sys.exit(1 if fails else 0)
