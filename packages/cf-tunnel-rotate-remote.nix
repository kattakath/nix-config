# The Pi half of cf-tunnel-rotate, ONE build for its two consumers: the Mac tool streams its
# text over SSH (packages/cf-tunnel-rotate.nix), and hosts/raspberry.nix runs it as the
# boot-time `cf-tunnel-rotate-pending` unit. The SSH-ingress helper is prepended because the
# streamed text cannot source anything.
{ writeShellApplication }:
writeShellApplication {
  name = "cf-tunnel-rotate-remote";
  text =
    builtins.readFile ./raspberry-ssh-ingress.bash + builtins.readFile ./cf-tunnel-rotate-remote.bash;
}
