"""checks.<system>.host-census-test: host-census reports retired items still on a host.

Usage: python3 -I host-census-test.py [<host-census script or built bin>]

Every case builds a fixture home in a temp dir; nothing reads the real home.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "host-census.py")

fails = []


def load():
    loader = importlib.machinery.SourceFileLoader("host_census", SCRIPT)
    spec = importlib.util.spec_from_loader("host_census", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def entry(identifier, kind):
    return f'[[retired]]\nidentifier = "{identifier}"\nkind = "{kind}"\nreplacement = "x"\nphase = "phase-x"\n\n'


def write(base, rel, text):
    full = os.path.join(base, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w") as f:
        f.write(text)


def run(mod, base, toml, files=None, dirs=(), extra=()):
    """Build the fixture home under base/home; return (exit code, stdout lines)."""
    home = os.path.join(base, "home")
    os.makedirs(home, exist_ok=True)
    for rel, text in (files or {}).items():
        write(home, rel, text)
    for rel in dirs:
        os.makedirs(os.path.join(home, rel), exist_ok=True)
    write(base, "retire/phase-x.toml", toml)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = mod.main(["--home", home, "--retire-dir", os.path.join(base, "retire"), *extra])
    return code, out.getvalue().splitlines()


PLUGIN = entry("example-plugin@example", "plugin-id")
INSTALLED = ".claude/plugins/installed_plugins.json"
SETTINGS = ".claude/settings.json"


def no_launchctl(mod):
    mod.LAUNCHCTL = "host-census-test-no-such-launchctl"


def test_plugin_installed(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        files = {INSTALLED: json.dumps({"version": 2, "plugins": {"example-plugin@example": [{}]}})}
        code, lines = run(mod, base, PLUGIN, files)
        expect(code == 1, f"installed: exit {code}, want 1 ({lines})")
        want = "CENSUS plugin-id example-plugin@example installed_plugins.json"
        expect(want in lines, f"installed: lines {lines}")


def test_plugin_data_dir(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        code, lines = run(mod, base, PLUGIN, dirs=[".claude/plugins/data/example-plugin-example"])
        expect(code == 1, f"data dir: exit {code}, want 1 ({lines})")
        expect(
            any(l.startswith("CENSUS plugin-id example-plugin@example ") and "plugins/data/example-plugin-example" in l for l in lines),
            f"data dir: lines {lines}",
        )


def test_enabled_true_only(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        off = {SETTINGS: json.dumps({"enabledPlugins": {"example-plugin@example": False}})}
        code, lines = run(mod, base, PLUGIN, off)
        expect(code == 0, f"enabled false: exit {code}, want 0 ({lines})")
    with tempfile.TemporaryDirectory() as base:
        on = {SETTINGS: json.dumps({"enabledPlugins": {"example-plugin@example": True}})}
        code, lines = run(mod, base, PLUGIN, on)
        expect(code == 1, f"enabled true: exit {code}, want 1 ({lines})")
        expect(any("settings.json" in l for l in lines), f"enabled true: lines {lines}")


def test_label_plist(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        files = {"Library/LaunchAgents/example-retired-agent.plist": "<plist/>"}
        code, lines = run(mod, base, entry("example-retired-agent", "launchd-label"), files)
        expect(code == 1, f"plist: exit {code}, want 1 ({lines})")
        expect(
            any(l.startswith("CENSUS launchd-label example-retired-agent ") and "LaunchAgents" in l for l in lines),
            f"plist: lines {lines}",
        )


def test_clean(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        files = {INSTALLED: json.dumps({"plugins": {"other@x": []}}),
                 SETTINGS: json.dumps({"enabledPlugins": {"other@x": True}})}
        toml = PLUGIN + entry("~/gone", "path") + entry("torrentStack", "option")
        code, lines = run(mod, base, toml, files)
        expect(code == 0, f"clean: exit {code}, want 0 ({lines})")
        expect(any(l.startswith("host-census: 2 item(s), 0 residue") for l in lines), f"clean: {lines}")


def test_path_exists(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        code, lines = run(mod, base, entry("~/old/thing", "path"), dirs=["old/thing"])
        expect(code == 1, f"path: exit {code}, want 1 ({lines})")
        expect(any(l.startswith("CENSUS path ~/old/thing ") for l in lines), f"path: {lines}")


def run_retire_dir(mod, base, retire):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = mod.main(["--home", os.path.join(base, "home"), "--retire-dir", retire])
    return code, out.getvalue().splitlines()


def test_missing_retire_dir(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        code, lines = run_retire_dir(mod, base, os.path.join(base, "absent"))
        expect(code == 2, f"missing retire dir: exit {code}, want 2 ({lines})")
        expect(
            bool(lines) and lines[0].startswith("could not read"),
            f"missing retire dir: lines {lines}",
        )


def test_empty_retire_dir(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        retire = os.path.join(base, "retire")
        os.makedirs(retire)
        code, lines = run_retire_dir(mod, base, retire)
        expect(code == 2, f"empty retire dir: exit {code}, want 2 ({lines})")


def test_unreadable_json(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        code, lines = run(mod, base, PLUGIN, {INSTALLED: "{not json"})
        expect(code == 2, f"unreadable: exit {code}, want 2 ({lines})")
        expect(any(l.startswith("could not read ") for l in lines), f"unreadable: {lines}")


def test_launchctl_absent(mod):
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        code, lines = run(mod, base, entry("example-retired-agent", "launchd-label"))
        expect(code == 0, f"launchctl absent: exit {code}, want 0 ({lines})")
        expect(any(l.startswith("SKIP launchd") for l in lines), f"launchctl absent: {lines}")


def test_phase_zero_items(mod):
    # --phase filters BEFORE the scan: a live item retired in another phase is not a hit, and
    # the zero-items line names the phase (so an empty phase never reads as a full clean).
    no_launchctl(mod)
    with tempfile.TemporaryDirectory() as base:
        files = {INSTALLED: json.dumps({"plugins": {"example-plugin@example": []}})}
        code, lines = run(mod, base, PLUGIN, files, extra=("--phase", "phase-y"))
        expect(code == 0, f"phase zero items: exit {code}, want 0 ({lines})")
        expect(
            "host-census: 0 item(s) for phase phase-y, 0 residue" in lines,
            f"phase zero items: {lines}",
        )
        code, lines = run(mod, base, PLUGIN, files, extra=("--phase", "phase-x"))
        expect(code == 1, f"phase match: exit {code}, want 1 ({lines})")


def expect(cond, what):
    if not cond:
        fails.append(what)


def main():
    mod = load()
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        before = len(fails)
        t(mod)
        print(("ok   " if len(fails) == before else "FAIL ") + t.__name__)
    for f in fails:
        print("  " + f)
    print(f"host-census-test: {len(tests)} test(s), {len(fails)} failure(s)")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
