# Names DERIVED from an identity — one spelling each, so every site that needs one computes
# it the same way from its own inputs (the fleet identity in the engine, the per-host idArgs
# in home-manager, which mkDarwin lets a host override).
#
# NOT auto-imported — `modules/_lib/` is excluded from import-tree by convention
# (see ./nix-ld-libraries.nix). Consumers `import` it explicitly.
{
  # The Workspace account: how Google mints it from the POSIX login and the domain.
  googleAccount = { loginName, domainName }: "${loginName}@${domainName}";

  # The Pi's OLD SSH ingress hostname, an alias (tunnel ingress, DNS record, Access
  # destination, the Mac's ssh block) until rename step 10 retires it.
  nixpiSshHostname = domainName: "nixpi.${domainName}";
  # The host's name after the nixpi → raspberry rename (2026-12), primary since step 8:
  # the tunnel's public hostname, the deploy-rs target and the ~/.ssh/config block.
  raspberrySshHostname = domainName: "raspberry.${domainName}";
}
