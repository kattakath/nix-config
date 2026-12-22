# treefmt-nix configuration — the single source of truth for Nix formatting
# and lint-fixing across the whole repo. Wired into `nix fmt` (the wrapper),
# `nix flake check` (the formatting gate) and the pre-commit hook. Change a tool
# HERE and every entrypoint follows.
#
# SCOPE: tools that REWRITE files. Report-only structural lint lives in
# sgconfig.yml + ast-grep/rules/ and is gated by checks.<system>.ast-grep, NOT
# here — a checker in a formatter slot would make `nix fmt` (and the pre-commit
# hook, which is the same binary) fail with nothing to fix.
_:

{
  # Anchors the project root for treefmt's file walk.
  projectRootFile = "flake.nix";

  programs = {
    # RFC 166 official style — the de-facto Nix formatter (nixpkgs-fmt is archived).
    nixfmt.enable = true;

    # Anti-pattern linter; in treefmt it runs `statix fix` to auto-repair.
    statix.enable = true;

    # Removes unused bindings / dead let-expressions (`deadnix --edit`).
    deadnix.enable = true;

    # CSS: the Opera User CSS files only (an ALLOWLIST, like every rewriter here). The
    # pinned module's default `includes` also takes *.md, *.yml, *.js and more, and
    # treefmt globs match at any depth, so it would reformat sites/ trees in the LIVE
    # closure and hook JavaScript. Setting the option replaces that default.
    # Rejected: biome. Its treefmt-nix module defaults to `formatCommand = "check"`
    # (lint plus fix), a checker in a formatter slot (see SCOPE above), and its own
    # default includes are just as wide.
    prettier = {
      enable = true;
      includes = [ "modules/home/*.css" ];
    };
  };

  # NOT enabled, and both for the same reason: a treefmt formatter REWRITES, and
  # treefmt's default file selection is far wider than it looks.
  #
  # `programs.typos` — measured 2026-09-12. Enabled with no `includes`, it took
  # `--write-changes` to the whole tree: it modified `secrets/*.age` (age
  # CIPHERTEXT), pulled a vendored PNG into scope, and
  # "corrected" `mis` -> `miss` inside hook JavaScript. Nothing was committed, but
  # that is the lesson: spell-checking this repo is an ALLOWLIST project — this
  # repo's own authored prose only — not a one-line enable.
  #
  # `programs.mdsh` — executes marked shell blocks to refresh a document in place.
  # The pinned module defaults to `includes = [ "README.md" ]` (treefmt-nix
  # programs/mdsh.nix:9) and treefmt globs match at ANY DEPTH, so one line would
  # run `bash -c` over every README.md in the tree, during a local `nix fmt`, as
  # the operator. Today every one is authored here; when `skills/` and
  # `plugins/` were vendored here (both now live in github:kattakath/skills) it
  # would have been third-party content this fleet's rules class as data.
  #
  # Both arrive in their own change, with an explicit allowlist and, for mdsh, a
  # single canary block. See docs/monoflake-capsule-adr.md §4.

  settings = {
    # deadnix prunes first, statix repairs, nixfmt has the final say on layout.
    # Lower priority runs earlier; nixfmt last so formatting is never clobbered.
    formatter = {
      deadnix.priority = 1;
      statix.priority = 2;
      nixfmt.priority = 3;
    };

    # Never touch generated state or build outputs.
    global.excludes = [
      "flake.lock"
      "result"
      "result-*"
      "*.md"

      # Generated per-wave by scripts/drv-snapshot.sh, never authored (gitignored).
      ".baseline/**"
    ];
  };
}
