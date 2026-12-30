# The fleet's terminal palette + type, held once.
#
# Every terminal-ish surface on this fleet used to carry its OWN copy of the
# Ubuntu ring: Ghostty's `palette` list, VS Code's `terminal.ansi*` keys, and the
# type size Terminal.app is held at. Three copies, no shared source, and they had
# already drifted — VS Code still held pre-lift Tango in seven of sixteen slots,
# i.e. exactly the seven the WCAG work below exists to fix.
#
# This module is that source. It is DATA plus two derivations, deliberately:
#
#   * NO packages, NO activation, NO platform gate. It is pure options, so it
#     evaluates on aarch64-linux as happily as on aarch64-darwin. Each CONSUMER
#     keeps its own gate (Ghostty is `isMacosHost`, VS Code is `isDarwin`).
#   * The derived surface hangs off `config.lib`, which is home-manager's own
#     documented extension point for exactly this — `lib.mkOption` of
#     `attrsOf attrs`, pinned home-manager modules/misc/lib.nix:5. It is the same
#     seam `config.lib.base16` and `config.lib.stylix` use.
#
# WHY NOT STYLIX, the answer everyone reaches for first: its Ghostty target
# hardcodes `"9=${base08}" "10=${base0B}" … "14=${base0C}"`, i.e. every BRIGHT
# slot is emitted as its NORMAL partner, and slots 0 and 7 are seized for
# background/foreground. Eight of the sixteen values below would come out wrong
# and the measured pair separation would be gone — for +16 flake.lock nodes
# against a lock deliberately kept lean. base16.nix was the close runner-up
# (+2 nodes, round-trips the ring exactly) and lost on two counts: it carries no
# fonts at all, and its base24 vocabulary FUSES background with ANSI 0 and
# foreground with ANSI 7, the two roles this palette deliberately splits.
#
# grepped home-manager/modules + nix-darwin/modules for terminal/palette/ansi/
# colorScheme/theme — no fleet-wide palette or typography provider option exists
# → custom, for the reasons above. The per-surface options it feeds (Ghostty's
# `themes`, VS Code's `userSettings`) are all upstream.
{
  config,
  lib,
  ...
}:
let
  cfg = config.local.terminalTheme;

  hexColour = lib.types.strMatching "#[0-9A-F]{6}";

  # The ring is INDEXED, not named, because that is what the ANSI slot numbers
  # are — `byName` below is the convenience view, not the storage.
  ansiRing = lib.types.addCheck (lib.types.listOf hexColour) (l: builtins.length l == 16) // {
    description = "16-element list of uppercase #RRGGBB";
  };

  # "#RRGGBB" -> the 16-bit RGB list AppleScript wants: "{r, g, b}", 0-65535.
  # Verified against a live read-back of Terminal.app's stock `Pro` profile,
  # which returns {62099, 62099, 62099} for #F2F2F2-ish text — i.e. 0xFF maps to
  # 65535, so the scale factor is 257, not 256.
  toRgb16 =
    hex:
    let
      digits = {
        "0" = 0;
        "1" = 1;
        "2" = 2;
        "3" = 3;
        "4" = 4;
        "5" = 5;
        "6" = 6;
        "7" = 7;
        "8" = 8;
        "9" = 9;
        "A" = 10;
        "B" = 11;
        "C" = 12;
        "D" = 13;
        "E" = 14;
        "F" = 15;
      };
      body = lib.removePrefix "#" hex;
      channel =
        i:
        toString (
          (digits.${builtins.substring i 1 body} * 16 + digits.${builtins.substring (i + 1) 1 body}) * 257
        );
    in
    "{${channel 0}, ${channel 2}, ${channel 4}}";

  slotNames = [
    "black"
    "red"
    "green"
    "yellow"
    "blue"
    "magenta"
    "cyan"
    "white"
    "brightBlack"
    "brightRed"
    "brightGreen"
    "brightYellow"
    "brightBlue"
    "brightMagenta"
    "brightCyan"
    "brightWhite"
  ];
in
{
  options.local.terminalTheme = {
    enable = lib.mkEnableOption "the fleet terminal palette + type provider" // {
      default = true;
    };

    background = lib.mkOption {
      readOnly = true;
      type = hexColour;
      default = "#300A24";
      description = ''
        The terminal ground. DISTINCT from ANSI slot 0 on purpose: slot 0 is the
        `\e[40m` surface, this is the window. Conflating them is what the base16
        vocabulary does and why it was rejected.
      '';
    };

    foreground = lib.mkOption {
      readOnly = true;
      type = hexColour;
      default = "#FFFFFF";
      description = ''
        The terminal ink. DISTINCT from ANSI slot 7 on purpose, for the same
        reason `background` is distinct from slot 0. 17.58:1 against the ground.
      '';
    };

    cursor = lib.mkOption {
      readOnly = true;
      type = hexColour;
      default = cfg.foreground;
      defaultText = lib.literalExpression "config.local.terminalTheme.foreground";
      description = "Cursor colour. Follows `foreground` unless a host says otherwise.";
    };

    ansi = lib.mkOption {
      readOnly = true;
      type = ansiRing;
      description = ''
        The 16-slot ANSI ring, list index == slot number. This is the single
        source of truth for every terminal surface in the fleet.

        CANONICAL UBUNTU, verbatim from Ptyxis's own Ubuntu.palette (Ubuntu's
        terminal since 24.10) — not a derivation, and not the macOS
        approximation this repo used to vendor as modules/shared/terminal/
        Ubuntu.terminal (dropped in #319; it used #24081B and a DIFFERENT ANSI
        set entirely, dE00 4.12 away on the ground alone).

        The ring is Tango, which is what Ubuntu has shipped for years. Measured
        against #300A24, SIX of sixteen slots failed WCAG AA. Five are lifted
        here; only slot 0 keeps its authentic value, for a measured reason.

        THE LIFT MOVES LIGHTNESS ONLY. Each colour was converted to OKLab, its L
        raised until it reaches 4.5:1 against EVERY session ground (the eight
        one-word aliases in default.nix, not just #300A24), and converted back with
        hue and chroma untouched — every hue shifted by <= 0.6 deg, so red still
        reads as Tango red.

        PAIRS ARE SOLVED TOGETHER, which is the part that is not obvious.
        Lifting a normal slot alone collapses it onto its bright partner: red
        lifted to AA lands dE00 1.55 from br-red, i.e. the same colour, and
        \e[31m vs \e[91m stops meaning anything. So each bright partner is
        pushed further until the pair is dE00 >= 10 apart:

          red      #CC0000 -> #F44031 4.53:1   br #EF2929 -> #FF7163   pair 10.07
          blue     #3465A4 -> #5386C7 4.51:1   br #729FCF -> #76A5D5   pair 10.02
          magenta  #75507B -> #9D77A4 4.52:1   br #AD7FA8 -> #C193BC   pair 10.14
          br-black #555753 -> #828580 4.52:1

        (worst case over all eight grounds — `green` #002303 is the binding one.
        #432 solved against #300A24 alone and landed at exactly 4.51, so the
        first non-red ground pushed four slots to 4.34. Re-solved 2026-11-13;
        each slot moved dE00 <= 1.22 from its #432 value, hue <= 0.53 deg. br-red
        sits at R=FF, so its push trims chroma at the gamut edge, hue kept.)

        Naively "using the bright variant" does NOT work and was measured first:
        br-red is 4.20:1 and br-black 2.41:1, both still failing, and black has
        no brighter Tango variant at all.

        SLOT 0 IS LEFT AUTHENTIC at 1.39:1, deliberately. It is the `\e[40m`
        SURFACE, not ink: lifting it to pass as ink drops white-on-`\e[40m` from
        12.65:1 to 3.90:1, trading a passing role for a failing one.

        Result: 5 of the 6 AA failures fixed, min pairwise dE00 among slots 0-7
        IMPROVES 23.32 -> 23.96, total drift from authentic dE00 71.8 over 7
        moved slots.
      '';
      default = [
        "#2E3436" # 0  black        — authentic Tango, the \e[40m surface
        "#F44031" # 1  red          — lifted from #CC0000
        "#4E9A06" # 2  green
        "#C4A000" # 3  yellow
        "#5386C7" # 4  blue         — lifted from #3465A4
        "#9D77A4" # 5  magenta      — lifted from #75507B
        "#06989A" # 6  cyan
        "#D3D7CF" # 7  white
        "#828580" # 8  brightBlack  — lifted from #555753
        "#FF7163" # 9  brightRed    — pushed off #F44031
        "#8AE234" # 10 brightGreen
        "#FCE94F" # 11 brightYellow
        "#76A5D5" # 12 brightBlue   — pushed off #5386C7
        "#C193BC" # 13 brightMagenta— pushed off #9D77A4
        "#34E2E2" # 14 brightCyan
        "#EEEEEC" # 15 brightWhite
      ];
    };

    font = {
      face = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "UbuntuMono Nerd Font";
        description = "Display family name, as a terminal emulator asks for it.";
      };

      postScriptName = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "UbuntuMonoNF";
        description = ''
          The SAME face, spelled the way Terminal.app's `font name` property
          wants it — a PostScript name, not the display family. Getting this
          wrong is silent: Terminal keeps its previous font, logs nothing, and
          returns no error.

          VERIFIED on this machine rather than assumed:
          `fc-match -f '%{postscriptname}' "UbuntuMono Nerd Font"` -> UbuntuMonoNF.
          Re-check it if the nerd-fonts pin moves.
        '';
      };

      sizes = {
        ghostty = lib.mkOption {
          readOnly = true;
          type = lib.types.ints.positive;
          default = 18;
          description = ''
            NOT a typo against the 16 the other surfaces use. Ghostty rasterizes
            thinner than Terminal.app at the same nominal size, so per-surface
            sizes are modelled rather than flattened to one number.
          '';
        };

        vscodeTerminal = lib.mkOption {
          readOnly = true;
          type = lib.types.ints.positive;
          default = 16;
          description = "VS Code's integrated terminal. See `ghostty` for why these differ.";
        };

        terminalApp = lib.mkOption {
          readOnly = true;
          type = lib.types.ints.positive;
          default = 16;
          description = ''
            Terminal.app, held here on EVERY profile — type size is ergonomics,
            not a visual tell, so even a sandbox host gets it.
          '';
        };
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Derived views. Nothing here is a second source of truth — each is a pure
    # function of the options above, in the wire format one consumer wants.
    lib.terminalTheme = {
      inherit (cfg)
        background
        foreground
        cursor
        ansi
        font
        ;

      # Exported because Terminal.app is the one consumer that cannot take a hex
      # string — its Apple Events interface speaks 16-bit RGB lists.
      inherit toRgb16;

      # Slot number -> role name, for consumers that key by name (VS Code's
      # terminal.ansiBrightBlack, fzf's colour names, …).
      byName = lib.listToAttrs (
        lib.imap0 (i: name: lib.nameValuePair name (builtins.elemAt cfg.ansi i)) slotNames
      );

      # Ghostty's own wire format for a palette entry: "N=#RRGGBB".
      ghosttyPalette = lib.imap0 (i: colour: "${toString i}=${colour}") cfg.ansi;
    };
  };
}
