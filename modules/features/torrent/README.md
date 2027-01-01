# torrent capsule

The torrent stack's Nix side, staged in-tree for the nix-torrent lego (lego-flakes Phase 2).

| File | Role |
|---|---|
| `server.nix` | `services.torrent.server`: qbittorrent-nox and Prowlarr on 127.0.0.1 behind the egress `torrent` lane, the library apps, the hourly policy agent |
| `client.nix` | the torrent-ops plugin's PATH wrapper and its schema-seeded `config.json` |
| `packages/` | the policy renderer, the stack check, the library setup, the leak proof and the wrapper, each with its tests |
| `flake-module.nix` | registration: the capsule list and the two RAW-seam modules |

Glue lives outside: `modules/home/torrent.nix` sets the plugin tree and the ping key's Keychain
handle. The rename to `services.torrent.{server,client}` and the client/server split follow in T3.
