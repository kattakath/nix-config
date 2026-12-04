# Unprovisioned aarch64-linux DEV VM — materialised ONLY as the `build-vm` variant
# behind `nix run .#nixos`: SSH, and an XFCE desktop over RDP (Windows App on the Mac), on
# Mac-loopback ports (`virtualisation.forwardPorts` below). There is no installed nixos, no disk
# layout to provision, no builder VM and no self-hosted runner — CI is GitHub-hosted and
# local aarch64-linux builds use the Mac's nix.linux-builder (modules/darwin/nix.nix). Distinct from `raspberry`, which targets real
# Raspberry Pi 4 hardware via nixos-hardware's raspberry-pi/4.
#
# DISPOSABLE, NOT EPHEMERAL — only the Nix STORE is rebuilt per boot
# (useNixStoreImage, below); the ROOT filesystem is a `nixos.qcow2` that
# qemu-vm.nix creates only if ABSENT and otherwise reuses, so /home and anything
# signed in there survives until the image is deleted. `nix run .#nixos` pins
# that image to an XDG state dir (the wrapper in modules/parts/packages.nix); a
# hand-run `./result/bin/run-nixos-vm` instead resolves `./nixos.qcow2` against
# the CALLER'S working directory, which is how one command grows a second VM.
#
#   nix run .#nixos                       # builds config.system.build.vm then boots it
#   nixos-rebuild build-vm --flake .#nixos    # equivalent; ./result/bin/run-nixos-vm
#
# The runner's QEMU is macOS-native (host.pkgs = aarch64-darwin, set below from compose.nix's darwinPkgs);
# the aarch64-linux guest closure builds on the native Linux builder or is
# substituted from Cachix.
#
# THE DESKTOP IS RDP: XFCE under xrdp, in the vmVariant below (story: docs/map/hosts.md).
# Args hold only what THIS level uses — `nix fmt` runs `deadnix --edit`, which prunes the
# rest — so take `pkgs`/`lib` in the inner vmVariant function, not here.
{
  darwinPkgs,
  loginName,
  ...
}:
{
  # ONE `virtualisation.vmVariant` definition in this file, always: it is a module
  # FUNCTION, so a dotted `virtualisation.vmVariant.x = …;` beside it is an
  # "attribute already defined" error at parse time, not a module merge.

  networking.hostName = "nixos";

  # The base (non-vmVariant) config is kept a valid, bootable NixOS system so its
  # toplevel evaluates (CI) and `build.vm` has a coherent substrate — the build-vm
  # variant supplies the actual root qcow2 at run time (overriding fileSystems).
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  # VirtIO initrd modules — the root disk device class in QEMU.
  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "ahci"
    "sd_mod"
  ];
  # The initrd `terminfo/l/linux` fix for the Mac's case-insensitive store lives
  # in modules/nixos/core.nix.

  # Serial console — a getty on ttyAMA0 (harmless; the base config exists only as
  # the build-vm eval substrate, so it never actually serves a login).
  systemd.services."serial-getty@ttyAMA0".enable = true;

  # Root filesystem: a PLACEHOLDER that only satisfies NixOS's "you must define a
  # root fileSystem" eval requirement for the base toplevel. There is no on-disk
  # layout anymore (disko was dropped with the installed nixos); the build-vm
  # variant overrides fileSystems via mkVMOverride (qemu-vm.nix) to boot the
  # persistent nixos.qcow2 instead.
  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };

  # ---- Headless `build-vm` variant ------------------------------------------
  # Everything under virtualisation.vmVariant applies ONLY when building the VM
  # runner (`nix run .#nixos` / `nixos-rebuild build-vm`), never to the base
  # toplevel. host.pkgs (the QEMU that RUNS the script) is set to aarch64-darwin below
  # (compose.nix's darwinPkgs) so the runner is macOS-native.
  # A module FUNCTION, for `lib` (the outer args no longer take it — see the ARGS
  # note above). `virtualisation.vmVariant`'s type comes from `extendModules`
  # (nixpkgs virtualisation/build-vm.nix), so a definition may be a function.
  virtualisation.vmVariant =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      # ---- BREAK-GLASS CONSOLE ----------------------------------------------
      # SSH over the loopback forward (below) is the only other route in — and this account
      # has NO PASSWORD, so a getty login prompt is unanswerable. If
      # sshd ever fails to start there would be no recovery short of killing
      # QEMU, which is a power-pull for a durable qcow2.
      # `services.getty.autologinUser` (nixos/modules/services/ttys/getty.nix:62,
      # `nullOr str`) drops straight to a shell on the console instead.
      # `loginName` comes from identityArgs — never a literal.
      services.getty.autologinUser = loginName;

      virtualisation = {
        # The runner runs ON the aarch64-darwin Mac, so its QEMU must be
        # macOS-native: host.pkgs is the pkgs whose qemu the generated
        # run-nixos-vm executes. `darwinPkgs` arrives through mkNixos
        # specialArgs (modules/parts/compose.nix) and is only forced by the
        # `system.build.vm` path, so the aarch64-linux toplevel eval never
        # pulls in darwin pkgs.
        host.pkgs = darwinPkgs;

        graphics = true; # open a QEMU display window instead of serial-only
        cores = 4;
        memorySize = 4096; # MiB of guest RAM
        # MiB ceiling for the ROOT filesystem (/home, /var). Sized generously ONCE: raising
        # it later cannot resize an existing qcow2, and deleting the image discards the
        # state. Near-free: a qcow2 is lazily allocated (6.9 MiB on disk at 24576).
        diskSize = 24576;
        # THE GUEST CARRIES ITS OWN STORE IMAGE: the configuration this VM is measured
        # booting with. Host shares DO work here (9p, measured), so never claim they are
        # impossible; a 9p host /nix/store is simply untried. Cost: `nix run .#nixos`
        # builds (or substitutes) more. This store image is the ONLY per-boot filesystem.
        useNixStoreImage = true;

        # ---- WRITABLE STORE. WITHOUT THIS, NIX IS ENTIRELY BROKEN IN THE GUEST --
        # NOT an optimisation and not a preference — the line above silently
        # turned nix off, through TWO layers of inherited defaults that nobody
        # chose:
        #   `writableStore`      default = cfg.mountHostNixStore   (qemu-vm.nix)
        #   `mountHostNixStore`  default = !useNixStoreImage && !useBootLoader
        # So `useNixStoreImage = true` drags writableStore to FALSE by inheritance.
        # Then /nix/store is a read-only erofs bind and the nix-daemon dies on its first
        # write ("/nix/store/.links": Read-only file system). With it true the stanza
        # switches to an overlay whose upper layer is a tmpfs, so the store stays
        # per-boot fresh. This exact pair is upstream's own FAILING test node
        # (nixos/tests/qemu-vm-store.nix `imageReadOnly`): never "simplify" this line away.
        # Symptom when wrong (measured 2026-10-06): home-manager fails every boot, so zsh
        # finds no startup files and shows zsh-newuser-install.
        # RULED OUT, so nobody retries them:
        #   * `useNixStoreImage = false` + a 9p host store — loses the fresh-store
        #     design AND exposes every store path to the macOS case-insensitive
        #     `~nix~case~hack~` collision class, not just the one terminfo entry
        #     already worked around in modules/nixos/core.nix.
        #   * skipping nix during HM activation — home-manager's `activate` calls
        #     `nix-store --realise` and `nix-env --profile --set` unconditionally,
        #     so this is impossible without forking home-manager.
        writableStore = true;

        # NO SHARES AT ALL, and `lib.mkForce` is what keeps it that way: without
        # it upstream's own two defaults come back — `xchg` (/tmp/xchg) and
        # `shared` (/tmp/shared), the NixOS TEST driver's conveniences for passing
        # files between a test script and its guest (qemu-vm.nix's own
        # `virtualisation.sharedDirectories` definition). This
        # VM is booted by hand from a QEMU window, runs no test script, and has
        # nothing to exchange.
        sharedDirectories = lib.mkForce { };

        # RAW QEMU ARGS ARE CORRECT HERE — `virtualisation.qemu.options` is
        # nixpkgs' own escape hatch (types.listOf types.str, additive).
        #
        # ---- USB PASSTHROUGH: NOT AVAILABLE — decided 2026-10-06, do not re-attempt
        # NO `qemu.options` LINE FIXES THIS: `usb-host` is compiled in, but libusb on
        # macOS needs an Apple CAPTURE ENTITLEMENT to detach the class drivers that claim
        # everything worth forwarding; `u2f-passthru` is absent from this build (measured);
        # USB/IP has no macOS server (usbipd-mac's entitlement was denied); VirtualHere's
        # macOS server excludes HID, so a YubiKey fails. Only leaving QEMU works
        # (Parallels, or UTM), which loses `nix run .#nixos`.
        # OPERATOR'S DECISION 2026-10-06: keep nixos as it is, accept no USB.
        # (GPG and SSH specifically need no passthrough.)
        # THE GPU DEVICE IS LOAD-BEARING HEADLESS.
        # `graphics = true` does NOT add a framebuffer — measured in the pinned
        # qemu-vm.nix, which only withholds `-nographic` and reorders the
        # kernel `console=` list (`qemu.consoles`). aarch64 `virt` has no built-in VGA, so
        # without this device the Cocoa window would open BLANK and the
        # break-glass console above would be invisible.
        qemu.options = [ "-device virtio-gpu-pci" ];
        # NOTE: no explicit `-display` flag — QEMU on macOS defaults to a native
        # Cocoa window. On a Linux host you'd add `-display gtk` here instead.
      };

      # NO WireGuard here, on purpose (added and dropped 2026-10-06): the Mac's
      # no-`wg` posture (hosts/macos.nix, beside masApps.WireGuard) is not a reason to move it into this VM.

      # ---- SSH from the Mac: 127.0.0.1:<host.port> -> guest 22 -----------------
      # `ssh -p <host.port> ismail@localhost` from the Mac (host.port: forwardPorts below). The operator's key is already
      # in the guest (modules/parts/hosts.nix passes operatorSshKey to nixos) and
      # auth stays KEY-ONLY: modules/nixos/core.nix sets PasswordAuthentication
      # and KbdInteractiveAuthentication false and PermitRootLogin "no", and
      # nothing here relaxes any of them.
      #
      # ALL THREE CHANGES ARE REQUIRED TOGETHER. Each one alone is inert:
      #   1. The forward alone fails on the BIND. QEMU's SLiRP delivers a
      #      hostfwd to the guest's NIC address (10.0.2.15 under user-mode
      #      networking), and core.nix binds sshd to 127.0.0.1 + ::1 only — an
      #      sshd on loopback never sees a packet addressed to the NIC.
      #   2. The widened bind alone fails on the FIREWALL. core.nix sets
      #      `openssh.openFirewall = false` and the base firewall opens no TCP
      #      port globally, so a correctly-bound sshd still gets the SYN dropped.
      #   3. The open port alone forwards nothing — there is no listener on the
      #      Mac without the hostfwd.
      #
      # WHY HERE AND NOT IN core.nix: its loopback default protects the BASE toplevel
      # and every `lib.mkNixos` consumer; vmVariant reaches only `system.build.vm`.
      #
      # EXPOSURE IS THE MAC'S LOOPBACK ONLY: `host.address = "127.0.0.1"` goes verbatim
      # into the hostfwd arg. Its `""` default would bind EVERY Mac interface.
      #
      # Deleting the qcow2 regenerates the guest host key: `ssh-keygen -R
      # "[localhost]:<host.port>"` clears the REMOTE HOST IDENTIFICATION warning.
      #
      # upstream option virtualisation.forwardPorts exists -> using it
      # (qemu-vm.nix, with `host.address`). No hand-rolled -netdev/hostfwd.
      virtualisation.forwardPorts = [
        {
          from = "host";
          proto = "tcp";
          host = {
            address = "127.0.0.1";
            port = 2222;
          };
          guest.port = 22;
        }
        # RDP from the Mac: 127.0.0.1:<host.port> -> guest 3389 (xrdp, below). The same
        # loopback-only exposure as SSH above; a high port, not 3389, so it never
        # collides with an RDP server on the Mac itself.
        {
          from = "host";
          proto = "tcp";
          host = {
            address = "127.0.0.1";
            port = 13389;
          };
          guest.port = 3389;
        }
      ];

      # ---- DESKTOP over RDP (2026-11-27, retires the UTM `nixos` VM) ----------
      # XFCE on Xorg under xrdp, reached from macOS with Microsoft's Windows App
      # at localhost on the RDP forward above. upstream option services.xrdp exists → using it
      # (pinned nixpkgs nixos/modules/services/networking/xrdp.nix): it renders
      # xrdp.ini and sesman.ini, runs xorgxrdp sessions and declares the
      # `xrdp-sesman` PAM service. No display manager: xrdp-sesman starts each
      # session itself. `openFirewall` opens 3389 in the guest; the guest's only
      # NIC is SLiRP, so the hostfwd above is the only way in. xrdp draws in software.
      services.xserver = {
        enable = true;
        desktopManager.xfce = {
          enable = true;
          # A lock screen this passwordless account could never unlock.
          enableScreensaver = false;
        };
        displayManager.lightdm.enable = false;
      };

      # ---- THE CREDENTIAL-PROMPT CLASS ----------------------------------------
      # The account has NO PASSWORD, so any component that asks for one is a dead
      # end. Three known instances come with XFCE:
      #   1. polkit (polkit_gnome, which XFCE installs): privileged desktop actions.
      #      An xrdp session is REMOTE to logind, so even power-off needs admin
      #      auth. Fix: a rule returning YES for wheel, which mirrors
      #      `security.sudo.wheelNeedsPassword = false` in core.nix. upstream
      #      option security.polkit.extraConfig exists → using it; adminIdentities
      #      is the wrong axis (who is admin, not whether they authenticate). It
      #      lives here, in the VM variant, so no other host inherits it.
      #   2. xfce4-screensaver: turned off above.
      #   3. gnome-keyring: XFCE enables it (mkDefault true, xfce.nix), and the
      #      first Secret Service consumer asks to "Choose password for new keyring".
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (subject.isInGroup("wheel")) { return polkit.Result.YES; }
        });
      '';
      services.gnome.gnome-keyring.enable = false;
      services.xrdp = {
        enable = true;
        defaultWindowManager = "xfce4-session";
        openFirewall = true;
      };

      # NO PASSWORD, LOOPBACK ONLY (operator's decision, 2026-11-27). xrdp logs in
      # through PAM with a password, and this account has none (keys-only fleet;
      # no password may live in this public repo, hashed or not). The module's
      # own `allowNullPassword` helps only an EMPTY password field, and a NixOS
      # account with no password set is LOCKED ("!"), so it is not enough. This
      # rule, ahead of pam_unix, admits the operator account alone, and only for
      # the `xrdp-sesman` service: console, sudo and every other PAM service are
      # untouched. The trust boundary is the Mac's loopback, where the forward
      # above binds — the same as the console autologin above.
      security.pam.services.xrdp-sesman.rules.auth.operator-loopback = {
        order = config.security.pam.services.xrdp-sesman.rules.auth.unix.order - 10;
        control = "sufficient";
        modulePath = "${pkgs.pam}/lib/security/pam_succeed_if.so";
        args = [
          "user"
          "="
          loginName
        ];
      };

      # mkForce on BOTH, because core.nix ASSIGNS both (not mkDefault). `openFirewall`
      # over a hand-added allowedTCPPorts: sshd derives the port from `cfg.ports`.
      # IPv4 wildcard ONLY: QEMU's SLiRP forwards IPv4 exclusively (qemu-vm.nix
      # forwardPorts), so a v6 bind would wait for nothing. `port` is omitted on purpose —
      # see core.nix's `listenAddresses` comment for the `ListenAddress ::1:22`
      # parse trap that costs.
      services.openssh.listenAddresses = lib.mkForce [
        { addr = "0.0.0.0"; }
      ];
      services.openssh.openFirewall = lib.mkForce true;
    };
}
