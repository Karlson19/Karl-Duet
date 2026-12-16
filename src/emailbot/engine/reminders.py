"""Personal Brain Dump, Natural-Language Timed Reminders, and 1-Tap End-of-Day Wrap-Up."""

from __future__ import annotations

import re
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from emailbot.db import utc_now, utc_now_iso

_REMIND_TRIGGER_RE = re.compile(
    r"^(?:hey\s+jarvis[,:\s]+|jarvis[,:\s]+)?(?:please\s+)?(?:remind\s+me|add\s+task|todo|to-do|don'?t\s+let\s+me\s+forget)\s+(.+)$",
    re.IGNORECASE,
)


def detect_reminder_intent(text: str) -> str | None:
    m = _REMIND_TRIGGER_RE.match((text or "").strip())
    return m.group(1).strip() if m else None


def _local_now(tz_name: str, now: datetime | None = None) -> datetime:
    utc_dt = now or utc_now()
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=timezone.utc)
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    return utc_dt.astimezone(tz)


def parse_natural_task(
    raw_text: str,
    *,
    tz_name: str = "Africa/Accra",
    now: datetime | None = None,
) -> dict[str, Any]:
    """Zero-token natural language parser for personal & work tasks + timed reminders."""
    local_now = _local_now(tz_name, now)
    text = raw_text.strip()
    low = text.lower()
    remind_dt: datetime | None = None

    # 1. 'in 30 minutes' / 'in 2 hours'
    rel_m = re.search(r"\bin\s+(\d+)\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours)\b", low)
    if rel_m:
        qty = int(rel_m.group(1))
        unit = rel_m.group(2)
        delta = timedelta(hours=qty) if unit.startswith("h") else timedelta(minutes=qty)
        remind_dt = local_now + delta

    # 2. Explicit clock time ('at 6 pm', 'at 18:30', 'tomorrow 9 am', 'tonight')
    if remind_dt is None:
        day_offset = 1 if "tomorrow" in low else 0
        # Check weekday mention (e.g. 'friday')
        weekdays = {"monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3, "friday": 4, "saturday": 5, "sunday": 6}
        for wd_name, wd_idx in weekdays.items():
            if re.search(rf"\b{wd_name}\b", low):
                diff = (wd_idx - local_now.weekday()) % 7
                day_offset = diff if diff > 0 else 7
                break

        tm = re.search(r"\b(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", low)
        tm24 = re.search(r"\bat\s+(\d{1,2}):(\d{2})\b", low)
        if tm:
            hh = int(tm.group(1))
            mm = int(tm.group(2) or 0)
            ap = tm.group(3)
            if ap == "pm" and hh < 12:
                hh += 12
            elif ap == "am" and hh == 12:
                hh = 0
            cand = (local_now + timedelta(days=day_offset)).replace(hour=min(23, hh), minute=min(59, mm), second=0, microsecond=0)
            if day_offset == 0 and cand <= local_now:
                cand += timedelta(days=1)
            remind_dt = cand
        elif tm24:
            hh = min(23, int(tm24.group(1)))
            mm = min(59, int(tm24.group(2)))
            cand = (local_now + timedelta(days=day_offset)).replace(hour=hh, minute=mm, second=0, microsecond=0)
            if day_offset == 0 and cand <= local_now:
                cand += timedelta(days=1)
            remind_dt = cand
        elif "tonight" in low:
            cand = local_now.replace(hour=20, minute=0, second=0, microsecond=0)
            if cand <= local_now:
                cand = local_now + timedelta(hours=1)
            remind_dt = cand
        elif day_offset > 0:
            remind_dt = (local_now + timedelta(days=day_offset)).replace(hour=9, minute=0, second=0, microsecond=0)

    # Clean up title phrasing
    title = re.sub(r"^(?:to\s+)", "", text, flags=re.IGNORECASE).strip()
    title = re.sub(
        r"^(?:in\s+\d+\s*(?:m|min|mins|minute|minutes|h|hr|hrs|hour|hours)\s+(?:to\s+)?)",
        "",
        title,
        flags=re.IGNORECASE,
    ).strip()
    title = re.sub(
        r"^(?:(?:tomorrow|tonight)\s+(?:at\s+)?(?:\d{1,2}(?::\d{2})?\s*(?:am|pm)?\s+)?(?:to\s+)?)",
        "",
        title,
        flags=re.IGNORECASE,
    ).strip()
    title = re.sub(
        r"^(?:at\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?\s+(?:to\s+)?)",
        "",
        title,
        flags=re.IGNORECASE,
    ).strip()
    if not title:
        title = text
    title = title[0].upper() + title[1:] if len(title) > 1 else title.upper()

    priority = "high" if any(k in low for k in ("urgent", "asap", "boss", "eric", "critical", "important", "deadline")) else "normal"
    category = (
        "work"
        if any(k in low for k in ("eric", "bash", "courage", "kannel", "smsc", "gtbank", "ecobank", "blast", "noc", "client", "report", "nalo", "server"))
        else "personal"
    )

    remind_iso = remind_dt.astimezone(timezone.utc).isoformat(timespec="seconds") if remind_dt else ""
    return {
        "id": f"tsk_{uuid.uuid4().hex[:10]}",
        "title": title[:160],
        "notes": text if text != title else "",
        "priority": priority,
        "category": category,
        "remind_at": remind_iso,
        "reminded": 0,
        "status": "open",
        "created_at": utc_now_iso(),
        "completed_at": "",
    }


def build_eod_wrapup(
    *,
    today_metrics: dict[str, int],
    incidents: list[dict[str, Any]],
    completed_tasks_today: list[dict[str, Any]],
    open_tasks: list[dict[str, Any]],
    sla_radar: dict[str, Any],
    tz_name: str = "Africa/Accra",
    now: datetime | None = None,
) -> dict[str, Any]:
    """Generate Karl's 1-Tap End-of-Day Personal & NOC Wrap-Up."""
    local_dt = _local_now(tz_name, now)
    act_now = int(today_metrics.get("noc_act_now", 0))
    watch = int(today_metrics.get("noc_watch", 0))
    fyi = int(today_metrics.get("noc_fyi", 0))
    total = act_now + watch + fyi + int(today_metrics.get("vip_emails", 0))
    recovered = sum(1 for i in incidents if i.get("status") in {"recovered", "resolved"})
    active_inc = sum(1 for i in incidents if i.get("status") in {"active", "degraded"})

    carry_lines = [f"• {t['title']}" for t in open_tasks[:5]]
    for s in (sla_radar.get("items") or [])[:3]:
        carry_lines.append(f"• Reply to {s['person']}: {s['subject'][:50]} ({s['minutes_waiting']}m)")

    wa_text = (
        f"*END-OF-DAY WRAP-UP · {local_dt.strftime('%a %d %b')}*\n"
        f"Triaged: *{total}* mails (*{fyi}* noise filtered, *{act_now}* critical)\n"
        f"Incidents: *{recovered}* recovered · *{active_inc}* still active\n"
        f"Personal Tasks Crushed: *{len(completed_tasks_today)}* · Open: *{len(open_tasks)}*\n"
        + ("\n*Carry Over / Watch Tomorrow:*\n" + "\n".join(carry_lines) if carry_lines else "\n✅ Clean slate — zero carry-over!")
    )

    return {
        "date_label": local_dt.strftime("%a %d %b, %H:%M"),
        "triaged_today": total,
        "noise_filtered": fyi,
        "critical_today": act_now,
        "incidents_recovered": recovered,
        "incidents_active": active_inc,
        "tasks_completed_today": len(completed_tasks_today),
        "tasks_open": len(open_tasks),
        "sla_open": int(sla_radar.get("total_open") or 0),
        "carry_over": carry_lines,
        "whatsapp_text": wa_text,
    }
