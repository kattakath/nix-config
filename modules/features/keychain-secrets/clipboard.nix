# Pasteboard clear times, in seconds, per consumer. ONE file; the environment
# variables each CLI reads (SECRET_CLIP_TIME, TOTP_CLIP_TIME, TOTP_MIRROR_CLIP_TIME)
# stay as per-call overrides. Deliberately not one value: a 6-digit code is dead
# after its 30 s period, while a secret or a setup key needs time to reach a form.
# pgp-ops keeps its own 90 s: a passphrase is not one of these kinds.
{
  secretCopy = 45;
  totpCode = 30;
  totpMirror = 45;
}
