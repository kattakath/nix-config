# `host-census` — fails when an item a phase retired (docs/retire/*.toml) is still live on
# this host: a launchd label, an installed or enabled Claude plugin, a `~/` path.
# Read-only (fleet-doctor E25). The repo-side kinds stay with residue-gate. Self-test:
# checks.<system>.host-census-test. Stdlib Python; nothing off the shelf reads our retire schema.
{
  writers,
}:
writers.writePython3Bin "host-census"
  {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  }
  (builtins.readFile ./host-census.py)
