# SERVICE prefixes the store treats specially. ONE binding: ./cli-contract.nix
# renders it into contract.json (read by the totp plugin's guard), and the fence
# snippet `secret` / `set-secret` run is generated from that contract.
#
#   ambient = false  never exported: `set-secret --env` and `secret bind` refuse.
#   fenced  = true   the value leaves the store only into the pinned `totp`'s
#                    internal verbs (`secret exec … -- <store>/bin/totp __gen|…`);
#                    `secret copy|reveal|bind|adopt` and any other exec refuse.
#
# SHAPES ONLY, never a person's item names (no data in repos). `recovery:` joins
# here when recovery codes are stored (a trigger-gated deferral). `pw:` is NOT
# fenced: an agent must be able to `secret exec PW=pw:… -- cmd`; it is already
# never-ambient by default because a ':' name gets no default ENV binding.
{
  "totp:" = {
    ambient = false;
    fenced = true;
  };
}
