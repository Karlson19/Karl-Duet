"""Zero-token NOC Morning Brief generator (HTML for Telegram + JSON for Flutter API)."""

from __future__ import annotations

import html
import re
from collections import Counter
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from emailbot.config import Settings
from emailbot.db import Database, FollowUpItem, PendingAction, utc_now
from emailbot.engine.rules import DAY_NAMES

KV_LAST_BRIEF_DATE = "last_morning_brief_date"


def _normalize_subject_for_grouping(subject: str) -> str:
    s = re.sub(r"\b\d{4}-\d{2}-\d{2}\b", "", subject)
    s = re.sub(r"#\d+", "#ID", s)
    s = re.sub(r"\s+", " ", s).strip()
    return s[:70] or "(no subject)"


def _esc(val: str) -> str:
    return html.escape(str(val or ""), quote=False)


def _local_now(tz_name: str, now: datetime | None = None) -> datetime:
    utc_dt = now or utc_now()
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=timezone.utc)
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    return utc_dt.astimezone(tz)


def should_fire_morning_brief(
    settings: Settings,
    last_sent_local_date: str | None,
    now: datetime | None = None,
) -> tuple[bool, str]:
    """Return (should_fire, local_date_yyyy_mm_dd)."""
    if not settings.morning_brief_enabled:
        return False, ""
    local_dt = _local_now(settings.timezone, now)
    today_str = local_dt.strftime("%Y-%m-%d")
    if last_sent_local_date == today_str:
        return False, today_str

    days = settings.morning_brief_day_list()
    if days and DAY_NAMES[local_dt.weekday()] not in days:
        return False, today_str

    try:
        hh, mm = [int(x) for x in settings.morning_brief_time.strip().split(":", 1)]
    except (ValueError, IndexError):
        hh, mm = 8, 30

    if (local_dt.hour, local_dt.minute) >= (hh, mm):
        return True, today_str
    return False, today_str


@dataclass
class MorningBriefData:
    generated_at: str
    lookback_hours: int
    total_processed: int
    act_now_groups: list[dict[str, Any]]
    watch_groups: list[dict[str, Any]]
    fyi_count: int
    vip_items: list[dict[str, Any]]
    open_followups: list[dict[str, Any]]
    pending_approvals: list[dict[str, Any]]
    html_text: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "generated_at": self.generated_at,
            "lookback_hours": self.lookback_hours,
            "total_processed": self.total_processed,
            "act_now_groups": self.act_now_groups,
            "watch_groups": self.watch_groups,
            "fyi_count": self.fyi_count,
            "vip_items": self.vip_items,
            "open_followups": self.open_followups,
            "pending_approvals": self.pending_approvals,
        }


async def build_morning_brief(
    settings: Settings,
    db: Database,
    *,
    lookback_hours: int | None = None,
    now: datetime | None = None,
    agenda: list[str] | None = None,
) -> MorningBriefData:
    """Aggregate overnight NOC alerts, VIP acks, open follow-ups, and pending drafts."""
    ts = now or utc_now()
    hours = lookback_hours if lookback_hours is not None else settings.morning_brief_lookback_hours
    since_iso = (ts - timedelta(hours=hours)).isoformat(timespec="seconds")

    rows = await db.list_processed_since(since_iso)
    followups: list[FollowUpItem] = await db.list_open_followups()
    pending: list[PendingAction] = await db.list_open_pending_actions()

    act_counter: Counter[str] = Counter()
    watch_counter: Counter[str] = Counter()
    fyi_count = 0
    vip_items: list[dict[str, Any]] = []

    for r in rows:
        cat = r["category"]
        subj_group = _normalize_subject_for_grouping(r["subject"])
        if cat == "noc_act_now":
            act_counter[subj_group] += 1
        elif cat == "noc_watch":
            watch_counter[subj_group] += 1
        elif cat == "noc_fyi":
            fyi_count += 1
        elif cat == "vip":
            vip_items.append(
                {
                    "sender": r["sender"],
                    "subject": r["subject"],
                    "action_taken": r["action_taken"],
                    "processed_at": r["processed_at"],
                }
            )

    act_groups = [{"subject": k, "count": v} for k, v in act_counter.most_common(10)]
    watch_groups = [{"subject": k, "count": v} for k, v in watch_counter.most_common(10)]
    fu_dicts = [
        {
            "id": f.id,
            "recipient": f.recipient,
            "subject": f.subject,
            "summary": f.summary,
            "acked_at": f.acked_at,
            "status": f.status,
        }
        for f in followups
    ]
    pend_dicts = [
        {
            "id": p.id,
            "kind": p.kind,
            "recipient": p.recipient,
            "subject": p.subject,
            "status": p.status,
        }
        for p in pending
    ]

    local_dt = _local_now(settings.timezone, ts)
    lines: list[str] = [
        f"☀️ <b>NOC Morning Brief</b> ({local_dt.strftime('%a %d %b, %H:%M')} · last {hours}h)",
        f"Processed: <b>{len(rows)}</b> emails ({fyi_count} routine FYI filtered)",
    ]
    today = [a.removeprefix("Today ") for a in (agenda or []) if a.startswith("Today ")]
    if today:
        lines.append("\n📅 <b>Today's Calendar:</b>")
        for a in today[:8]:
            lines.append(f"  • {_esc(a)}")

    if fu_dicts:
        lines.append("\n⏰ <b>Awaiting Your Real Follow-Up:</b>")
        for f in fu_dicts[:6]:
            lines.append(f"  • <b>{_esc(f['recipient'])}</b> — {_esc(f['subject'][:60])}")

    if vip_items:
        lines.append("\n👤 <b>VIP / Boss Activity:</b>")
        for v in vip_items[:6]:
            lines.append(f"  • {_esc(v['sender'])}: {_esc(v['subject'][:55])} (<code>{_esc(v['action_taken'])}</code>)")

    if act_groups:
        lines.append("\n🚨 <b>1 NOC Act Now:</b>")
        for g in act_groups[:8]:
            lines.append(f"  • {_esc(g['subject'])} ×<b>{g['count']}</b>")
    else:
        lines.append("\n🚨 <b>1 NOC Act Now:</b> None")

    if watch_groups:
        lines.append("\n⚠️ <b>2 NOC Watch:</b>")
        for g in watch_groups[:8]:
            lines.append(f"  • {_esc(g['subject'])} ×<b>{g['count']}</b>")
    else:
        lines.append("\n⚠️ <b>2 NOC Watch:</b> None")

    if pend_dicts:
        lines.append(f"\n📝 <b>Open Drafts / Queued Acks:</b> {len(pend_dicts)} (use /pending)")

    return MorningBriefData(
        generated_at=ts.isoformat(timespec="seconds"),
        lookback_hours=hours,
        total_processed=len(rows),
        act_now_groups=act_groups,
        watch_groups=watch_groups,
        fyi_count=fyi_count,
        vip_items=vip_items,
        open_followups=fu_dicts,
        pending_approvals=pend_dicts,
        html_text="\n".join(lines),
    )
