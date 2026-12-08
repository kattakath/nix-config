# The reserved-prefix FENCE, as shell, GENERATED from ./cli-contract.nix so the
# prefixes and the allowed caller have one home (./reserved-prefixes.nix). Passed
# down to `secret` and `set-secret` like ./index-grammar.nix.
#
#   no_ambient SERVICE   true for a prefix with ambient = false (no --env, no bind)
#   fenced SERVICE       true for a prefix with fenced = true
#   fenced_caller_ok CMD ARGV1
#                        true only when CMD resolves to a /nix/store/<hash>-totp/bin/totp
#                        and ARGV1 is one of its internal verbs
#
# HONEST SCOPE: same uid, so this is a habit control, not a boundary. It narrows a
# fenced item's exposure from the SEED to a 30 s CODE (the pinned totp's __gen still
# prints one); it does not reach zero. A derivation NAMED totp would pass the path
# test; building one is a deliberate act, not a slip.
contract:
let
  inherit (contract) reservedPrefixes;
  names = pred: builtins.filter (p: pred reservedPrefixes.${p}) (builtins.attrNames reservedPrefixes);
  casePat = ps: builtins.concatStringsSep " | " (map (p: "'${p}'*") ps);
  fn =
    name: ps:
    if ps == [ ] then
      "${name}() { return 1; }"
    else
      "${name}() { case \"$1\" in ${casePat ps}) return 0 ;; esac; return 1; }";
  verbs = builtins.concatStringsSep " | " contract.secret.fencedCaller.argv1;
in
''
  ${fn "no_ambient" (names (v: !v.ambient))}
  ${fn "fenced" (names (v: v.fenced))}
  fenced_caller_ok() {
    local p
    p="$(realpath -- "$(type -P "$1" || printf '%s' "$1")" 2>/dev/null)" || return 1
    [[ "$p" =~ ^/nix/store/[a-z0-9]{32}-${contract.secret.fencedCaller.bin}/bin/${contract.secret.fencedCaller.bin}$ ]] || return 1
    case "''${2:-}" in ${verbs}) return 0 ;; esac
    return 1
  }
''
