"""Read-only Google Calendar (Work OAuth + Personal Secret iCal) for Jarvis, chat, and Morning Brief."""

from __future__ import annotations

import asyncio
import os
import time
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import TYPE_CHECKING, Any
from zoneinfo import ZoneInfo

from google.auth.exceptions import RefreshError
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError

from emailbot.connections.google import CALENDAR_SCOPE, TokenFile, token_scopes
from emailbot.logging_setup import get_logger

if TYPE_CHECKING:
    from emailbot.db import Database

log = get_logger(__name__)

_EVENTS_TTL = 300.0  # seconds; chat asks often, meetings rarely change minute to minute
_HEALTH_TTL = 60.0
KV_ICAL_URL = "calendar_ical_url"
_ICAL_DISABLED_SENTINEL = "__disconnected__"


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


def _event_sort_key(e: CalendarEvent, tz: ZoneInfo) -> datetime:
    if isinstance(e.start, datetime):
        return e.start.astimezone(timezone.utc)
    return datetime(e.start.year, e.start.month, e.start.day, tzinfo=tz).astimezone(timezone.utc)


class GoogleCalendar:
    def __init__(
        self,
        token_path: Path,
        timezone: str,
        *,
        db: Database | None = None,
        ical_http_factory: Any = None,
    ) -> None:
        self.token_path = Path(token_path)
        self.tokens = TokenFile(self.token_path)
        self.db = db
        self._tz_name = timezone
        try:
            self.tz = ZoneInfo(timezone)
        except Exception:
            self.tz = ZoneInfo("UTC")
        self._events_cache: tuple[float, tuple[str, str], list[CalendarEvent]] | None = None
        self._health_cache: tuple[float, str] | None = None
        self._ical_http_factory = ical_http_factory
        self._ical_client: Any = None

    def _ical(self) -> Any:
        if self._ical_client is None:
            from emailbot.connections.ical import ICalCalendar

            self._ical_client = ICalCalendar(self._tz_name, http_factory=self._ical_http_factory)
        return self._ical_client

    def oauth_connected(self) -> bool:
        return CALENDAR_SCOPE in token_scopes(self.token_path)

    def connected(self) -> bool:
        return self.oauth_connected() or bool(os.getenv("CALENDAR_ICAL_URL", "").strip())

    async def active_ical_url(self) -> str:
        if self.db is not None:
            saved = await self.db.get_kv(KV_ICAL_URL)
            if saved == _ICAL_DISABLED_SENTINEL:
                return ""
            if saved and saved.strip():
                return saved.strip()
        return os.getenv("CALENDAR_ICAL_URL", "").strip()

    async def is_any_connected(self) -> bool:
        return self.oauth_connected() or bool(await self.active_ical_url())

    async def ical_connected(self) -> bool:
        return bool(await self.active_ical_url())

    async def set_ical_url(self, url: str) -> int:
        """Validate, live-test, and save a personal secret iCal (.ics) feed URL."""
        from emailbot.connections.ical import validate_ical_url

        clean = validate_ical_url(url)
        now = datetime.now(self.tz)
        day0 = now.replace(hour=0, minute=0, second=0, microsecond=0)
        events = await self._ical().events_between(clean, day0, day0 + timedelta(days=7), force=True)
        if self.db is not None:
            await self.db.set_kv(KV_ICAL_URL, clean)
        self.invalidate()
        return len(events)

    async def clear_ical_url(self) -> None:
        if self.db is not None:
            if os.getenv("CALENDAR_ICAL_URL", "").strip():
                await self.db.set_kv(KV_ICAL_URL, _ICAL_DISABLED_SENTINEL)
            else:
                await self.db.delete_kv(KV_ICAL_URL)
        self.invalidate()

    def invalidate(self) -> None:
        self._events_cache = None
        self._health_cache = None
        if self._ical_client is not None:
            self._ical_client.invalidate()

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
        if not self.oauth_connected():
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

    async def all_events_between(
        self, start: datetime, end: datetime, limit: int = 40
    ) -> tuple[list[CalendarEvent], bool]:
        """Merge events from Work OAuth Calendar and Personal Secret iCal feed.

        Returns (events, any_source_succeeded) so callers never falsely report
        "No meetings" when every connected calendar failed to respond.
        """
        merged: list[CalendarEvent] = []
        any_ok = False
        if self.oauth_connected():
            try:
                merged.extend(await self.events_between(start, end, limit=limit))
                any_ok = True
            except CalendarUnavailable:
                pass
        ical_url = await self.active_ical_url()
        if ical_url:
            try:
                merged.extend(await self._ical().events_between(ical_url, start, end, limit=limit))
                any_ok = True
            except (CalendarUnavailable, ValueError) as exc:
                log.warning("personal_ical_unavailable", reason=type(exc).__name__)
        # Deduplicate identical title+start across feeds and sort chronologically
        seen: set[tuple[str, str]] = set()
        unique: list[CalendarEvent] = []
        for ev in sorted(merged, key=lambda e: _event_sort_key(e, self.tz)):
            sig = (ev.title.strip().lower(), _event_sort_key(ev, self.tz).isoformat())
            if sig not in seen:
                seen.add(sig)
                unique.append(ev)
        return unique[:limit], any_ok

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

    async def ical_health(self) -> str:
        url = await self.active_ical_url()
        if not url:
            return "not_connected"
        try:
            await self._ical().fetch_raw(url)
            return "ok"
        except (CalendarUnavailable, ValueError):
            return "error"

    async def agenda_lines(self, now: datetime | None = None, days: int = 2) -> list[str]:
        """Upcoming meetings across Work OAuth + Personal iCal as short lines; [] when unavailable."""
        if not await self.is_any_connected():
            return []
        local_now = (now or datetime.now(self.tz)).astimezone(self.tz)
        day0 = local_now.replace(hour=0, minute=0, second=0, microsecond=0)
        events, any_ok = await self.all_events_between(day0, day0 + timedelta(days=days), limit=40)
        if not any_ok:
            return []
        names = {0: "Today", 1: "Tomorrow"}
        lines: list[str] = []
        for e in events:
            offset = (e.day(self.tz) - day0.date()).days
            if 0 <= offset < days:
                lines.append(f"{names.get(offset, e.day(self.tz).strftime('%a %d %b'))} {e.label(self.tz)}")
        return lines or [f"No meetings in the next {days} days."]
