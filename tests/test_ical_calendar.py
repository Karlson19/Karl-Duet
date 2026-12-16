"""Tests for Personal Secret iCal (.ics) Calendar parsing, RRULE expansion, and API endpoints."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

import httpx
import pytest
from fastapi.testclient import TestClient

from emailbot.api import create_api_app
from emailbot.config import RulesConfig, Settings
from emailbot.connections.calendar import GoogleCalendar
from emailbot.connections.ical import parse_ical_events, validate_ical_url
from emailbot.db import Database
from emailbot.engine.pipeline import EmailPipeline

SAMPLE_ICS = (
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "PRODID:-//Google Inc//Google Calendar 70.9054//EN\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:ev-single@google.com\r\n"
    "DTSTART:20261216T140000Z\r\n"
    "DTEND:20261216T150000Z\r\n"
    "SUMMARY:Client Sync\\, Q4 Review\r\n"
    "LOCATION:Accra Office\r\n"
    "END:VEVENT\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:ev-allday@google.com\r\n"
    "DTSTART;VALUE=DATE:20261217\r\n"
    "DTEND;VALUE=DATE:20261218\r\n"
    "SUMMARY:Dentist Off Day\r\n"
    "END:VEVENT\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:ev-weekly@google.com\r\n"
    "DTSTART;TZID=Africa/Accra:20261202T090000\r\n"
    "DTEND;TZID=Africa/Accra:20261202T093000\r\n"
    "RRULE:FREQ=WEEKLY;BYDAY=WE,FR\r\n"
    "EXDATE;TZID=Africa/Accra:20261218T090000\r\n"
    "SUMMARY:Team Standup\r\n"
    "BEGIN:VALARM\r\n"
    "ACTION:DISPLAY\r\n"
    "DESCRIPTION:Reminder\r\n"
    "END:VALARM\r\n"
    "END:VEVENT\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:ev-cancelled@google.com\r\n"
    "DTSTART:20261216T160000Z\r\n"
    "DTEND:20261216T170000Z\r\n"
    "STATUS:CANCELLED\r\n"
    "SUMMARY:Cancelled Call\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n"
)


def test_validate_ical_url_blocks_non_https_and_ssrf() -> None:
    assert validate_ical_url("https://calendar.google.com/calendar/ical/x/private-abc/basic.ics").startswith("https://")
    for bad in (
        "",
        "http://calendar.google.com/a.ics",
        "file:///etc/passwd",
        "https://127.0.0.1/cal.ics",
        "https://localhost/cal.ics",
        "https://10.0.0.5/cal.ics",
        "https://192.168.1.1/cal.ics",
    ):
        with pytest.raises(ValueError):
            validate_ical_url(bad)


def test_parse_ical_events_handles_single_allday_rrule_exdate_and_cancelled() -> None:
    tz = ZoneInfo("Africa/Accra")
    win_start = datetime(2026, 12, 16, 0, 0, tzinfo=tz)
    win_end = datetime(2026, 12, 20, 0, 0, tzinfo=tz)

    events = parse_ical_events(SAMPLE_ICS, win_start, win_end, tz)
    titles = [e.title for e in events]

    assert "Team Standup" in titles  # Wed Dec 16 matches RRULE; Fri Dec 18 excluded by EXDATE
    assert titles.count("Team Standup") == 1
    assert "Client Sync, Q4 Review" in titles  # escaped comma decoded cleanly
    assert "Dentist Off Day" in titles
    assert "Cancelled Call" not in titles  # STATUS:CANCELLED ignored


@pytest.mark.asyncio
async def test_personal_ical_api_connect_agenda_and_disconnect(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("CALENDAR_ICAL_URL", raising=False)
    db = Database(tmp_path / "ical.db")
    await db.connect()

    def handler(req: httpx.Request) -> httpx.Response:
        if "basic.ics" in str(req.url):
            return httpx.Response(200, text=SAMPLE_ICS)
        return httpx.Response(404, text="not found")

    cal = GoogleCalendar(
        tmp_path / "token.json",
        "Africa/Accra",
        db=db,
        ical_http_factory=lambda: httpx.AsyncClient(transport=httpx.MockTransport(handler)),
    )

    class StubMail:
        async def get_profile_email(self) -> str:
            return "user@example.com"

    class StubLLM:
        async def build_targets(self) -> list[Any]:
            return []

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "ical.db",
        rules_path=tmp_path / "rules.yaml",
        gmail_token_path=tmp_path / "token.json",
        gmail_credentials_path=tmp_path / "credentials.json",
        user_email="user@example.com",
        timezone="Africa/Accra",
        api_enabled=True,
        api_auth_token="test-tok",
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=RulesConfig(),
        db=db,
        mail=StubMail(),  # type: ignore[arg-type]
        llm=StubLLM(),  # type: ignore[arg-type]
    )
    pipeline.calendar = cal

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer test-tok"}
    secret_url = "https://calendar.google.com/calendar/ical/personal%40gmail.com/private-secret123/basic.ics"

    with TestClient(app) as client:
        # Initially not connected
        r0 = client.get("/api/connections", headers=hdrs)
        assert r0.status_code == 200
        pc0 = [c for c in r0.json()["connectors"] if c["id"] == "personal_calendar"][0]
        assert pc0["status"] == "not_connected"

        # Save & verify personal iCal URL
        r1 = client.post("/api/connections/ical", headers=hdrs, json={"url": secret_url})
        assert r1.status_code == 200
        # Secret URL must never leak back in response JSON
        assert "private-secret123" not in r1.text
        pc1 = [c for c in r1.json()["connectors"] if c["id"] == "personal_calendar"][0]
        assert pc1["status"] == "connected"

        # Agenda merges personal iCal events
        lines = await pipeline.calendar_agenda(now=datetime(2026, 12, 16, 8, 0, tzinfo=timezone.utc), days=3)
        joined = "\n".join(lines)
        assert "Client Sync, Q4 Review" in joined
        assert "Team Standup" in joined
        assert "Dentist Off Day" in joined

        # Disconnect cleanly
        r2 = client.delete("/api/connections/ical", headers=hdrs)
        assert r2.status_code == 200
        pc2 = [c for c in r2.json()["connectors"] if c["id"] == "personal_calendar"][0]
        assert pc2["status"] == "not_connected"

    await db.close()


def _starts(body: str, days: int = 7) -> list[datetime]:
    tz = ZoneInfo("Africa/Accra")
    start = datetime(2026, 12, 14, tzinfo=tz)
    ics = "BEGIN:VCALENDAR\n" + body + "\nEND:VCALENDAR"
    return [e.start for e in parse_ical_events(ics, start, start + timedelta(days=days), tz)]


def test_cancelled_evening_meeting_abroad_does_not_hide_the_next_day() -> None:
    # 8 pm in New York is 1 am in Accra: only the cancelled one may go, not its neighbour
    starts = _starts(
        "BEGIN:VEVENT\nUID:a\nDTSTART;TZID=America/New_York:20261213T200000\n"
        "DTEND;TZID=America/New_York:20261213T210000\nRRULE:FREQ=DAILY;COUNT=5\n"
        "EXDATE;TZID=America/New_York:20261215T200000\nSUMMARY:x\nEND:VEVENT"
    )
    assert len(starts) == 4


def test_last_weekday_of_the_month_is_one_day() -> None:
    starts = _starts(
        "BEGIN:VEVENT\nUID:b\nDTSTART:20261130T090000Z\nDTEND:20261130T100000Z\n"
        "RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1\nSUMMARY:x\nEND:VEVENT",
        days=20,
    )
    assert [s.day for s in starts] == [31]


def test_one_broken_event_does_not_blank_the_calendar() -> None:
    starts = _starts(
        "BEGIN:VEVENT\nUID:c\nDTSTART:garbage\nRRULE:FREQ=DAILY\nSUMMARY:bad\nEND:VEVENT\n"
        "BEGIN:VEVENT\nUID:d\nDTSTART:20261215T110000Z\nDTEND:20261215T120000Z\nSUMMARY:good\nEND:VEVENT"
    )
    assert len(starts) == 1
