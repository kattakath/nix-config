# The roster's module checks: the wiring of a configured roster, the kill-switch (an
# unconfigured module contributes nothing), and the admission MUTATION tests — each case
# starts from one valid base roster, breaks one thing, and must fail with ITS assertion
# (or with a type error, for the cases the option types reject).
#
# `darwinStubs` is the option half of the capsule boundary (ADR-002 §2), as in tart-vms'
# checks: an evalModules against a stub of the nix-darwin, agenix and home-manager surface
# the module writes to, so it cannot pass by leaning on something it did not name.
# `/Users/tester` is the fixture home, exempted in ast-grep/rules/nix-hardcoded-home-path.yml.
{
  lib,
  pkgs,
  # ../module.nix, passed down (a capsule leaf may not reach up with `..`).
  module,
}:
let
  darwinStubs = {
    options = {
      assertions = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [ ];
      };
      system.primaryUser = lib.mkOption {
        type = lib.types.str;
        default = "tester";
      };
      system.primaryUserHome = lib.mkOption {
        type = lib.types.str;
        default = "/Users/tester";
      };
      system.requiresPrimaryUser = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      home-manager.users = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
      age.secretsDir = lib.mkOption {
        type = lib.types.str;
        default = "/run/agenix";
      };
      age.secrets = lib.mkOption {
        default = { };
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }:
            {
              options = {
                file = lib.mkOption { type = lib.types.anything; };
                owner = lib.mkOption { type = lib.types.str; };
                mode = lib.mkOption { type = lib.types.str; };
                path = lib.mkOption {
                  type = lib.types.str;
                  default = "/run/agenix/${name}";
                };
              };
            }
          )
        );
      };
    };
  };

  # The valid base: two always-on scrape lanes on distinct servers, one on-demand mail lane,
  # WireGuard.app as an external role. AO 2, EXT 1, reserve 2, headroom 1 → 6 of 10; S_od 4.
  base = {
    enable = true;
    dns = [ "10.64.0.1" ];
    servers = [
      "s1"
      "s2"
      "s3"
    ];
    endpointsFile = "/fixture/wg-endpoints.age";
    roles = {
      scrape.ageFile = "/fixture/wg-scrape.age";
      mail.ageFile = "/fixture/wg-mail.age";
      desktop.external = "wgApp";
    };
    consumers = {
      scrape-a = {
        role = "scrape";
        server = "s1";
        listener = {
          kind = "http";
          port = 18001;
        };
      };
      scrape-b = {
        role = "scrape";
        server = "s2";
        listener = {
          kind = "http";
          port = 18002;
        };
      };
      mail = {
        role = "mail";
        server = "s1";
        mode = "on-demand";
        listener = {
          kind = "socks5";
          port = 18003;
        };
      };
    };
  };

  evalWith =
    roster:
    lib.evalModules {
      modules = [
        module
        darwinStubs
        {
          _module.args.pkgs = pkgs;
          services.egress.server = roster;
        }
      ];
    };

  # The forcing expression for type errors: every option value a type checks.
  forced =
    eval:
    let
      c = eval.config.services.egress.server;
    in
    builtins.deepSeq [
      c.dns
      c.servers
      c.roles
      c.consumers
      c.account
    ] true;

  failing = eval: map (a: a.message) (lib.filter (a: !a.assertion) eval.config.assertions);

  # "pass", "type-error", or the sorted assertion ids that fail ("A1 A6").
  outcome =
    roster:
    let
      eval = evalWith roster;
      t = builtins.tryEval (forced eval);
      ids = lib.unique (
        map (m: builtins.head (builtins.match "wg-egress ([A-Za-z0-9]+):.*" m)) (failing eval)
      );
    in
    if !(t.success && t.value) then
      "type-error"
    else if ids == [ ] then
      "pass"
    else
      lib.concatStringsSep " " (lib.sort lib.lessThan ids);

  withConsumer =
    name: c:
    base
    // {
      consumers = base.consumers // {
        ${name} = c;
      };
    };
  setConsumer =
    name: f:
    base
    // {
      consumers = base.consumers // {
        ${name} = f base.consumers.${name};
      };
    };
  account = a: base // { account = a; };
  noOnDemand = base // {
    consumers = removeAttrs base.consumers [ "mail" ];
  };

  cases = {
    base = {
      roster = base;
      expect = "pass";
    };
    # A1 and the EXT formula, pinned at budget and at budget + 1.
    at-budget = {
      roster = noOnDemand // {
        account.reserve = 6;
      };
      expect = "pass";
    };
    over-budget = {
      roster = noOnDemand // {
        account.reserve = 7;
      };
      expect = "A1";
    };
    no-lease-slot = {
      roster = account { reserve = 6; };
      expect = "A1";
    };
    # EXT = (wgApp ? 1 : 0) + devices beyond reserve. Two devices sit inside reserve 2
    # (EXT 1: 2 + 1 + 2 + 1 = 6); a third counts (EXT 2: 7), pinned at 7 and at 6.
    devices-within-reserve = {
      roster = noOnDemand // {
        account.maxSessions = 6;
        roles = base.roles // {
          phone.external = "device";
          tablet.external = "device";
        };
      };
      expect = "pass";
    };
    device-beyond-reserve-at-budget = {
      roster = noOnDemand // {
        account.maxSessions = 7;
        roles = base.roles // {
          phone.external = "device";
          tablet.external = "device";
          watch.external = "device";
        };
      };
      expect = "pass";
    };
    device-beyond-reserve-over-budget = {
      roster = noOnDemand // {
        account.maxSessions = 6;
        roles = base.roles // {
          phone.external = "device";
          tablet.external = "device";
          watch.external = "device";
        };
      };
      expect = "A1";
    };
    # A2
    over-key-cap = {
      roster = account { maxKeys = 2; };
      expect = "A2";
    };
    at-key-cap = {
      roster = account { maxKeys = 3; };
      expect = "pass";
    };
    # A3
    duplicate-port = {
      roster = setConsumer "scrape-b" (
        c:
        c
        // {
          listener = c.listener // {
            port = 18001;
          };
        }
      );
      expect = "A3";
    };
    # Type errors.
    empty-dns = {
      roster = base // {
        dns = [ ];
      };
      expect = "type-error";
    };
    city-shaped-label = {
      roster = base // {
        servers = [
          "s1"
          "s2"
          "zzz"
        ];
      };
      expect = "type-error";
    };
    external-role-with-consumer = {
      roster = setConsumer "scrape-b" (c: c // { role = "desktop"; });
      expect = "type-error";
    };
    unknown-server = {
      roster = setConsumer "scrape-b" (c: c // { server = "s9"; });
      expect = "type-error";
    };
    # A4
    socks-target-on-http = {
      roster = setConsumer "scrape-b" (
        c:
        c
        // {
          listener = c.listener // {
            socksTarget = true;
          };
        }
      );
      expect = "A4";
    };
    tcp-forward-without-target = {
      roster = setConsumer "scrape-b" (
        c:
        c
        // {
          listener = c.listener // {
            kind = "tcp-forward";
          };
        }
      );
      expect = "A4";
    };
    tcp-forward-socks-target = {
      roster = setConsumer "scrape-b" (
        c:
        c
        // {
          listener = c.listener // {
            kind = "tcp-forward";
            socksTarget = true;
          };
        }
      );
      expect = "pass";
    };
    # A5
    key-role-without-file = {
      roster = base // {
        roles = base.roles // {
          spare = { };
        };
      };
      expect = "A5";
    };
    external-role-with-file = {
      roster = base // {
        roles = base.roles // {
          desktop = {
            external = "wgApp";
            ageFile = "/fixture/wg-desktop.age";
          };
        };
      };
      expect = "A5";
    };
    # Names.
    place-or-shape-name = {
      roster = withConsumer "Scrape_C" (
        base.consumers.scrape-b
        // {
          listener.port = 18009;
          listener.kind = "http";
          server = "s3";
        }
      );
      expect = "names";
    };
    # A6 and A7 under strict mode, and both pass with pairSharing = true.
    shared-pair-always-on = {
      roster = setConsumer "scrape-b" (c: c // { server = "s1"; });
      expect = "A6";
    };
    shared-pair-always-on-sharing = {
      roster = setConsumer "scrape-b" (c: c // { server = "s1"; }) // {
        pairSharing = true;
      };
      expect = "pass";
    };
    on-demand-on-always-on-pair = {
      roster = withConsumer "scrape-c" {
        role = "scrape";
        server = "s1";
        mode = "on-demand";
        listener = {
          kind = "http";
          port = 18004;
        };
      };
      expect = "A7";
    };
    on-demand-on-always-on-pair-sharing = {
      roster =
        withConsumer "scrape-c" {
          role = "scrape";
          server = "s1";
          mode = "on-demand";
          listener = {
            kind = "http";
            port = 18004;
          };
        }
        // {
          pairSharing = true;
        };
      expect = "pass";
    };
  };

  results = lib.mapAttrsToList (name: c: "${name}|${c.expect}|${outcome c.roster}") cases;

  # The self-hosted WireGuard stub (adapters/wireguard.nix): one peer, no account caps.
  # One always-on lane and one on-demand lane on the one label; WireGuard.app stays an
  # external role (no budget to count it against).
  wgBase = {
    enable = true;
    adapter = "wireguard";
    dns = [ "10.64.0.1" ];
    servers = [ "s1" ];
    endpointsFile = "/fixture/wg-endpoints.age";
    roles = {
      scrape.ageFile = "/fixture/wg-scrape.age";
      mail.ageFile = "/fixture/wg-mail.age";
      desktop.external = "wgApp";
    };
    consumers = {
      scrape-a = base.consumers.scrape-a;
      inherit (base.consumers) mail;
    };
  };
  wgCases = {
    wg-valid = {
      roster = wgBase;
      expect = "pass";
    };
    # The caps are the PrivateVPN adapter's; under wireguard `account` declares nothing.
    wg-account-rejected = {
      roster = wgBase // {
        account.maxSessions = 5;
      };
      expect = "type-error";
    };
    wg-two-peers = {
      roster = wgBase // {
        servers = [
          "s1"
          "s2"
        ];
      };
      expect = "WG1";
    };
  };
  wgResults = lib.mapAttrsToList (name: c: "${name}|${c.expect}|${outcome c.roster}") wgCases;
  wgOut = (evalWith wgBase).config;
  wgAgents = (wgOut.home-manager.users.tester or { }).launchd.agents or { };

  # Confinement: darwin's egress offers `proxy` only, so a consumer that requires `netns`
  # fails admission with the fix-it message, and the default (`proxy`) passes.
  netnsRoster = setConsumer "mail" (c: c // { confinement = "netns"; });
  netnsMessages = failing (evalWith netnsRoster);
  confinementResults = [
    "default-proxy|pass|${outcome base}"
    "requires-netns|confinement|${outcome netnsRoster}"
  ];

  # The shared harness for a list of `name|expect|got` lines.
  tableCheck =
    name: lines: extra:
    pkgs.runCommand name
      (
        {
          results = lib.concatStringsSep "\n" lines;
        }
        // extra.env
      )
      ''
        fail() { echo "$*" >&2; exit 1; }
        bad=0
        while IFS='|' read -r name expect got; do
          if [ "$expect" = "$got" ]; then
            echo "ok   $name: $got"
          else
            echo "FAIL $name: expected $expect, got $got" >&2
            bad=1
          fi
        done <<< "$results"
        [ "$bad" = 0 ] || exit 1
        ${extra.script}
        touch "$out"
      '';

  configured = evalWith base;
  cfgOut = configured.config;
  agents = (cfgOut.home-manager.users.tester or { }).launchd.agents or { };
  absent = {
    enable = false;
    waitForNixStore = true;
    launcher.name = "<absent>";
    restartTriggers = [ ];
    config = {
      ProgramArguments = [
        "/nonexistent"
        "<absent>"
      ];
      KeepAlive.PathState = { };
      StandardOutPath = "<absent>";
    };
  };
  unit = agents.wireproxy-scrape-a or absent;
in
{
  admission =
    pkgs.runCommand "wg-egress-admission"
      {
        results = lib.concatStringsSep "\n" results;
        passAsJSON = false;
      }
      ''
        bad=0
        while IFS='|' read -r name expect got; do
          if [ "$expect" = "$got" ]; then
            echo "ok   $name: $got"
          else
            echo "FAIL $name: expected $expect, got $got" >&2
            bad=1
          fi
        done <<< "$results"
        [ "$bad" = 0 ] || exit 1
        touch "$out"
      '';

  module =
    pkgs.runCommand "wg-egress-module"
      {
        agentNames = lib.concatStringsSep " " (lib.sort lib.lessThan (lib.attrNames agents));
        enabled = if unit.enable then "1" else "0";
        waits = if unit.waitForNixStore then "1" else "0";
        launcherName = unit.launcher.name;
        arg0 = builtins.head unit.config.ProgramArguments;
        arg1 = builtins.elemAt unit.config.ProgramArguments 1;
        pathState = lib.concatStringsSep " " (lib.attrNames unit.config.KeepAlive.PathState);
        triggers = lib.concatStringsSep " " (map toString unit.restartTriggers);
        logPath = unit.config.StandardOutPath;
        secrets = lib.concatStringsSep " " (lib.attrNames cfgOut.age.secrets);
        scrapeOwner = cfgOut.age.secrets.wg-scrape.owner;
        scrapeMode = cfgOut.age.secrets.wg-scrape.mode;
        sOd = toString cfgOut.services.egress.server.derived.S_od;
        activation = (cfgOut.home-manager.users.tester.home.activation.wgEgressDirs or { data = ""; }).data;
        assertionsOk = if lib.all (a: a.assertion) cfgOut.assertions then "1" else "0";
        homePackages = map toString (cfgOut.home-manager.users.tester.home.packages or [ ]);
      }
      ''
        fail() { echo "$*" >&2; exit 1; }
        [ "$assertionsOk" = 1 ] || fail "the valid base roster fails its own assertions"
        # Only always-on consumers get an agent; on-demand ones run under wg-lease.
        [ "$agentNames" = "wireproxy-scrape-a wireproxy-scrape-b" ] || fail "agents: $agentNames"
        [ "$enabled" = 1 ] || fail "agent not enabled: home-manager renders no plist"
        [ "$waits" = 0 ] || fail "waitForNixStore left on: arg0 would be Apple's /bin/sh"
        [ "$launcherName" = nix-wireproxy-scrape-a ] || fail "launcher name: $launcherName"
        [ "$(basename "$arg0")" = wg-egress-run ] || fail "inner script: $arg0"
        [ "$arg1" = scrape-a ] || fail "consumer argument: $arg1"
        test -x "$arg0" || fail "launcher not built"
        # The PathState gate covers both decrypted files.
        [ "$pathState" = "/run/agenix/wg-endpoints /run/agenix/wg-scrape" ] || fail "PathState: $pathState"
        # restartTriggers carry the ciphertexts, so a re-keyed .age restarts the agent.
        case " $triggers " in *" /fixture/wg-scrape.age "*) : ;; *) fail "restartTriggers lack the role .age: $triggers" ;; esac
        case " $triggers " in *" /fixture/wg-endpoints.age "*) : ;; *) fail "restartTriggers lack wg-endpoints.age: $triggers" ;; esac
        [ "$logPath" = /Users/tester/Library/Logs/wg-egress/scrape-a.log ] || fail "log path: $logPath"
        # One secret per KEY role plus the endpoints map; the external role has none.
        [ "$secrets" = "wg-endpoints wg-mail wg-scrape" ] || fail "age.secrets: $secrets"
        [ "$scrapeOwner" = tester ] && [ "$scrapeMode" = 0400 ] || fail "secret owner/mode"
        [ "$sOd" = 4 ] || fail "S_od: $sOd"
        case "$activation" in *Library/Logs/wg-egress*Library/Caches/wg-egress*) : ;; *) fail "activation lacks the 0700 dirs" ;; esac
        # The launcher's case arms name every consumer, the on-demand one included.
        for n in scrape-a scrape-b mail; do
          grep -q "^ *$n)" "$arg0" || fail "launcher has no arm for $n"
        done
        # wg-lease is on PATH, built from the same S_od and the same launcher.
        lease=""
        for p in $homePackages; do [ -x "$p/bin/wg-lease" ] && lease="$p/bin/wg-lease"; done
        [ -n "$lease" ] || fail "wg-lease not in home.packages"
        grep -qx ' *slots=4' "$lease" || fail "wg-lease slot count is not S_od 4"
        grep -qF "launcher=$(dirname "$arg0")/wg-egress-run" "$lease" || fail "wg-lease runs another launcher"
        grep -q "^ *mail)" "$lease" || fail "wg-lease has no arm for mail"
        touch "$out"
      '';

  # THE KILL-SWITCH: the module sits in mkDarwin's base list, so unconfigured it must
  # contribute nothing to any composition.
  inert =
    let
      cfg =
        (lib.evalModules {
          modules = [
            module
            darwinStubs
            { _module.args.pkgs = pkgs; }
          ];
        }).config;
    in
    pkgs.runCommand "wg-egress-inert"
      {
        homeUsers = toString (lib.length (lib.attrNames cfg.home-manager.users));
        secrets = toString (lib.length (lib.attrNames cfg.age.secrets));
        primaryUser = toString (lib.length cfg.system.requiresPrimaryUser);
        assertions = toString (lib.length cfg.assertions);
      }
      ''
        fail() { echo "$*" >&2; exit 1; }
        [ "$homeUsers" = 0 ] || fail "unconfigured wg-egress declared $homeUsers home-manager user(s)"
        [ "$secrets" = 0 ] || fail "unconfigured wg-egress declared $secrets age secret(s)"
        [ "$primaryUser" = 0 ] || fail "unconfigured wg-egress requires a primary user"
        [ "$assertions" = 0 ] || fail "unconfigured wg-egress added $assertions assertion(s)"
        touch "$out"
      '';

  # The stub adapter evaluates, builds its lane, sizes the lease from its on-demand lanes,
  # and rejects the PrivateVPN-only caps.
  adapterWireguard = tableCheck "wg-egress-adapter-wireguard" wgResults {
    env = {
      unit = toString (wgAgents ? wireproxy-scrape-a);
      sOd = toString wgOut.services.egress.server.derived.S_od;
    };
    script = ''
      [ "$unit" = 1 ] || fail "wireguard adapter built no wireproxy-scrape-a agent"
      [ "$sOd" = 1 ] || fail "wireguard S_od: $sOd (one on-demand lane)"
    '';
  };

  confinementMatch = tableCheck "wg-egress-confinement-match" confinementResults {
    env = {
      offers = toString cfgOut.services.egress.server.offers.confinement;
      messages = lib.concatStringsSep "\n" netnsMessages;
    };
    script = ''
      [ "$offers" = proxy ] || fail "darwin offers: $offers"
      case "$messages" in *'confinement = "proxy"'*) : ;; *) fail "no fix-it in: $messages" ;; esac
    '';
  };
}
