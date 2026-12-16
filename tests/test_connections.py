"""One-tap Google connections: phone loopback OAuth, safe token swap, Calendar in chat + brief."""

from __future__ import annotations

import json
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httplib2
import httpx
import pytest
import respx
from googleapiclient.errors import HttpError

from emailbot.config import Settings
from emailbot.connections.calendar import GoogleCalendar, _parse
from emailbot.connections.google import (
    CALENDAR_SCOPE,
    GMAIL_SCOPE,
    ConnectError,
    GoogleConnect,
    token_scopes,
)
from emailbot.db import Database
from emailbot.mail.gmail import GmailProvider

TOKEN_URL = "https://oauth2.googleapis.com/token"
PROFILE_URL = "https://gmail.googleapis.com/gmail/v1/users/me/profile"


@pytest.fixture
async def db():
    database = Database(":memory:")
    await database.connect()
    yield database
    await database.close()


def _write_google_files(tmp: Path, scopes: list[str]) -> Settings:
    creds = tmp / "credentials.json"
    creds.write_text(json.dumps({"installed": {
        "client_id": "cid.apps.googleusercontent.com", "client_secret": "csecret",
        "project_id": "duet-proj", "auth_uri": "https://accounts.google.com/o/oauth2/auth",
        "token_uri": TOKEN_URL, "redirect_uris": ["http://localhost"],
    }}))
    token = tmp / "token.json"
    token.write_text(json.dumps({
        "token": "old-access", "refresh_token": "old-refresh", "token_uri": TOKEN_URL,
        "client_id": "cid.apps.googleusercontent.com", "client_secret": "csecret", "scopes": scopes,
        "expiry": (datetime.now(timezone.utc) + timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }))
    return Settings(
        gmail_credentials_path=creds, gmail_token_path=token,
        user_email="me@example.com", timezone="Africa/Accra",
    )


async def _start(connect: GoogleConnect) -> dict:
    return await connect.start("calendar", "http://127.0.0.1:43123/")


async def test_start_builds_a_pkce_loopback_url_asking_for_gmail_plus_calendar(tmp_path: Path, db: Database) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    out = await _start(GoogleConnect(s, db))
    q = {k: v[0] for k, v in parse_qs(urlparse(out["auth_url"]).query).items()}
    assert q["redirect_uri"] == "http://127.0.0.1:43123/"
    assert set(q["scope"].split()) == {GMAIL_SCOPE, CALENDAR_SCOPE}
    assert q["code_challenge_method"] == "S256" and len(q["code_challenge"]) == 43
    assert q["access_type"] == "offline" and q["prompt"] == "consent"
    assert q["login_hint"] == "me@example.com"
    assert q["state"] == out["state"]
    assert "csecret" not in out["auth_url"]  # the client secret never leaves the server


@pytest.mark.parametrize("bad", [
    "https://127.0.0.1:43123/", "http://evil.example.com:43123/", "http://127.0.0.1/",
    "http://127.0.0.1:43123/?next=x", "http://localhost.evil.com:1/",
])
async def test_start_only_accepts_loopback_redirects(tmp_path: Path, db: Database, bad: str) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    with pytest.raises(ConnectError):
        await GoogleConnect(s, db).start("calendar", bad)


async def test_finish_swaps_in_the_new_token_and_gmail_picks_it_up(tmp_path: Path, db: Database) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    gmail = GmailProvider(s.gmail_token_path)
    assert gmail._load_credentials().refresh_token == "old-refresh"

    connect = GoogleConnect(s, db)
    started = await _start(connect)
    time.sleep(0.01)  # distinct mtime
    with respx.mock(assert_all_called=True) as mock:
        exchange = mock.post(TOKEN_URL).mock(return_value=httpx.Response(200, json={
            "access_token": "new-access", "refresh_token": "new-refresh", "expires_in": 3599,
            "scope": f"{GMAIL_SCOPE} {CALENDAR_SCOPE}", "token_type": "Bearer",
        }))
        mock.get(PROFILE_URL).mock(return_value=httpx.Response(200, json={"emailAddress": "Me@Example.com"}))
        status = await connect.finish(started["state"], code="4/abc")

    form = parse_qs(exchange.calls[0].request.content.decode())
    assert form["redirect_uri"] == ["http://127.0.0.1:43123/"] and form["code_verifier"][0]
    assert token_scopes(s.gmail_token_path) == {GMAIL_SCOPE, CALENDAR_SCOPE}
    assert (tmp_path / "token.json.bak").exists()
    assert {c["id"]: c["status"] for c in status["connectors"]} == {"gmail": "connected", "calendar": "connected"}
    # Gmail's in-memory copy reloads instead of writing the old token back later
    assert gmail._load_credentials().refresh_token == "new-refresh"

    with pytest.raises(ConnectError, match="already used"):  # the state is one-time
        await connect.finish(started["state"], code="4/abc")


@pytest.mark.parametrize("scope, profile_email, message", [
    (CALENDAR_SCOPE, "me@example.com", "Gmail access was unticked"),
    (GMAIL_SCOPE, "me@example.com", "Calendar access was unticked"),
    (f"{GMAIL_SCOPE} {CALENDAR_SCOPE}", "someone-else@example.com", "you signed in as someone-else"),
])
async def test_finish_never_breaks_the_working_gmail_token(
    tmp_path: Path, db: Database, scope: str, profile_email: str, message: str
) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    before = s.gmail_token_path.read_text()
    connect = GoogleConnect(s, db)
    started = await _start(connect)
    with respx.mock:
        respx.post(TOKEN_URL).mock(return_value=httpx.Response(200, json={
            "access_token": "a", "refresh_token": "r", "expires_in": 3599, "scope": scope,
        }))
        respx.get(PROFILE_URL).mock(return_value=httpx.Response(200, json={"emailAddress": profile_email}))
        with pytest.raises(ConnectError, match=f"(?i){message}"):
            await connect.finish(started["state"], code="4/abc")
    assert s.gmail_token_path.read_text() == before


async def test_cancel_and_expiry_change_nothing(tmp_path: Path, db: Database) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    connect = GoogleConnect(s, db)
    started = await _start(connect)
    with pytest.raises(ConnectError, match="cancelled"):
        await connect.finish(started["state"], error="access_denied")

    started = await _start(connect)
    key = f"google_connect:{started['state']}"
    pending = json.loads(await db.get_kv(key))
    pending["at"] = (datetime.now(timezone.utc) - timedelta(hours=1)).isoformat()
    await db.set_kv(key, json.dumps(pending))
    with pytest.raises(ConnectError, match="expired"):
        await connect.finish(started["state"], code="4/abc")
    assert token_scopes(s.gmail_token_path) == {GMAIL_SCOPE}


def test_calendar_parsing_skips_cancelled_and_declined() -> None:
    assert _parse({"status": "cancelled", "start": {"date": "2026-12-16"}}) is None
    assert _parse({"summary": "x", "start": {"dateTime": "2026-12-16T10:00:00Z"},
                   "attendees": [{"self": True, "responseStatus": "declined"}]}) is None
    ev = _parse({"summary": "Training", "location": "Room 2",
                 "start": {"dateTime": "2026-12-16T10:00:00Z"}, "end": {"dateTime": "2026-12-16T11:00:00Z"}})
    assert ev is not None and not ev.all_day


async def test_agenda_labels_today_and_tomorrow_in_local_time(tmp_path: Path, monkeypatch) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE, CALENDAR_SCOPE])
    cal = GoogleCalendar(s.gmail_token_path, "Africa/Accra")
    monkeypatch.setattr(cal, "_list_sync", lambda start, end, limit: [
        {"summary": "Training", "location": "Room 2",
         "start": {"dateTime": "2026-12-16T10:00:00Z"}, "end": {"dateTime": "2026-12-16T11:00:00Z"}},
        {"summary": "Leave", "start": {"date": "2026-12-17"}, "end": {"date": "2026-12-18"}},
    ])
    lines = await cal.agenda_lines(now=datetime(2026, 12, 16, 8, 0, tzinfo=timezone.utc))
    assert lines == ["Today 10:00–11:00 Training (Room 2)", "Tomorrow all day Leave"]


async def test_disabled_calendar_api_becomes_a_one_tap_enable_link(tmp_path: Path, db: Database, monkeypatch) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE, CALENDAR_SCOPE])
    cal = GoogleCalendar(s.gmail_token_path, "Africa/Accra")

    def disabled(*_a):
        raise HttpError(httplib2.Response({"status": 403}), json.dumps({"error": {
            "code": 403, "message": "Google Calendar API has not been used in project 123 before or it is disabled.",
            "errors": [{"reason": "accessNotConfigured"}]}}).encode())

    monkeypatch.setattr(cal, "_list_sync", disabled)
    status = await GoogleConnect(s, db, cal).status()
    item = next(c for c in status["connectors"] if c["id"] == "calendar")
    assert item["status"] == "needs_api"
    assert item["action_url"] == (
        "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com?project=duet-proj"
    )
    assert await cal.agenda_lines() == []  # chat and brief just go without


async def test_not_connected_calendar_adds_nothing(tmp_path: Path) -> None:
    s = _write_google_files(tmp_path, [GMAIL_SCOPE])
    cal = GoogleCalendar(s.gmail_token_path, "Africa/Accra")
    assert not cal.connected()
    assert await cal.agenda_lines() == []


async def test_morning_brief_shows_todays_meetings(db: Database) -> None:
    from emailbot.engine.brief import build_morning_brief

    brief = await build_morning_brief(
        Settings(timezone="Africa/Accra"), db,
        agenda=["Today 10:00–11:00 Training (Room 2)", "Tomorrow all day Leave"],
    )
    assert "Today's Calendar" in brief.html_text and "Training (Room 2)" in brief.html_text
    assert "Leave" not in brief.html_text  # only today's meetings in the morning brief
