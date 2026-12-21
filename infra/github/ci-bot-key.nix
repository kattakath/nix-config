# ---- The CI bot App key's last rotation: the one date ciBotKeyStep compares against --------
#
# Every `ismailkattakath` repo in repos.nix holds the CI bot App's private key as the repo
# secret CI_BOT_APP_PRIVATE_KEY (a user account has no org secret to inherit). Actions
# SECRETS are not declared in this stack (stack.nix header: the provider keeps the value in
# state), so modules/parts/terranix.nix's ciBotKeyStep reads each secret's updated_at over
# REST: github-plan exits 2 while one is missing or older than `rotatedAt`, and github-apply
# re-sets only those from the Keychain item (modules/_lib/keychain-items.nix, ciBotAppKey).
#
# BUMP THIS after storing a new key in that item (docs/secrets-and-keychain.md § CI bot App
# key), then run github-plan and github-apply. A date, not a time: a secret set any time on
# that day counts as fresh.
#
# The `kattakath` ORG secret is out of scope on purpose (operator, 2026-12-21): the sources
# disagree on which App key it holds, so this step never reads or writes it.
{
  rotatedAt = "2026-12-10";
}
