"""One-tap Google connections from the phone, with no Cloud Console OAuth setup.

The existing Desktop OAuth client (data/credentials.json) accepts loopback redirects on any
port. The phone app listens on http://127.0.0.1:<port>/, the server builds a PKCE consent URL
for that address, Google sends the browser back to the phone, and the app passes the one-time
code to the server. The server exchanges it with its client secret and PKCE verifier, so no
secret ever reaches the phone. The new token adds the connector's scopes to Gmail's, and is
written only if Gmail is still granted on the same account, so connecting can never break mail.

Adding a Google service is one CONNECTORS entry plus the code that uses it.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import os
import secrets
import shutil
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import TYPE_CHECKING, Any
from urllib.parse import urlencode, urlparse

import httpx
from google.auth.exceptions import RefreshError
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials

from emailbot.logging_setup import get_logger

if TYPE_CHECKING:
    from emailbot.config import Settings
    from emailbot.connections.calendar import GoogleCalendar
    from emailbot.db import Database

log = get_logger(__name__)

GMAIL_SCOPE = "https://www.googleapis.com/auth/gmail.modify"
CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar.readonly"
PENDING_TTL = timedelta(minutes=15)
_LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1"}
_PENDING_PREFIX = "google_connect:"


@dataclass(frozen=True)
class GoogleConnector:
    id: str
    name: str
    description: str
    scopes: tuple[str, ...]
    api_service: str  # Cloud API library id, for the one-tap "enable this API" link


CONNECTORS: dict[str, GoogleConnector] = {
    "gmail": GoogleConnector(
        "gmail", "Gmail", "Reads, labels and drafts replies to your mail.",
        (GMAIL_SCOPE,), "gmail.googleapis.com",
    ),
    "calendar": GoogleConnector(
        "calendar", "Google Calendar",
        "Jarvis and the morning brief can see your meetings. Read-only.",
        (CALENDAR_SCOPE,), "calendar-json.googleapis.com",
    ),
}


class ConnectError(RuntimeError):
    """A failure whose message is safe and useful to show the user as-is."""


# --- token file shared by Gmail, Calendar, ... ----------------------------------------------


def token_scopes(token_path: Path) -> set[str]:
    try:
        raw = json.loads(Path(token_path).read_text(encoding="utf-8")).get("scopes") or []
    except (OSError, ValueError):
        return set()
    return set(raw.split() if isinstance(raw, str) else raw)


def write_token_atomic(token_path: Path, creds_json: str) -> None:
    path = Path(token_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(creds_json, encoding="utf-8")
    try:
        os.chmod(tmp, 0o600)
    except OSError:
        pass
    tmp.replace(path)


class TokenFile:
    """Credentials from token.json, reloaded whenever the file changes on disk.

    Each user (Gmail, Calendar) keeps its own instance; because all of them reload on change,
    a reconnect that adds scopes is picked up everywhere instead of being overwritten later by
    a stale in-memory copy during a token refresh.
    """

    def __init__(self, token_path: Path) -> None:
        self.path = Path(token_path)
        self._creds: Credentials | None = None
        self._mtime: int | None = None

    def credentials(self) -> Credentials:
        mtime = self.path.stat().st_mtime_ns  # FileNotFoundError -> caller's "not connected"
        if self._creds is None or mtime != self._mtime:
            self._creds = Credentials.from_authorized_user_file(str(self.path))
            self._mtime = mtime
        if not self._creds.valid:
            if not (self._creds.expired and self._creds.refresh_token):
                raise RefreshError("token has no refresh token")
            self._creds.refresh(Request())
            write_token_atomic(self.path, self._creds.to_json())
            self._mtime = self.path.stat().st_mtime_ns
        return self._creds


# --- OAuth helpers -----------------------------------------------------------------------------


def _client(credentials_path: Path) -> dict[str, Any]:
    try:
        cfg = json.loads(Path(credentials_path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ConnectError(
            "The server has no Google OAuth client (data/credentials.json). "
            "It is the same file Gmail setup created."
        ) from exc
    client = cfg.get("installed") or cfg.get("web")
    if not client or not client.get("client_id"):
        raise ConnectError("data/credentials.json is not a Google OAuth client file.")
    return client


def google_project_id(credentials_path: Path) -> str:
    try:
        return str(_client(credentials_path).get("project_id") or "")
    except ConnectError:
        return ""


def enable_api_url(connector: GoogleConnector, project_id: str) -> str:
    url = f"https://console.cloud.google.com/apis/library/{connector.api_service}"
    return f"{url}?project={project_id}" if project_id else url


def validate_loopback_redirect(redirect_uri: str) -> str:
    u = urlparse(redirect_uri)
    try:
        port = u.port
    except ValueError:
        port = None
    if u.scheme != "http" or u.hostname not in _LOOPBACK_HOSTS or not port or u.query or u.fragment:
        raise ConnectError("redirect_uri must be a loopback address like http://127.0.0.1:PORT/")
    return redirect_uri


def _pkce_pair() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return verifier, challenge


class GoogleConnect:
    def __init__(
        self,
        settings: Settings,
        db: Database,
        calendar: GoogleCalendar | None = None,
        *,
        http_factory: Any = None,
    ) -> None:
        self.settings = settings
        self.db = db
        self.calendar = calendar
        self._http_factory = http_factory or (lambda: httpx.AsyncClient(timeout=20.0))

    @property
    def token_path(self) -> Path:
        return Path(self.settings.gmail_token_path)

    @property
    def credentials_path(self) -> Path:
        return Path(self.settings.gmail_credentials_path)

    async def start(self, connector_id: str, redirect_uri: str) -> dict[str, Any]:
        connector = CONNECTORS.get(connector_id)
        if connector is None:
            raise ConnectError(f"Unknown connection '{connector_id}'.")
        validate_loopback_redirect(redirect_uri)
        client = _client(self.credentials_path)

        # Ask for everything already granted plus the new scopes: the new token replaces the old
        scopes = sorted(token_scopes(self.token_path) | {GMAIL_SCOPE} | set(connector.scopes))
        verifier, challenge = _pkce_pair()
        state = secrets.token_urlsafe(24)
        params = {
            "client_id": client["client_id"],
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": " ".join(scopes),
            "access_type": "offline",
            "prompt": "consent",
            "include_granted_scopes": "true",
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
        }
        if self.settings.user_email:
            params["login_hint"] = self.settings.user_email
        auth_uri = client.get("auth_uri") or "https://accounts.google.com/o/oauth2/auth"

        await self.db.set_kv(
            _PENDING_PREFIX + state,
            json.dumps({
                "connector": connector.id,
                "redirect_uri": redirect_uri,
                "verifier": verifier,
                "at": datetime.now(timezone.utc).isoformat(),
            }),
        )
        log.info("google_connect_started", connector=connector.id)
        return {"auth_url": f"{auth_uri}?{urlencode(params)}", "state": state, "connector": connector.id}

    async def finish(self, state: str, code: str | None = None, error: str | None = None) -> dict[str, Any]:
        key = _PENDING_PREFIX + (state or "")
        raw = await self.db.get_kv(key) if state else None
        if not raw:
            raise ConnectError("That sign-in has expired or was already used. Tap Connect again.")
        await self.db.delete_kv(key)  # one-time
        pending = json.loads(raw)
        if datetime.now(timezone.utc) - datetime.fromisoformat(pending["at"]) > PENDING_TTL:
            raise ConnectError("That sign-in took too long and expired. Tap Connect again.")
        if error:
            raise ConnectError(
                "Google sign-in was cancelled, so nothing changed."
                if error == "access_denied"
                else f"Google sign-in failed ({error[:80]}). Nothing changed."
            )
        if not code:
            raise ConnectError("Google didn't send a sign-in code back. Tap Connect again.")

        connector = CONNECTORS[pending["connector"]]
        client = _client(self.credentials_path)
        token_uri = client.get("token_uri") or "https://oauth2.googleapis.com/token"
        async with self._http_factory() as http:
            resp = await http.post(
                token_uri,
                data={
                    "code": code,
                    "client_id": client["client_id"],
                    "client_secret": client.get("client_secret", ""),
                    "redirect_uri": pending["redirect_uri"],
                    "grant_type": "authorization_code",
                    "code_verifier": pending["verifier"],
                },
            )
            if resp.status_code != 200:
                detail = ""
                try:
                    detail = str(resp.json().get("error_description") or resp.json().get("error") or "")
                except ValueError:
                    pass
                raise ConnectError(f"Google refused the sign-in code ({detail[:120] or resp.status_code}).")
            tok = resp.json()
            granted = set(str(tok.get("scope", "")).split())

            # Never trade a working Gmail connection for a broken one
            if GMAIL_SCOPE not in granted:
                raise ConnectError(
                    "Gmail access was unticked on Google's screen, so nothing changed "
                    "(the bot would have lost your inbox). Tap Connect again and keep every box ticked."
                )
            missing = [s for s in connector.scopes if s not in granted]
            if missing:
                raise ConnectError(
                    f"{connector.name} access was unticked on Google's screen. "
                    "Tap Connect again and tick it."
                )
            if not tok.get("refresh_token"):
                raise ConnectError("Google didn't return a long-lived token. Tap Connect again.")

            expected = (self.settings.user_email or "").strip().lower()
            if expected:
                prof = await http.get(
                    "https://gmail.googleapis.com/gmail/v1/users/me/profile",
                    headers={"Authorization": f"Bearer {tok['access_token']}"},
                )
                signed_in = str(prof.json().get("emailAddress", "")).lower() if prof.status_code == 200 else ""
                if signed_in != expected:
                    raise ConnectError(
                        f"You signed in as {signed_in or 'a different account'}, but the bot reads "
                        f"{expected}. Tap Connect again and pick {expected}."
                    )

        creds = Credentials(
            token=tok["access_token"],
            refresh_token=tok["refresh_token"],
            token_uri=token_uri,
            client_id=client["client_id"],
            client_secret=client.get("client_secret"),
            scopes=sorted(granted),
            expiry=datetime.now(timezone.utc).replace(tzinfo=None)
            + timedelta(seconds=int(tok.get("expires_in", 3600)) - 60),
        )
        if self.token_path.exists():
            shutil.copy2(self.token_path, self.token_path.with_name(self.token_path.name + ".bak"))
        await asyncio.to_thread(write_token_atomic, self.token_path, creds.to_json())
        if self.calendar is not None:
            self.calendar.invalidate()
        log.info("google_connect_finished", connector=connector.id, scopes=len(granted))
        return await self.status()

    async def status(self) -> dict[str, Any]:
        scopes = token_scopes(self.token_path)
        project = google_project_id(self.credentials_path)
        items: list[dict[str, Any]] = []
        for c in CONNECTORS.values():
            granted = all(s in scopes for s in c.scopes)
            item: dict[str, Any] = {
                "id": c.id,
                "name": c.name,
                "description": c.description,
                "status": "connected" if granted else "not_connected",
            }
            if granted and c.id == "calendar" and self.calendar is not None:
                health = await self.calendar.health()
                if health == "api_disabled":
                    item["status"] = "needs_api"
                    item["action_url"] = enable_api_url(c, project)
                    item["detail"] = (
                        "One more tap: Google needs the Calendar API switched on for your project. "
                        "Open the link, tap Enable, then come back."
                    )
                elif health == "reconnect":
                    item["status"] = "reconnect"
                    item["detail"] = "Google asked for a fresh sign-in. Tap Connect."
                elif health == "error":
                    item["detail"] = "Connected, but Google Calendar didn't answer just now."
            items.append(item)
        if self.calendar is not None:
            ical_on = await self.calendar.ical_connected()
            ical_item: dict[str, Any] = {
                "id": "personal_calendar",
                "kind": "ical",
                "name": "Personal Calendar (iCal)",
                "description": "Use any personal Google, Apple, or Outlook calendar via its secret iCal link. Read-only.",
                "status": "connected" if ical_on else "not_connected",
            }
            if ical_on:
                ical_health = await self.calendar.ical_health()
                ical_item["detail"] = (
                    "Connected via private iCal link. Jarvis & Morning Brief see your personal schedule."
                    if ical_health == "ok"
                    else "Saved, but the calendar feed did not answer just now."
                )
            items.append(ical_item)
        return {"account": self.settings.user_email, "connectors": items}
