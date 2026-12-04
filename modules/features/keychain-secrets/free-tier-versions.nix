# Secret Manager's free tier: 6 active (enabled + disabled) secret versions per BILLING
# ACCOUNT per month; destroyed versions are free (cloud.google.com/secret-manager/pricing,
# fetched 2026-12-03). ONE binding, the ./index-service.nix pattern: ./module.nix uses it as
# `backend.maxVersions`' default, and both it and the entry file pass it DOWN to
# ./packages/secrets-backend.nix as the fallback cap and the number its messages quote.
6
