"""Read-only Personal Calendar support via secret iCal (.ics) feed URL.

Works with any Google Calendar ("Secret address in iCal format"), Outlook, or Apple iCloud
calendar without requiring Google Cloud OAuth setup or risking work Gmail tokens.

Security:
- Only accepts https:// public calendar URLs (rejects non-HTTPS and private/loopback SSRF hosts).
- Never logs or returns the secret URL in API responses or error messages.
"""

from __future__ import annotations

import asyncio
import calendar as pycal
import ipaddress
import re
import time
from datetime import date, datetime, timedelta, timezone
from typing import Any
from urllib.parse import urlparse
from zoneinfo import ZoneInfo

import httpx

from emailbot.connections.calendar import CalendarEvent, CalendarUnavailable
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

_ICAL_TTL = 300.0
_MAX_ICS_BYTES = 5 * 1024 * 1024  # 5 MB safety cap
_MAX_RRULE_STEPS = 4000

_WEEKDAY_MAP = {"MO": 0, "TU": 1, "WE": 2, "TH": 3, "FR": 4, "SA": 5, "SU": 6}
_WIN_TZ_MAP = {
    "Greenwich Standard Time": "Africa/Accra",
    "GMT Standard Time": "Europe/London",
    "UTC": "UTC",
    "W. Central Africa Standard Time": "Africa/Lagos",
    "Eastern Standard Time": "America/New_York",
    "Central Standard Time": "America/Chicago",
    "Pacific Standard Time": "America/Los_Angeles",
    "W. Europe Standard Time": "Europe/Berlin",
    "India Standard Time": "Asia/Kolkata",
}
_DURATION_RE = re.compile(
    r"^(?P<sign>[+-])?P(?:(?P<weeks>\d+)W)?(?:(?P<days>\d+)D)?"
    r"(?:T(?:(?P<hours>\d+)H)?(?:(?P<minutes>\d+)M)?(?:(?P<seconds>\d+)S)?)?$"
)


def validate_ical_url(url: str) -> str:
    """Validate that an iCal feed URL is safe HTTPS and non-local (blocks SSRF)."""
    cleaned = (url or "").strip()
    if not cleaned:
        raise ValueError("Calendar iCal URL cannot be empty.")
    if cleaned.lower().startswith("webcal://"):  # how Apple and Outlook share these links
        cleaned = "https://" + cleaned[len("webcal://") :]
    parsed = urlparse(cleaned)
    if parsed.scheme != "https":
        raise ValueError("Calendar iCal URL must start with https://")
    host = (parsed.hostname or "").strip().lower()
    if not host or host in {"localhost", "127.0.0.1", "::1"} or host.endswith(".local"):
        raise ValueError("Calendar iCal URL must point to an external calendar host.")
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved:
            raise ValueError("Calendar iCal URL cannot point to a private IP address.")
    except ValueError as exc:
        if "private IP" in str(exc):
            raise
    return cleaned


def _resolve_tz(tzid: str | None, default_tz: ZoneInfo) -> ZoneInfo:
    if not tzid:
        return default_tz
    cleaned = tzid.strip().strip('"')
    cleaned = _WIN_TZ_MAP.get(cleaned, cleaned)
    try:
        return ZoneInfo(cleaned)
    except Exception:
        return default_tz


def _unescape_ical(text: str) -> str:
    return (
        text.replace("\\n", "\n")
        .replace("\\N", "\n")
        .replace("\\,", ",")
        .replace("\\;", ";")
        .replace("\\\\", "\\")
        .strip()
    )


def _unfold_lines(raw: str) -> list[str]:
    text = raw.replace("\r\n", "\n").replace("\r", "\n")
    out: list[str] = []
    for line in text.split("\n"):
        if line.startswith((" ", "\t")) and out:
            out[-1] += line[1:]
        else:
            out.append(line)
    return out


def _parse_prop(line: str) -> tuple[str, dict[str, str], str] | None:
    if ":" not in line:
        return None
    left, value = line.split(":", 1)
    parts = left.split(";")
    name = parts[0].strip().upper()
    params: dict[str, str] = {}
    for seg in parts[1:]:
        if "=" in seg:
            k, v = seg.split("=", 1)
            params[k.strip().upper()] = v.strip().strip('"')
    return name, params, value.strip()


def _parse_dt(value: str, params: dict[str, str], default_tz: ZoneInfo) -> tuple[datetime | date, bool] | None:
    v = value.strip()
    if not v:
        return None
    is_date = params.get("VALUE", "").upper() == "DATE" or (len(v) == 8 and v.isdigit())
    if is_date:
        try:
            d = date(int(v[0:4]), int(v[4:6]), int(v[6:8]))
            return d, True
        except ValueError:
            return None
    # DateTime: YYYYMMDDTHHMMSS[Z]
    m = re.match(r"^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z)?$", v)
    if not m:
        return None
    yr, mo, dy, hr, mi, sc, zflag = m.groups()
    try:
        if zflag:
            dt = datetime(int(yr), int(mo), int(dy), int(hr), int(mi), int(sc), tzinfo=timezone.utc)
        else:
            tz = _resolve_tz(params.get("TZID"), default_tz)
            dt = datetime(int(yr), int(mo), int(dy), int(hr), int(mi), int(sc), tzinfo=tz)
        return dt, False
    except ValueError:
        return None


def _parse_duration(raw: str) -> timedelta | None:
    m = _DURATION_RE.match((raw or "").strip())
    if not m:
        return None
    sign = -1 if m.group("sign") == "-" else 1
    td = timedelta(
        weeks=int(m.group("weeks") or 0),
        days=int(m.group("days") or 0),
        hours=int(m.group("hours") or 0),
        minutes=int(m.group("minutes") or 0),
        seconds=int(m.group("seconds") or 0),
    )
    return td * sign


def _as_utc_dt(val: datetime | date, default_tz: ZoneInfo) -> datetime:
    if isinstance(val, datetime):
        return val.astimezone(timezone.utc)
    return datetime(val.year, val.month, val.day, tzinfo=default_tz).astimezone(timezone.utc)


def _date_add_months(d: date, months: int, target_day: int | None = None) -> date:
    total = (d.year * 12 + (d.month - 1)) + months
    yr = total // 12
    mo = (total % 12) + 1
    last_day = pycal.monthrange(yr, mo)[1]
    dy = min(target_day or d.day, last_day)
    return date(yr, mo, dy)


def _nth_weekday_in_month(year: int, month: int, weekday: int, nth: int) -> date | None:
    days_in_mo = pycal.monthrange(year, month)[1]
    matches = [date(year, month, d) for d in range(1, days_in_mo + 1) if date(year, month, d).weekday() == weekday]
    if not matches:
        return None
    if nth > 0:
        return matches[nth - 1] if nth <= len(matches) else None
    idx = len(matches) + nth
    return matches[idx] if 0 <= idx < len(matches) else None


def _shift_start(base: datetime | date, all_day: bool, target_day: date) -> datetime | date:
    if all_day:
        return target_day
    assert isinstance(base, datetime)
    return base.replace(year=target_day.year, month=target_day.month, day=target_day.day)


def _expand_rrule(
    base_start: datetime | date,
    duration: timedelta,
    all_day: bool,
    rrule_raw: str,
    window_start: datetime,
    window_end: datetime,
    default_tz: ZoneInfo,
    excluded_keys: set[str],
) -> list[tuple[datetime | date, datetime | date]]:
    parts: dict[str, str] = {}
    for item in rrule_raw.split(";"):
        if "=" in item:
            k, v = item.split("=", 1)
            parts[k.strip().upper()] = v.strip().upper()

    freq = parts.get("FREQ", "")
    if freq not in {"DAILY", "WEEKLY", "MONTHLY", "YEARLY"}:
        return [(base_start, base_start + duration)]

    try:
        interval = max(1, int(parts.get("INTERVAL", "1")))
    except ValueError:
        interval = 1

    max_count: int | None = None
    if "COUNT" in parts:
        try:
            max_count = max(1, int(parts["COUNT"]))
        except ValueError:
            pass

    until_utc: datetime | None = None
    if "UNTIL" in parts:
        parsed_u = _parse_dt(parts["UNTIL"], {}, default_tz)
        if parsed_u is not None:
            u_val, u_all_day = parsed_u
            if u_all_day and isinstance(u_val, date):
                until_utc = datetime(u_val.year, u_val.month, u_val.day, 23, 59, 59, tzinfo=default_tz).astimezone(
                    timezone.utc
                )
            else:
                until_utc = _as_utc_dt(u_val, default_tz)

    byday_raw = [x.strip() for x in parts.get("BYDAY", "").split(",") if x.strip()]
    bysetpos = [int(x) for x in parts.get("BYSETPOS", "").split(",") if x.strip().lstrip("+-").isdigit()]
    bymonthday_raw = [int(x) for x in parts.get("BYMONTHDAY", "").split(",") if x.strip().lstrip("-").isdigit()]

    win_start_utc = window_start.astimezone(timezone.utc)
    win_end_utc = window_end.astimezone(timezone.utc)
    base_day = base_start if all_day else base_start.date()  # type: ignore[union-attr]
    assert isinstance(base_day, date)

    results: list[tuple[datetime | date, datetime | date]] = []
    emitted = 0

    def _consider(cand_day: date) -> bool:
        """Returns False if we passed COUNT or UNTIL/window_end."""
        nonlocal emitted
        if cand_day < base_day:
            return True
        cand_start = _shift_start(base_start, all_day, cand_day)
        cand_start_utc = _as_utc_dt(cand_start, default_tz)
        if until_utc is not None and cand_start_utc > until_utc:
            return False
        emitted += 1
        if max_count is not None and emitted > max_count:
            return False
        if cand_start_utc > win_end_utc:
            return False
        cand_end = cand_start + duration
        cand_end_utc = _as_utc_dt(cand_end, default_tz)
        ex_key = cand_day.isoformat() if all_day else cand_start_utc.strftime("%Y%m%dT%H%M%SZ")
        if ex_key not in excluded_keys and cand_day.isoformat() not in excluded_keys:
            if cand_end_utc >= win_start_utc and cand_start_utc < win_end_utc:
                results.append((cand_start, cand_end))
        return True

    if freq == "DAILY":
        # Fast-forward close to window_start if no COUNT limit
        step = 0
        if max_count is None:
            gap_days = (win_start_utc.date() - base_day).days - 2
            if gap_days > 0:
                step = (gap_days // interval) * interval
        for _ in range(_MAX_RRULE_STEPS):
            if not _consider(base_day + timedelta(days=step)):
                break
            step += interval

    elif freq == "WEEKLY":
        weekdays = sorted({_WEEKDAY_MAP[d[-2:]] for d in byday_raw if d[-2:] in _WEEKDAY_MAP}) or [base_day.weekday()]
        week_monday = base_day - timedelta(days=base_day.weekday())
        week_idx = 0
        if max_count is None:
            gap_weeks = (win_start_utc.date() - week_monday).days // 7 - 2
            if gap_weeks > 0:
                week_idx = (gap_weeks // interval) * interval
        for _ in range(_MAX_RRULE_STEPS):
            cur_monday = week_monday + timedelta(weeks=week_idx)
            stop = False
            for wd in weekdays:
                if not _consider(cur_monday + timedelta(days=wd)):
                    stop = True
                    break
            if stop:
                break
            week_idx += interval

    elif freq == "MONTHLY":
        month_idx = 0
        if max_count is None:
            gap_months = (win_start_utc.year - base_day.year) * 12 + (win_start_utc.month - base_day.month) - 2
            if gap_months > 0:
                month_idx = (gap_months // interval) * interval
        for _ in range(_MAX_RRULE_STEPS):
            anchor = _date_add_months(base_day, month_idx, target_day=1)
            cands: list[date] = []
            if byday_raw:
                for token in byday_raw:
                    m = re.match(r"^([+-]?\d)?(MO|TU|WE|TH|FR|SA|SU)$", token)
                    if not m:
                        continue
                    nth_s, wd_s = m.groups()
                    wd = _WEEKDAY_MAP[wd_s]
                    if nth_s:
                        d_hit = _nth_weekday_in_month(anchor.year, anchor.month, wd, int(nth_s))
                        if d_hit:
                            cands.append(d_hit)
                    else:
                        dim = pycal.monthrange(anchor.year, anchor.month)[1]
                        cands.extend(
                            date(anchor.year, anchor.month, d)
                            for d in range(1, dim + 1)
                            if date(anchor.year, anchor.month, d).weekday() == wd
                        )
            elif bymonthday_raw:
                dim = pycal.monthrange(anchor.year, anchor.month)[1]
                for md in bymonthday_raw:
                    day_num = md if md > 0 else dim + 1 + md
                    if 1 <= day_num <= dim:
                        cands.append(date(anchor.year, anchor.month, day_num))
            else:
                dim = pycal.monthrange(anchor.year, anchor.month)[1]
                if base_day.day <= dim:
                    cands.append(date(anchor.year, anchor.month, base_day.day))
            cands = sorted(set(cands))
            if bysetpos:  # "last weekday of the month" = all weekdays, then keep position -1
                cands = sorted({cands[p - 1 if p > 0 else p] for p in bysetpos if p and abs(p) <= len(cands)})
            stop = False
            for cd in cands:
                if not _consider(cd):
                    stop = True
                    break
            if stop:
                break
            month_idx += interval

    elif freq == "YEARLY":
        year_idx = 0
        if max_count is None:
            gap_years = (win_start_utc.year - base_day.year) - 1
            if gap_years > 0:
                year_idx = (gap_years // interval) * interval
        for _ in range(200):
            yr = base_day.year + year_idx
            dim = pycal.monthrange(yr, base_day.month)[1]
            cd = date(yr, base_day.month, min(base_day.day, dim))
            if not _consider(cd):
                break
            year_idx += interval

    return results


def parse_ical_events(
    ics_text: str,
    window_start: datetime,
    window_end: datetime,
    tz: ZoneInfo,
) -> list[CalendarEvent]:
    """Parse VEVENT entries from an iCalendar (.ics) string within [window_start, window_end)."""
    if "BEGIN:VCALENDAR" not in ics_text.upper():
        raise ValueError("URL did not return a valid iCalendar (.ics) feed.")

    lines = _unfold_lines(ics_text)
    raw_events: list[dict[str, Any]] = []
    cur: dict[str, Any] | None = None
    in_alarm = False

    for line in lines:
        upper = line.strip().upper()
        if upper == "BEGIN:VALARM":
            in_alarm = True
            continue
        if upper == "END:VALARM":
            in_alarm = False
            continue
        if in_alarm:
            continue
        if upper == "BEGIN:VEVENT":
            cur = {"exdates": []}
            continue
        if upper == "END:VEVENT":
            if cur is not None:
                raw_events.append(cur)
                cur = None
            continue
        if cur is None:
            continue

        parsed = _parse_prop(line)
        if not parsed:
            continue
        name, params, val = parsed
        if name == "UID":
            cur["uid"] = val
        elif name == "SUMMARY":
            cur["summary"] = _unescape_ical(val)
        elif name == "LOCATION":
            cur["location"] = _unescape_ical(val)
        elif name == "STATUS":
            cur["status"] = val.upper()
        elif name == "DTSTART":
            cur["dtstart"] = (val, params)
        elif name == "DTEND":
            cur["dtend"] = (val, params)
        elif name == "DURATION":
            cur["duration"] = val
        elif name == "RRULE":
            cur["rrule"] = val
        elif name == "RECURRENCE-ID":
            cur["recurrence_id"] = (val, params)
        elif name == "EXDATE":
            for part in val.split(","):
                if part.strip():
                    cur["exdates"].append((part.strip(), params))

    # Track recurrence-id overrides by UID so parent RRULE doesn't duplicate moved/cancelled instances
    overrides_by_uid: dict[str, set[str]] = {}
    for ev in raw_events:
        uid = ev.get("uid")
        rec = ev.get("recurrence_id")
        if uid and rec:
            p = _parse_dt(rec[0], rec[1], tz)
            if p:
                val, is_all_day = p
                key = val.isoformat() if is_all_day else _as_utc_dt(val, tz).strftime("%Y%m%dT%H%M%SZ")
                overrides_by_uid.setdefault(uid, set()).add(key)

    win_start_utc = window_start.astimezone(timezone.utc)
    win_end_utc = window_end.astimezone(timezone.utc)
    events: list[CalendarEvent] = []

    def _add(ev: dict[str, Any]) -> None:
        if ev.get("status") == "CANCELLED":
            return
        dtstart_raw = ev.get("dtstart")
        if not dtstart_raw:
            return
        parsed_start = _parse_dt(dtstart_raw[0], dtstart_raw[1], tz)
        if not parsed_start:
            return
        start_val, all_day = parsed_start

        if ev.get("dtend"):
            parsed_end = _parse_dt(ev["dtend"][0], ev["dtend"][1], tz)
            end_val = parsed_end[0] if parsed_end else start_val
        elif ev.get("duration"):
            dur = _parse_duration(ev["duration"]) or (timedelta(days=1) if all_day else timedelta(hours=1))
            end_val = start_val + dur
        else:
            end_val = start_val + (timedelta(days=1) if all_day else timedelta(hours=1))

        # Compute event duration
        if isinstance(start_val, datetime) != isinstance(end_val, datetime):
            # Some exporters end a timed event with a bare date (or the reverse)
            end_val = start_val + (timedelta(days=1) if all_day else timedelta(hours=1))
        if all_day:
            assert isinstance(start_val, date) and isinstance(end_val, date)
            duration = max(timedelta(days=1), end_val - start_val)
        else:
            assert isinstance(start_val, datetime) and isinstance(end_val, datetime)
            duration = max(timedelta(minutes=1), end_val - start_val)

        title = ev.get("summary") or "(no title)"
        location = ev.get("location") or ""

        if ev.get("rrule"):
            excluded: set[str] = set(overrides_by_uid.get(ev.get("uid", ""), set()))
            for ex_v, ex_p in ev.get("exdates") or []:
                pe = _parse_dt(ex_v, ex_p, tz)
                if pe:
                    ev_val, ev_all_day = pe
                    # Timed events go by exact instant: in our timezone an evening call in New York falls
                    # on the next date, and excluding that date would hide the following day's call.
                    excluded.add(ev_val.isoformat() if ev_all_day else _as_utc_dt(ev_val, tz).strftime("%Y%m%dT%H%M%SZ"))
            for inst_start, inst_end in _expand_rrule(
                start_val, duration, all_day, ev["rrule"], window_start, window_end, tz, excluded
            ):
                events.append(
                    CalendarEvent(title=title, start=inst_start, end=inst_end, all_day=all_day, location=location)
                )
        else:
            s_utc = _as_utc_dt(start_val, tz)
            e_utc = _as_utc_dt(end_val, tz)
            if e_utc > win_start_utc and s_utc < win_end_utc:
                events.append(
                    CalendarEvent(title=title, start=start_val, end=end_val, all_day=all_day, location=location)
                )

    for raw_ev in raw_events:
        try:
            _add(raw_ev)
        except Exception as exc:  # one broken event must not hide the rest of the calendar
            log.warning("ical_event_skipped", error=type(exc).__name__)

    events.sort(key=lambda e: _as_utc_dt(e.start, tz))
    return events


class ICalCalendar:
    """Async cached fetcher & parser for a personal secret iCal (.ics) feed URL."""

    def __init__(self, timezone_name: str, *, http_factory: Any = None) -> None:
        try:
            self.tz = ZoneInfo(timezone_name)
        except Exception:
            self.tz = ZoneInfo("UTC")
        self._http_factory = http_factory or (lambda: httpx.AsyncClient(timeout=15.0, follow_redirects=True))
        self._raw_cache: tuple[float, str, str] | None = None  # (monotonic, url, ics_text)

    def invalidate(self) -> None:
        self._raw_cache = None

    async def fetch_raw(self, url: str, *, force: bool = False) -> str:
        valid_url = validate_ical_url(url)
        if (
            not force
            and self._raw_cache is not None
            and self._raw_cache[1] == valid_url
            and time.monotonic() - self._raw_cache[0] < _ICAL_TTL
        ):
            return self._raw_cache[2]
        try:
            async with self._http_factory() as client:
                resp = await client.get(valid_url, headers={"User-Agent": "KarlDuet/1.0"})
            if resp.status_code != 200:
                log.warning("ical_fetch_http_error", status=resp.status_code)
                raise CalendarUnavailable("error")
            text = resp.text
            if len(text.encode("utf-8", errors="ignore")) > _MAX_ICS_BYTES:
                raise CalendarUnavailable("error")
            if "BEGIN:VCALENDAR" not in text.upper():
                raise ValueError("The URL did not return a valid iCal (.ics) calendar.")
        except CalendarUnavailable:
            raise
        except ValueError:
            raise
        except Exception as exc:
            log.warning("ical_fetch_failed", error=type(exc).__name__)
            raise CalendarUnavailable("error") from exc
        self._raw_cache = (time.monotonic(), valid_url, text)
        return text

    async def events_between(
        self,
        url: str,
        start: datetime,
        end: datetime,
        *,
        limit: int = 40,
        force: bool = False,
    ) -> list[CalendarEvent]:
        raw = await self.fetch_raw(url, force=force)
        # Years of events take a while to walk through; keep the bot responsive meanwhile
        events = await asyncio.to_thread(parse_ical_events, raw, start, end, self.tz)
        return events[:limit]
