#!/usr/bin/env bash
# REAL-BINARY regression test for the store's write path and `totp`, against a
# THROWAWAY keychain. Covers the three bug classes the stubbed checks cannot see:
#   1. names: an e-mail account (`@`, `+`) round-trips through the real
#      set-secret SERVICE grammar (the 2026-12-08 enrolment bug);
#   2. argv: a value written by `secret set` never appears in `ps` argv, with a
#      positive control that proves the sampler sees a plain argv write;
#   3. clock: the shipped `totp` ignores $TOTP_NOW and refuses a far time.
#
# NOT a `nix flake check` derivation, for the reason ./grammar.sh states: the
# build sandbox has no login session and no Keychain. Linted by
# ../checks/real-keychain-lint.nix. Run it on a real macOS session:
#
#   nix shell .#set-secret .#secret .#totp -c modules/features/keychain-secrets/tests/real-keychain.sh
#
# Dummy values only; assertions on booleans and counts, never on a printed value.
set -uo pipefail

dir="$(mktemp -d "${TMPDIR:-/tmp}/kcs-real.XXXX")"
export SET_SECRET_KEYCHAIN="$dir/zz-kcs-real.keychain-db"
/usr/bin/security create-keychain -p kcs-test "$SET_SECRET_KEYCHAIN"
/usr/bin/security unlock-keychain -p kcs-test "$SET_SECRET_KEYCHAIN"
cleanup() { /usr/bin/security delete-keychain "$SET_SECRET_KEYCHAIN" 2>/dev/null; }
trap cleanup EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
no() { fail=$((fail + 1)); echo "FAIL $*"; }

# RFC 6238 Appendix B seed (dummy by definition).
seed=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ

# 1. names
acct='first.last+tag@example.org'
if printf %s "$seed" | totp add test.invalid "$acct" >/dev/null 2>&1; then ok "add with '@' and '+'"; else no "add with '@' and '+'"; fi
if totp ls | grep -cxF "test.invalid $acct" >/dev/null; then ok "ls decodes the account"; else no "ls decodes the account"; fi
if secret ls | grep -cxF 'totp:test.invalid:first.last_2Btag_40example.org' >/dev/null; then ok "stored name is the _XX encoding"; else no "stored name is the _XX encoding"; fi
code="$(totp code test.invalid "$acct" --print --no-clip 2>/dev/null)"
if [[ "$code" =~ ^[0-9]{6}$ ]]; then ok "code is 6 digits"; else no "code is 6 digits"; fi

# 3. clock (the shipped build)
real="$(date +%s)"
got="$(TOTP_NOW=59 totp code test.invalid "$acct" --print --no-clip 2>/dev/null)"
a="$(printf %s "$seed" | oathtool --totp -b -N "@$real" -)"
b="$(printf %s "$seed" | oathtool --totp -b -N "@$((real + 30))" -)"
if [ "$got" = "$a" ] || [ "$got" = "$b" ]; then ok "TOTP_NOW ignored"; else no "TOTP_NOW honoured"; fi
totp_bin="$(realpath "$(type -P totp)")"
if secret exec TOTP_SEED=totp:test.invalid:first.last_2Btag_40example.org -- "$totp_bin" __gen 4102444800 >/dev/null 2>&1; then
  no "__gen minted a code for a future time"
else
  ok "__gen refuses a future time"
fi
# 4. fence (../reserved-prefixes.nix): a totp: item leaves the store only into the
# pinned totp's internal verbs. Rows from the red-team case table.
svc=totp:test.invalid:first.last_2Btag_40example.org
refused() { if "$@" >/dev/null 2>&1; then no "fence let through: $*"; else ok "fence refuses: $*"; fi; }
refused secret exec "X=$svc" -- /usr/bin/printenv X
S=totp
refused secret exec "X=$S:test.invalid:first.last_2Btag_40example.org" -- /usr/bin/printenv X
# shellcheck disable=SC2016 # the child's SOURCE: $TOTP_SEED must expand in the child, if at all
refused secret exec "TOTP_SEED=$svc" -- /bin/sh -c 'printf %s "$TOTP_SEED"'
refused secret copy "$svc"
refused secret reveal "$svc"
refused secret bind "$svc" LEAK
refused secret adopt "$svc"
if printf %s "$seed" | set-secret --env LEAK totp:test.invalid:x >/dev/null 2>&1; then no "set-secret --env on totp: accepted"; else ok "set-secret --env on totp: refused"; fi
if secret exec "TOTP_SEED=$svc" -- "$totp_bin" __gen "$(date +%s)" >/dev/null 2>&1; then ok "fence admits the pinned totp's __gen"; else no "fence blocked the pinned totp"; fi
contract="$(dirname "$(dirname "$(realpath "$(type -P secret)")")")/share/keychain-secrets/contract.json"
if [ -s "$contract" ]; then ok "contract.json beside bin/secret"; else no "contract.json missing at $contract"; fi

totp rm test.invalid "$acct" --yes >/dev/null 2>&1
if totp ls | grep -cF test.invalid >/dev/null; then no "rm left the item"; else ok "rm removed the item"; fi

# 2. argv. DETERMINISTIC, not a `ps` sampler: a `security` write lasts a few ms and
# one `ps` pass takes ~47 ms (measured 2026-12-08), so sampling missed even a plain
# argv write. Instead, run a copy of the real set-secret whose /usr/bin/security is
# a shim that LOGS its full argv and then execs the real one (stdin passes through,
# so `security -i` still works). The shape of ../checks/rm-reader-scan.nix.
marker="KCSARGV$$x$RANDOM"
log="$dir/argv.log"
: >"$log"
shim="$dir/security-shim"
# shellcheck disable=SC2016 # the shim's SOURCE text: its $* and $@ expand when it runs
printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >>"$KCS_ARGV_LOG"' 'exec /usr/bin/security "$@"' >"$shim"
chmod +x "$shim"
real_ss="$(realpath "$(type -P set-secret)")"
sed "s#/usr/bin/security#$shim#" "$real_ss" >"$dir/set-secret"
chmod +x "$dir/set-secret"
if [ "$(grep -c "$shim" "$dir/set-secret")" -ge 1 ]; then ok "set-secret copy routes through the argv-logging shim"; else no "shim rewrite did not apply"; fi
for i in 1 2 3; do
  printf %s "$marker-$i" | KCS_ARGV_LOG="$log" "$dir/set-secret" --no-export "kcs:argv:$i" >/dev/null 2>&1
done
n_writes="$(grep -c . "$log" || true)"
n_set="$(grep -cF -- "$marker" "$log" || true)"
if [ "$n_writes" -gt 0 ]; then ok "shim logged $n_writes security call(s)"; else no "shim logged nothing; the argv probe is blind"; fi
if [ "$n_writes" -gt 0 ] && [ "$n_set" -eq 0 ]; then ok "set-secret: the value is in 0 of $n_writes security argv lines"; else no "set-secret leaked the value to argv ($n_set lines)"; fi
# Positive control: a plain argv write through the same shim MUST be caught.
KCS_ARGV_LOG="$log" "$shim" add-generic-password -U -a "$(/usr/bin/id -un)" -s kcs:argv:ctl -w "$marker-ctl" "$SET_SECRET_KEYCHAIN"
if grep -qF -- "$marker-ctl" "$log"; then ok "positive control: an argv write is caught"; else no "positive control missed an argv write"; fi
# A non-ASCII value is REFUSED before any write (it could never read back).
: >"$log"
printf 'caf\xc3\xa9-%s' "$marker" | KCS_ARGV_LOG="$log" "$dir/set-secret" --no-export kcs:argv:uni >/dev/null 2>&1
uni_rc=$?
if [ "$uni_rc" -ne 0 ] && ! secret ls | grep -cxF kcs:argv:uni >/dev/null && ! grep -qF -- "$marker" "$log"; then
  ok "non-ASCII value: refused, nothing stored, nothing on argv"
else
  no "non-ASCII value: rc=$uni_rc, or it was stored or reached argv"
fi

echo "real-keychain: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
