#!/usr/bin/env python3
"""One-time Google Calendar OAuth2 bootstrap script -> saves refresh token to data/calendar_token.json.

Keeps your personal Google Calendar token completely separate from your work Gmail token (data/token.json).

Usage:
    .venv/bin/python scripts/auth_calendar.py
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

CALENDAR_SCOPES = [
    "https://www.googleapis.com/auth/calendar.events",
    "https://www.googleapis.com/auth/calendar.readonly",
]


def main() -> int:
    parser = argparse.ArgumentParser(description="Authorize Personal Google Calendar for Karl Duet.")
    parser.add_argument(
        "--credentials",
        type=Path,
        default=Path(os.getenv("GMAIL_CREDENTIALS_PATH", "data/credentials.json")),
        help="Path to Google Cloud Desktop OAuth client credentials.json",
    )
    parser.add_argument(
        "--token",
        type=Path,
        default=Path(os.getenv("CALENDAR_TOKEN_PATH", "data/calendar_token.json")),
        help="Output path for personal Google Calendar refresh token JSON",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=0,
        help="Local callback port (0 = random available port)",
    )
    parser.add_argument(
        "--reauth",
        action="store_true",
        help="Force fresh browser consent even if a token already exists",
    )
    args = parser.parse_args()

    if not args.credentials.exists():
        print(f"ERROR: Credentials file not found at {args.credentials}", file=sys.stderr)
        return 1

    creds: Credentials | None = None
    if args.token.exists() and not args.reauth:
        creds = Credentials.from_authorized_user_file(str(args.token), CALENDAR_SCOPES)

    if not creds or not creds.valid:
        if creds and creds.expired and creds.refresh_token and not args.reauth:
            print("Refreshing existing Google Calendar token...")
            creds.refresh(Request())
        else:
            print("Opening browser for personal Google Calendar sign-in...")
            print("IMPORTANT: Pick your PERSONAL Google account on the Google sign-in screen.")
            flow = InstalledAppFlow.from_client_secrets_file(str(args.credentials), CALENDAR_SCOPES)
            creds = flow.run_local_server(
                port=args.port,
                access_type="offline",
                prompt="consent select_account",
            )

        args.token.parent.mkdir(parents=True, exist_ok=True)
        args.token.write_text(creds.to_json(), encoding="utf-8")
        try:
            os.chmod(args.token, 0o600)
        except OSError:
            pass
        print(f"Saved personal Calendar OAuth token (chmod 600) to {args.token}")

    service = build("calendar", "v3", credentials=creds, cache_discovery=False)
    primary = service.calendars().get(calendarId="primary").execute()
    print(f"\nAuthenticated Calendar : {primary.get('id')}")
    print(f"Calendar Name          : {primary.get('summary')}")
    print(f"Time Zone              : {primary.get('timeZone')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
