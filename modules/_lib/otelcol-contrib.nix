# The ONE otelcol-contrib the fleet runs: the Mac's collector (modules/home/claude-otel.nix)
# and the check that feeds it the li run fixtures (`li-runs-allowlist`, modules/parts/checks.nix)
# both take it from here, so the test keeps exercising the binary that ships.
#
# Stock nixpkgs, NO override: an override changes the drvPath, so cache.nixos.org's binary
# never matches and every cold CI leg compiles it from source (~15 min measured in merge-queue
# run 48409813253, past the queue's 15-min check timeout). The former Go 1.26 pin (for 0.155.0's
# swiss dependency under Go 1.27) was dropped at 0.166.0, which Hydra builds on default Go.
pkgs: pkgs.opentelemetry-collector-releases.otelcol-contrib
