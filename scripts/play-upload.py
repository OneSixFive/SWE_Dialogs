#!/usr/bin/env python3
"""Upload a signed Android App Bundle (.aab) to Google Play via the Android Publisher API v3.

Uses the service account JSON key at ~/.android-keys/play-publisher.json (mode 600).
Requires PyJWT + cryptography + httpx (all present in backend/.venv).

Examples:
  # Verify credentials and print the current internal track release:
  backend/.venv/bin/python scripts/play-upload.py --check-only

  # Upload and publish Jaha-release.aab to the internal testing track:
  backend/.venv/bin/python scripts/play-upload.py \
      android/build/outputs/bundle/release/Jaha-release.aab \
      --notes "Bug fixes and improvements."
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path
from typing import Any

import httpx
import jwt

PACKAGE_NAME = "se.jaha.android"
DEFAULT_KEY_PATH = Path.home() / ".android-keys" / "play-publisher.json"
DEFAULT_AAB_PATH = Path("android/build/outputs/bundle/release/Jaha-release.aab")
PUBLISHER_SCOPE = "https://www.googleapis.com/auth/androidpublisher"
TOKEN_URI = "https://oauth2.googleapis.com/token"
API_BASE = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE_NAME}"
UPLOAD_BASE = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{PACKAGE_NAME}"


def _access_token(key_path: Path, client: httpx.Client) -> str:
    if not key_path.is_file():
        raise SystemExit(
            f"Service account key not found at {key_path}.\n"
            "See docs/RUNBOOK.md (Google Play Internal Testing) for setup."
        )
    info = json.loads(key_path.read_text(encoding="utf-8"))
    now = int(time.time())
    assertion = jwt.encode(
        {
            "iss": info["client_email"],
            "scope": PUBLISHER_SCOPE,
            "aud": info.get("token_uri", TOKEN_URI),
            "iat": now,
            "exp": now + 3600,
        },
        info["private_key"],
        algorithm="RS256",
    )
    resp = client.post(
        info.get("token_uri", TOKEN_URI),
        data={
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
            "assertion": assertion,
        },
    )
    if resp.status_code != 200:
        raise SystemExit(f"OAuth token exchange failed ({resp.status_code}): {resp.text}")
    return str(resp.json()["access_token"])


def _raise_for_api(resp: httpx.Response, step: str) -> dict[str, Any]:
    if resp.status_code >= 400:
        raise SystemExit(f"{step} failed ({resp.status_code}): {resp.text}")
    return resp.json() if resp.content else {}


def main() -> None:
    parser = argparse.ArgumentParser(description="Upload Jaha AAB to Google Play Internal Testing.")
    parser.add_argument("aab", nargs="?", type=Path, default=DEFAULT_AAB_PATH, help="Path to signed .aab file")
    parser.add_argument("--track", default="internal", help="Play track (default: internal)")
    parser.add_argument("--notes", default="", help="Release notes (en-US)")
    parser.add_argument("--status", default="completed", choices=["completed", "draft"], help="Release status")
    parser.add_argument("--key", type=Path, default=DEFAULT_KEY_PATH, help="Service account JSON key path")
    parser.add_argument("--check-only", action="store_true", help="Verify API access and print current track")
    args = parser.parse_args()

    with httpx.Client(timeout=httpx.Timeout(300.0, connect=30.0)) as client:
        token = _access_token(args.key, client)
        headers = {"Authorization": f"Bearer {token}"}

        edit = _raise_for_api(
            client.post(f"{API_BASE}/edits", headers=headers, json={}),
            "Create edit",
        )
        edit_id = str(edit["id"])

        try:
            if args.check_only:
                track = _raise_for_api(
                    client.get(f"{API_BASE}/edits/{edit_id}/tracks/{args.track}", headers=headers),
                    f"Read track '{args.track}'",
                )
                print(json.dumps(track, indent=2))
                return

            if not args.aab.is_file():
                raise SystemExit(f"AAB not found: {args.aab}")

            aab_bytes = args.aab.read_bytes()
            print(f"Uploading {args.aab} ({len(aab_bytes) / (1024 * 1024):.1f} MB)...")
            bundle = _raise_for_api(
                client.post(
                    f"{UPLOAD_BASE}/edits/{edit_id}/bundles",
                    params={"uploadType": "media"},
                    headers={**headers, "Content-Type": "application/octet-stream"},
                    content=aab_bytes,
                ),
                "Upload bundle",
            )
            version_code = bundle["versionCode"]
            print(f"Uploaded bundle: versionCode={version_code}")

            release: dict[str, Any] = {
                "versionCodes": [str(version_code)],
                "status": args.status,
            }
            if args.notes.strip():
                release["releaseNotes"] = [{"language": "en-US", "text": args.notes.strip()}]

            _raise_for_api(
                client.put(
                    f"{API_BASE}/edits/{edit_id}/tracks/{args.track}",
                    headers=headers,
                    json={"track": args.track, "releases": [release]},
                ),
                f"Update track '{args.track}'",
            )

            commit = _raise_for_api(
                client.post(f"{API_BASE}/edits/{edit_id}:commit", headers=headers),
                "Commit edit",
            )
            print(f"Published versionCode={version_code} to '{args.track}' (edit {commit.get('id', edit_id)}).")
        finally:
            if args.check_only:
                client.delete(f"{API_BASE}/edits/{edit_id}", headers=headers)


if __name__ == "__main__":
    main()
