#!/usr/bin/env python3
"""One-time Gmail OAuth2 bootstrap script -> saves refresh token to data/token.json.

Usage:
    python scripts/auth_gmail.py
    python scripts/auth_gmail.py --credentials data/credentials.json --token data/token.json
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow
from googleapiclient.discovery import build

from emailbot.mail.gmail import GMAIL_SCOPES


def main() -> int:
    parser = argparse.ArgumentParser(description="Authorize Gmail API access for EmailBot.")
    parser.add_argument(
        "--credentials",
        type=Path,
        default=Path(os.getenv("GMAIL_CREDENTIALS_PATH", "data/credentials.json")),
        help="Path to Google Cloud Desktop OAuth client credentials.json",
    )
    parser.add_argument(
        "--token",
        type=Path,
        default=Path(os.getenv("GMAIL_TOKEN_PATH", "data/token.json")),
        help="Output path for persisted refresh token JSON",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=0,
        help="Local callback port (0 = random available port)",
    )
    args = parser.parse_args()

    if not args.credentials.exists():
        print(f"ERROR: Credentials file not found at {args.credentials}", file=sys.stderr)
        print(
            "Download a 'Desktop app' OAuth Client JSON from Google Cloud Console "
            "and place it at data/credentials.json.",
            file=sys.stderr,
        )
        return 1

    creds: Credentials | None = None
    if args.token.exists():
        creds = Credentials.from_authorized_user_file(str(args.token), GMAIL_SCOPES)

    if not creds or not creds.valid:
        if creds and creds.expired and creds.refresh_token:
            print("Refreshing existing token...")
            creds.refresh(Request())
        else:
            print("Opening browser for one-time Google OAuth consent...")
            print(
                "TIP: For Google Workspace, set OAuth Consent Screen to 'Internal'. "
                "For personal @gmail.com, set Publishing Status to 'In Production' "
                "to avoid 7-day Testing token expiration."
            )
            flow = InstalledAppFlow.from_client_secrets_file(str(args.credentials), GMAIL_SCOPES)
            creds = flow.run_local_server(
                port=args.port,
                access_type="offline",
                prompt="consent",
            )

        args.token.parent.mkdir(parents=True, exist_ok=True)
        args.token.write_text(creds.to_json(), encoding="utf-8")
        try:
            os.chmod(args.token, 0o600)
        except OSError:
            pass
        print(f"Saved OAuth token (chmod 600) to {args.token}")

    service = build("gmail", "v1", credentials=creds, cache_discovery=False)
    profile = service.users().getProfile(userId="me").execute()
    labels_resp = service.users().labels().list(userId="me").execute()
    user_labels = sorted(
        lbl["name"]
        for lbl in (labels_resp.get("labels") or [])
        if lbl.get("type") == "user"
    )

    print(f"\nAuthenticated mailbox : {profile.get('emailAddress')}")
    print(f"Current historyId     : {profile.get('historyId')}")
    print(f"User labels ({len(user_labels)})       : {', '.join(user_labels) or '(none)'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
