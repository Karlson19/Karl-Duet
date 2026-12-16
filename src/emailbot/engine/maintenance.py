"""Maintenance Shield & Ops Deadline Calendar.

Auto-extracts scheduled maintenance windows, change freezes, and hard deadlines from incoming
emails, suppresses wake-up pages during active matching maintenance windows, and fires 30m
pre-deadline reminders.
"""

from __future__ import annotations

import hashlib
import re
from datetime import datetime, timedelta, timezone
from typing import Any

from emailbot.db import utc_now

MAINTENANCE_PATTERNS = (
    r"\bscheduled\s+maintenance\b",
    r"\bplanned\s+(?:maintenance|downtime|outage|upgrade)\b",
    r"\bmaintenance\s+(?:window|activity|notice|notification)\b",
    r"\bchange\s+freeze\b",
    r"\bdeployment\s+freeze\b",
    r"\bservice\s+interruption\s+notice\b",
)

DEADLINE_PATTERNS = (
    r"\b(?:deadline|due\s+by|submit\s+before|submit\s+by|kindly\s+share\s+before|revert\s+by|report\s+due)\b",
)

KNOWN_ENTITIES = (
    "MTN",
    "Telecel",
    "Vodafone",
    "AirtelTigo",
    "AT",
    "GTBank",
    "CalBank",
    "Ecobank",
    "Fidelity",
    "Prudential",
    "FirstBank",
    "UBA",
    "Republic",
    "NaloPay",
    "Gekpenya-s13",
    "bulksms-01",
    "Kannel",
    "SMSC",
)


def _detect_entity(text: str) -> str:
    low = text.lower()
    for ent in KNOWN_ENTITIES:
        if re.search(rf"\b{re.escape(ent.lower())}\b", low):
            return ent
    return "General"


def _parse_time_window(text: str, ref_dt: datetime) -> tuple[datetime, datetime]:
    """Best-effort extraction of (starts_at, ends_at) in UTC/GMT from natural email text."""
    # Pattern 1: HH:MM - HH:MM (e.g., '02:00 - 04:00' or '02:00 to 04:00 GMT')
    m = re.search(
        r"\b(\d{1,2}):(\d{2})\s*(?:am|pm|gmt|utc)?\s*(?:-|–|to)\s*(\d{1,2}):(\d{2})\s*(am|pm|gmt|utc)?\b",
        text,
        flags=re.IGNORECASE,
    )
    base_date = ref_dt.date()

    # Check explicit YYYY-MM-DD date in text
    dm = re.search(r"\b(202\d)-(\d{2})-(\d{2})\b", text)
    if dm:
        try:
            base_date = datetime(int(dm.group(1)), int(dm.group(2)), int(dm.group(3)), tzinfo=timezone.utc).date()
        except ValueError:
            pass
    elif "tomorrow" in text.lower():
        base_date = (ref_dt + timedelta(days=1)).date()

    if m:
        sh, sm, eh, em = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))
        ampm = (m.group(5) or "").lower()
        if ampm == "pm" and eh < 12:
            eh += 12
        sh = min(23, max(0, sh))
        eh = min(23, max(0, eh))
        start = datetime(base_date.year, base_date.month, base_date.day, sh, min(59, sm), tzinfo=timezone.utc)
        end = datetime(base_date.year, base_date.month, base_date.day, eh, min(59, em), tzinfo=timezone.utc)
        if end <= start:
            end = end + timedelta(days=1)
        if not dm and start < ref_dt - timedelta(hours=2):
            start += timedelta(days=1)
            end += timedelta(days=1)
        return start, end

    # Pattern 2: single time like 'by 5 PM' or 'before 17:00'
    sm2 = re.search(r"\b(?:by|before|at)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", text, flags=re.IGNORECASE)
    if sm2:
        hh = int(sm2.group(1))
        mm = int(sm2.group(2) or 0)
        ap = sm2.group(3).lower()
        if ap == "pm" and hh < 12:
            hh += 12
        elif ap == "am" and hh == 12:
            hh = 0
        start = datetime(base_date.year, base_date.month, base_date.day, min(23, hh), min(59, mm), tzinfo=timezone.utc)
        if start < ref_dt - timedelta(minutes=30):
            start += timedelta(days=1)
        return start, start + timedelta(hours=1)

    # Default: upcoming 2-hour window starting in 1h (or EOD 17:00)
    if "eod" in text.lower() or "end of day" in text.lower():
        start = datetime(base_date.year, base_date.month, base_date.day, 17, 0, tzinfo=timezone.utc)
        if start < ref_dt:
            start += timedelta(days=1)
        return start, start + timedelta(hours=1)

    start = ref_dt.replace(minute=0, second=0, microsecond=0) + timedelta(hours=1)
    return start, start + timedelta(hours=2)


def extract_ops_event(
    *,
    message_id: str,
    sender: str,
    subject: str,
    body_text: str,
    received_at: datetime | None = None,
) -> dict[str, Any] | None:
    """Zero-token detector for scheduled maintenance windows, freezes, and hard deadlines."""
    blob = f"{subject}\n{body_text[:1800]}"
    low = blob.lower()
    ref = received_at or utc_now()
    if ref.tzinfo is None:
        ref = ref.replace(tzinfo=timezone.utc)

    kind = ""
    if any(re.search(p, low) for p in MAINTENANCE_PATTERNS):
        kind = "freeze" if "freeze" in low else "maintenance"
    elif any(re.search(p, low) for p in DEADLINE_PATTERNS):
        # Skip routine auto-reports
        if any(skip in subject.lower() for skip in ("hourly ", "route performance", "low submit", "high submit")):
            return None
        kind = "deadline"
    else:
        return None

    entity = _detect_entity(blob)
    starts_at, ends_at = _parse_time_window(blob, ref)
    eid = "ops_" + hashlib.sha1(f"{message_id}:{kind}:{entity}".encode()).hexdigest()[:10]
    clean_subj = re.sub(r"^(re|fwd):\s*", "", subject.strip(), flags=re.IGNORECASE)[:80]

    return {
        "id": eid,
        "kind": kind,
        "title": clean_subj or f"{entity} {kind.title()}",
        "entity": entity,
        "starts_at": starts_at.isoformat(timespec="seconds"),
        "ends_at": ends_at.isoformat(timespec="seconds"),
        "silence_alerts": kind in {"maintenance", "freeze"},
        "source_message_id": message_id,
        "sender": sender[:120],
        "notes": re.sub(r"\s+", " ", body_text[:220]).strip(),
        "status": "scheduled",
    }


def match_active_maintenance_shield(
    events: list[dict[str, Any]],
    *,
    subject: str,
    body_text: str,
    now: datetime | None = None,
) -> dict[str, Any] | None:
    """Return the active maintenance event if this alert falls inside a silenced maintenance window."""
    ts = now or utc_now()
    if ts.tzinfo is None:
        ts = ts.replace(tzinfo=timezone.utc)
    blob = f"{subject}\n{body_text[:1200]}".lower()

    for ev in events:
        if ev.get("status") in {"cancelled", "completed"}:
            continue
        if not ev.get("silence_alerts"):
            continue
        if ev.get("kind") not in {"maintenance", "freeze"}:
            continue
        try:
            start = datetime.fromisoformat(str(ev["starts_at"]).replace("Z", "+00:00"))
            end = datetime.fromisoformat(str(ev["ends_at"]).replace("Z", "+00:00"))
            if start.tzinfo is None:
                start = start.replace(tzinfo=timezone.utc)
            if end.tzinfo is None:
                end = end.replace(tzinfo=timezone.utc)
        except (ValueError, KeyError):
            continue
        if not (start <= ts <= end):
            continue

        ent = str(ev.get("entity") or "").strip().lower()
        if ent in {"", "all", "general"} or ent in blob:
            return ev
    return None
