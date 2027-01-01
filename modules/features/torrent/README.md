# torrent capsule

The torrent stack's Nix side, staged in-tree for the nix-torrent lego (lego-flakes Phase 2).

| File | Role |
|---|---|
| `server.nix` | `services.torrent.server` (the server role): qbittorrent-nox and Prowlarr on 127.0.0.1 behind the egress `torrent` lane, the library apps, the hourly policy agent |
| `client.nix` | `services.torrent.client` (the client role): the torrent-ops plugin's PATH wrapper and its schema-seeded `config.json` |
| `packages/` | the policy renderer, the stack check, the library setup, the leak proof and the wrapper, each with its tests |
| `flake-module.nix` | registration: the capsule list and the two RAW-seam modules |

Glue lives outside:
- `modules/home/torrent.nix` sets the plugin tree and the ping key's Keychain handle.
- `modules/home/torrent-shim.nix` keeps the retired option name (`docs/retire/phase-2.toml`) working,
  with one warning, until 2027-01-31.

Two switches, one per role:
- `services.torrent.server.enable`: the daemons, the policy agent and the leak proof.
- `services.torrent.client.enable`: the CLI, its seeded config and the plugin registration. It reads
  the server role's read-only ports.

Glue also passes the egress lane in as `services.torrent.server.lane` and owns the roster's
confinement assertion, so the capsule never names the egress lego.
`checks.<system>.torrent-off-switch` proves that both off contribute nothing, and that the client
alone gives only the CLI, its config and the plugin.
