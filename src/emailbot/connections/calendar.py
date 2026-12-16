"""Read-only Google Calendar access for Jarvis, the chat agent and the morning brief."""

from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

from google.auth.exceptions import RefreshError
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError

from emailbot.connections.google import CALENDAR_SCOPE, TokenFile, token_scopes
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

_EVENTS_TTL = 300.0  # seconds; chat asks often, meetings rarely change minute to minute
_HEALTH_TTL = 60.0


class CalendarUnavailable(RuntimeError):
    def __init__(self, reason: str) -> None:  # "not_connected" | "api_disabled" | "reconnect" | "error"
        super().__init__(reason)
        self.reason = reason


@dataclass
class CalendarEvent:
    title: str
    start: datetime | date
    end: datetime | date
    all_day: bool
    location: str = ""

    def label(self, tz: ZoneInfo) -> str:
        if self.all_day:
            when = "all day"
        else:
            s = self.start.astimezone(tz)  # type: ignore[union-attr]
            e = self.end.astimezone(tz)  # type: ignore[union-attr]
            when = f"{s:%H:%M}–{e:%H:%M}"
        where = f" ({self.location[:40]})" if self.location else ""
        return f"{when} {self.title[:80]}{where}"

    def day(self, tz: ZoneInfo) -> date:
        return self.start if self.all_day else self.start.astimezone(tz).date()  # type: ignore[return-value,union-attr]


def _classify_http_error(exc: HttpError) -> str:
    text = str(exc)
    if exc.resp.status == 403 and (
        "accessNotConfigured" in text or "SERVICE_DISABLED" in text or "has not been used" in text
        or "it is disabled" in text
    ):
        return "api_disabled"
    if exc.resp.status in (401, 403):
        return "reconnect"
    return "error"


def _parse(item: dict[str, Any]) -> CalendarEvent | None:
    if item.get("status") == "cancelled":
        return None
    for a in item.get("attendees") or []:
        if a.get("self") and a.get("responseStatus") == "declined":
            return None
    s, e = item.get("start") or {}, item.get("end") or {}
    if "dateTime" in s:
        return CalendarEvent(
            title=item.get("summary") or "(no title)",
            start=datetime.fromisoformat(s["dateTime"].replace("Z", "+00:00")),
            end=datetime.fromisoformat(e.get("dateTime", s["dateTime"]).replace("Z", "+00:00")),
            all_day=False,
            location=item.get("location") or "",
        )
    if "date" in s:
        return CalendarEvent(
            title=item.get("summary") or "(no title)",
            start=date.fromisoformat(s["date"]),
            end=date.fromisoformat(e.get("date", s["date"])),
            all_day=True,
            location=item.get("location") or "",
        )
    return None


class GoogleCalendar:
    def __init__(self, token_path: Path, timezone: str) -> None:
        self.token_path = Path(token_path)
        self.tokens = TokenFile(self.token_path)
        try:
            self.tz = ZoneInfo(timezone)
        except Exception:
            self.tz = ZoneInfo("UTC")
        self._events_cache: tuple[float, tuple[str, str], list[CalendarEvent]] | None = None
        self._health_cache: tuple[float, str] | None = None

    def connected(self) -> bool:
        return CALENDAR_SCOPE in token_scopes(self.token_path)

    def invalidate(self) -> None:
        self._events_cache = None
        self._health_cache = None

    def _list_sync(self, start: datetime, end: datetime, limit: int) -> list[dict[str, Any]]:
        service = build("calendar", "v3", credentials=self.tokens.credentials(), cache_discovery=False)
        resp = (
            service.events()
            .list(
                calendarId="primary",
                timeMin=start.isoformat(),
                timeMax=end.isoformat(),
                singleEvents=True,
                orderBy="startTime",
                maxResults=limit,
            )
            .execute()
        )
        return list(resp.get("items", []))

    async def events_between(self, start: datetime, end: datetime, limit: int = 25) -> list[CalendarEvent]:
        if not self.connected():
            raise CalendarUnavailable("not_connected")
        key = (start.isoformat(), end.isoformat())
        if self._events_cache and self._events_cache[1] == key and time.monotonic() - self._events_cache[0] < _EVENTS_TTL:
            return self._events_cache[2]
        try:
            raw = await asyncio.to_thread(self._list_sync, start, end, limit)
        except HttpError as exc:
            reason = _classify_http_error(exc)
            log.warning("calendar_fetch_failed", reason=reason, status=exc.resp.status)
            raise CalendarUnavailable(reason) from exc
        except (RefreshError, FileNotFoundError) as exc:
            raise CalendarUnavailable("reconnect") from exc
        except Exception as exc:  # network etc.
            log.warning("calendar_fetch_failed", reason="error", error=str(exc)[:200])
            raise CalendarUnavailable("error") from exc
        events = [e for e in (_parse(i) for i in raw) if e is not None]
        self._events_cache = (time.monotonic(), key, events)
        return events

    async def health(self) -> str:
        """ok | not_connected | api_disabled | reconnect | error (cached for a minute)."""
        if self._health_cache and time.monotonic() - self._health_cache[0] < _HEALTH_TTL:
            return self._health_cache[1]
        now = datetime.now(self.tz)
        try:
            await self.events_between(now, now + timedelta(minutes=1), limit=1)
            result = "ok"
        except CalendarUnavailable as exc:
            result = exc.reason
        self._health_cache = (time.monotonic(), result)
        return result

    async def agenda_lines(self, now: datetime | None = None, days: int = 2) -> list[str]:
        """Today + tomorrow as short lines for prompts and briefs; [] when unavailable."""
        if not self.connected():
            return []
        local_now = (now or datetime.now(self.tz)).astimezone(self.tz)
        day0 = local_now.replace(hour=0, minute=0, second=0, microsecond=0)
        try:
            events = await self.events_between(day0, day0 + timedelta(days=days))
        except CalendarUnavailable:
            return []
        names = {0: "Today", 1: "Tomorrow"}
        lines: list[str] = []
        for e in events:
            offset = (e.day(self.tz) - day0.date()).days
            if 0 <= offset < days:
                lines.append(f"{names.get(offset, e.day(self.tz).strftime('%a %d %b'))} {e.label(self.tz)}")
        return lines or [f"No meetings in the next {days} days."]
