# A content-hash-pinned Chrome for Testing, exported as PUPPETEER_EXECUTABLE_PATH,
# plus the two agent browser-rail MCP launchers (below).
# puppeteer renders the JSON Resume PDFs (packages/jsonresume.nix), and a render must
# not change because the daily browser auto-updated overnight. So puppeteer gets a
# browser that moves only with a nixpkgs bump. A private repo pins the same nixpkgs
# derivation in its own flake, independently of this module.
#
# ---- upstream-first --------------------------------------------------------
# grepped the pinned home-manager/modules for playwright | PLAYWRIGHT | puppeteer |
# PUPPETEER | chrome-devtools (re-run 2026-11-14): one hit, programs.github-copilot-cli's MCP example, which
# launches `@playwright/mcp` and pins no browser. No option owns "pin a browser
# for a tool", so this is plain `home.sessionVariables`.
# The BROWSER is off the shelf: nixpkgs `playwright-driver.browsers-chromium`
# (fixed-output CfT). nixpkgs `chromium` lost on platform — `*-linux` only, so
# it cannot run on the Mac.
#
# darwin only. The executable path below is the macOS zip layout. aarch64-linux
# ships `chrome-linux-arm64/chrome` instead (nixpkgs playwright/chromium.nix) and
# no host here needs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.browser.pinnedChrome;
  pw = pkgs.playwright-driver;

  # `browsers-chromium` is a linkFarm keyed `chromium-<revision>`. The revision
  # comes from the same derivation's passthru, so a nixpkgs bump cannot leave
  # this pointing at a directory that no longer exists.
  chromeExecutable =
    "${pw.browsers-chromium}/chromium-${pw.browsersJSON.chromium.revision}"
    + "/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing";

  # Fails the BUILD if the zip layout ever moves, instead of puppeteer failing at
  # render time. The output holds no store path, so it adds no runtime reference.
  layoutCheck = pkgs.runCommand "pinned-chrome-layout-check" { } ''
    test -x ${lib.escapeShellArg chromeExecutable} || {
      echo "pinned-chrome.nix: no executable at ${chromeExecutable}" >&2
      exit 1
    }
    mkdir -p "$out"
  '';

  # ---- the two agent browser rails (page-tools plugin, github:kattakath/skills) ----
  # Every argument lives HERE, so each client config names only a command and has
  # nothing to drift. Claude Code, grok and qwen read the plugin's .mcp.json; agy
  # cannot, so it gets the same two names through programs.antigravity-cli below.
  #
  # playwright-chrome-mcp: nixpkgs playwright-mcp in --extension mode drives the
  #   operator's REAL Chrome through the force-installed Playwright Extension
  #   (infra/google-workspace/chrome.nix), one tab group per client. Measured
  #   2026-11-18: trusted clicks, no listening port. Rejected: Kapture (one
  #   maintainer, an Origin-less loopback port) and CDP autoConnect (whole browser).
  # chrome-devtools-cft-mcp: Google's chrome-devtools-mcp LAUNCHING the pinned CfT
  #   above, headless, throwaway profile, over a pipe. Measured the same day: trusted
  #   clicks. Its one pin lives in ./packages/chrome-devtools-mcp.nix. It refuses chrome:// URLs by itself.
  playwrightChromeMcp = pkgs.writeShellApplication {
    name = "playwright-chrome-mcp";
    runtimeInputs = [ pkgs.playwright-mcp ];
    # --output-dir: snapshots and logs otherwise land in the agent's CWD (a repo).
    text = ''exec playwright-mcp --extension --output-dir "''${XDG_STATE_HOME:-$HOME/.local/state}/playwright-mcp" "$@"'';
  };
  chromeDevtoolsCftMcp = pkgs.writeShellApplication {
    name = "chrome-devtools-cft-mcp";
    runtimeInputs = [ (pkgs.callPackage ./packages/chrome-devtools-mcp.nix { }) ];
    text = ''
      exec chrome-devtools-mcp \
        --executablePath ${lib.escapeShellArg chromeExecutable} \
        --isolated --headless "$@"
    '';
  };
in
{
  options.programs.browser.pinnedChrome.enable = lib.mkEnableOption ''
    a Nix-pinned Chrome for Testing as PUPPETEER_EXECUTABLE_PATH, so puppeteer's
    PDF renders never follow an auto-updating browser. The browser closure is
    ~370 MiB, so enable it only where puppeteer runs
  '';
  # What the capsule cannot know: the marketplace qwen installs page-tools from. Glue sets it
  # (modules/home/browser.nix).
  options.programs.browser.pinnedChrome.pageToolsMarketplace = lib.mkOption {
    type = lib.types.str;
    description = "The git marketplace URL qwen installs the page-tools extension from (`<url>:page-tools`).";
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    # Interpolating the store path is what roots the closure in the profile.
    # The linkFarm has no bin/, so a home.packages entry would add nothing.
    home.sessionVariables.PUPPETEER_EXECUTABLE_PATH = chromeExecutable;

    # Puts the layout check in the build graph; it installs nothing.
    home.extraDependencies = [ layoutCheck ];

    home.packages = [
      playwrightChromeMcp
      chromeDevtoolsCftMcp
    ];

    # agy only: the module writes ~/.gemini/config/mcp_config.json. `package = null`
    # because agy is already machine-wide (hosts/macos.nix environment.systemPackages).
    programs.antigravity-cli = {
      enable = true;
      package = null;
      mcpServers = {
        playwright.command = "playwright-chrome-mcp";
        chrome-devtools.command = "chrome-devtools-cft-mcp";
      };
    };

    # qwen reads the page-tools PLUGIN itself (it installs Claude-marketplace plugins as
    # git-cloned extensions under ~/.qwen/extensions), so no second copy of the server list.
    # Its extension store is qwen's own state, so this is a guard, like claudeCodePlugins in
    # ./claude-plugins.nix: install only when missing, with --auto-update so a page-tools
    # release reaches it without Nix. qwen is machine-wide (hosts/macos.nix).
    # upstream-first: pinned home-manager/modules has no qwen-code module, and no community
    # tool owns installing a qwen extension — qwen's own `extensions install` is the tool.
    home.activation.qwenPageTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      export PATH="${pkgs.git}/bin:$PATH"
      if [ ! -d "${config.home.homeDirectory}/.qwen/extensions/page-tools" ]; then
        ${lib.getExe pkgs.qwen-code} extensions install \
          ${cfg.pageToolsMarketplace}:page-tools --auto-update --consent 2>&1 || true
      fi
    '';
  };
}
