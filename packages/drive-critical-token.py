"""drive-critical-token: print a 1-hour drive.readonly token for the drive-critical reader.

Keyless: the operator's ADC (the repo-scoped gcloud config, modules/_lib/gcloud-scope.nix)
impersonates the reader service account through the IAM Credentials API. Nothing is stored
and there is no key to rotate. The reader sees only what the operator shared with it (Viewer).

Usage: drive-critical-token <service-account email>
stdout: an rclone token JSON ({access_token, token_type, expiry}), for RCLONE_DRIVE_TOKEN.
Read only by claude-state-archive's snapshot path through a pipe; never print it at a TTY.

google-auth's impersonated_credentials is the library this is (googleapis/google-auth-library-
python); terraform's data.google_service_account_access_token makes the same call.
"""

import datetime
import json
import sys

import google.auth
import google.auth.transport.requests
from google.auth import impersonated_credentials

SCOPE = "https://www.googleapis.com/auth/drive.readonly"


def main():
    if len(sys.argv) != 2:
        print("usage: drive-critical-token <service-account email>", file=sys.stderr)
        return 2
    try:
        source, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
        cred = impersonated_credentials.Credentials(
            source_credentials=source, target_principal=sys.argv[1], target_scopes=[SCOPE], lifetime=3600)
        cred.refresh(google.auth.transport.requests.Request())
    except Exception as e:  # noqa: BLE001 - the class names the fix (expired ADC, missing grant)
        print(f"drive-critical-token: FAILED: {type(e).__name__}. If the Google login expired: "
              "CLOUDSDK_CONFIG=~/.config/gcloud-nix-config gcloud auth application-default login",
              file=sys.stderr)
        return 1
    expiry = cred.expiry.replace(tzinfo=datetime.timezone.utc).isoformat()
    print(json.dumps({"access_token": cred.token, "token_type": "Bearer", "expiry": expiry}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
