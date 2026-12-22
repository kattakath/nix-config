{
  lib,
  pkgs,
  loginName,
  fullName,
  domainName,
  ...
}:
# The identity the document house style (Google Docs AND PDF) stamps — DERIVED, never retyped —
# and the tools its scripts run on.
#
# The `house-style` plugin (github:kattakath/skills) builds a Google Doc or a PDF from Markdown
# with scripts. They are public and carry no person: they read the author and the account that
# must own a Doc from `$XDG_CONFIG_HOME/house-style/config.json`. This module is that file.
# `author` is `fullName` and `owner` is the Workspace account, spelled exactly as
# `fleet.googleAccount` is (modules/parts/identity.nix). Every input is an identity ARGUMENT —
# `loginName`, `fullName`, `domainName`, which `mkDarwin`/`mkNixos` thread through
# `extraSpecialArgs` — so a `lib.mkDarwin { identity = …; }` consumer renders their own file.
#
# The STYLE is deliberately not here. Fonts and colours live once, in the plugin's `style.json`,
# which its Docs build, its PDF build and agentic-jobseek's résumé theme all read; a second copy
# in Nix could only drift. Change the look there.
#
# UPSTREAM FIRST — what was checked, and why it is this small:
#
#   * pinned home-manager `modules/programs/pandoc.nix` (`programs.pandoc`: `enable`, `package`,
#     `defaults`, `templates`, `citationStyles`). It writes a pandoc defaults file and wraps
#     pandoc with `--defaults`, so it CAN carry `metadata.author` and a `reference-doc`. It was
#     not used: a reference doc cannot express the table formatting, the diagram centring or
#     the Title Case the plugin's scripts apply, and enabling it installs a wrapped pandoc
#     beside the plain one already in `home.packages` (default.nix).
#   * typix (github:loqusion/typix), the community flake for Typst. Its `buildTypstProject`
#     builds ONE fixed project inside a flake (docs read 2026-11-14); this needs a command that
#     turns any Markdown file into a PDF at run time, also in a cloud session with no Nix. Not
#     adopted — and it would be a new flake input for a job `pkgs.typst` already does.
#   * nixpkgs `google-fonts` ships Google Sans as the VARIABLE font only (google/fonts
#     `ofl/googlesans`, read 2026-11-14). The PDF theme uses static cuts, including the 17pt
#     optical size, so the plugin vendors its fonts and none is installed from here.
#   * nixpkgs has every engine the scripts run on — `pandoc`, `typst`,
#     `python3Packages.pdfminer-six` — and those ARE used below. No package ships the style.
#
# So the Lego is the plainest one: `pkgs.formats.json` renders an attrset and `xdg.configFile`
# places it; plugin-mcp.nix renders desktop-commander's config with the same `pkgs.formats.json`.
#
# The interpreter follows beancount.nix: an env named by a session variable, NOT a second
# `python3` on PATH. Darwin-only, like `pandoc` in default.nix — documents are made on the Mac,
# and raspberry's closure must not grow for it.
#
# The scripts reject a key they do not know, so a typo here fails loudly at run time.
let
  names = import ../_lib/derived-names.nix;
  settings = {
    identity = {
      author = fullName;
      owner = names.googleAccount { inherit loginName domainName; };
    };
  };
  # No python-docx: gdoc.py (Markdown -> .docx) is retired; Google Docs are written natively
  # through the Kattakath Workspace connector (global CLAUDE.md § Document house style).
  python = pkgs.python3.withPackages (ps: [
    ps.pdfminer-six # font_probe.py
  ]);
in
lib.mkMerge [
  {
    xdg.configFile."house-style/config.json".source =
      (pkgs.formats.json { }).generate "house-style-config.json"
        settings;
  }
  (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    home.packages = [
      pkgs.typst # pdf.py; pandoc is already in default.nix
      # doc_md.py --check, which the plugin's drive_create_file gate runs and which fails closed
      # without it. No home-manager option covers markdownlint (searched 2026-12-22).
      pkgs.markdownlint-cli2
    ];
    home.sessionVariables.HOUSE_STYLE_PYTHON = "${python}/bin/python3";
  })
]
