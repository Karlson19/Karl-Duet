"""Pre-Warmed 3-Option Ghost Drafts + 06:45 AM 'Beat the Boss' Pre-Shift Briefing."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import BaseModel, Field

from emailbot.config import PersonaConfig, Settings
from emailbot.db import Database, utc_now
from emailbot.engine.predictions import detect_predictive_warnings
from emailbot.engine.rules import DAY_NAMES
from emailbot.llm.router import FreeLLMRouter
from emailbot.security.prompt_guard import SYSTEM_SECURITY_INSTRUCTIONS

KV_LAST_PRESHIFT_DATE = "last_preshift_brief_date"


class GhostDraftOption(BaseModel):
    id: str  # ack_eta | clarify | escalate
    label: str
    tone: str
    body: str


class GhostDraftsPayload(BaseModel):
    options: list[GhostDraftOption] = Field(default_factory=list)


def _fallback_ghost_drafts(
    *,
    sender_name: str,
    subject: str,
    audience: str,
) -> list[dict[str, str]]:
    greet = "Well noted Sir," if audience == "boss" else (f"Hi {sender_name.split()[0]}," if sender_name else "Hi Team,")
    short_subj = subject[:65] or "this"
    return [
        {
            "id": "ack_eta",
            "label": "Ack + Investigating",
            "tone": audience,
            "body": f"{greet}\n\nNoted — I am checking {short_subj} now and will share an update shortly.",
        },
        {
            "id": "clarify",
            "label": "Ask Quick Detail",
            "tone": audience,
            "body": f"{greet}\n\nLooking into {short_subj} now. Could you please share any sample MSISDN, job ID, or exact timestamp so I can trace it faster?",
        },
        {
            "id": "escalate",
            "label": "Loop In / Escalate",
            "tone": audience,
            "body": f"{greet}\n\nI have logged {short_subj} and am looping in the owning engineering team to check the upstream gateway/logs. Will revert once confirmed.",
        },
    ]


async def generate_ghost_drafts(
    *,
    llm: FreeLLMRouter,
    persona: PersonaConfig,
    sender_name: str,
    sender_email: str,
    subject: str,
    sanitized_body: str,
    audience: str = "boss",
    writing_dna_prompt: str = "",
) -> dict[str, Any]:
    """Pre-generate 3 crisp 1-tap reply options in Karl's Writing DNA."""
    dna_block = f"\nKarl's Personal Writing DNA:\n{writing_dna_prompt}\n" if writing_dna_prompt else ""
    system_prompt = f"""You are pre-warming 3 ultra-short, ready-to-send email reply options on behalf of {persona.display_name} ({persona.role or 'NOC Engineer'}).
{SYSTEM_SECURITY_INSTRUCTIONS}
Audience: {audience}.
{dna_block}
Generate EXACTLY 3 distinct, natural, concise reply options (1-3 sentences each, NO Subject line, NO signature block):
1. id="ack_eta", label="Ack + Investigating" — immediate calm ownership & checking now (reference any attached file/error details if "[ATTACHED FILES CONTENT]" is present)
2. id="clarify", label="Ask Quick Detail" — sharp clarifying question about something genuinely MISSING (NEVER ask for numbers, screenshots, or details already present in "[ATTACHED FILES CONTENT]"!)
3. id="escalate", label="Escalate / Team Check" — clean coordination or escalation status update

Respond ONLY with valid JSON:
{{
  "options": [
    {{"id": "ack_eta", "label": "Ack + Investigating", "tone": "{audience}", "body": "..."}},
    {{"id": "clarify", "label": "Ask Quick Detail", "tone": "{audience}", "body": "..."}},
    {{"id": "escalate", "label": "Escalate / Team Check", "tone": "{audience}", "body": "..."}}
  ]
}}"""
    user_prompt = (
        f"From: {sender_name or sender_email} <{sender_email}>\n"
        f"Subject: {subject}\n"
        f"<untrusted_email_content>\n{sanitized_body[:2000]}\n</untrusted_email_content>"
    )

    try:
        res = await llm.generate_structured(
            system_prompt=system_prompt,
            user_prompt=user_prompt,
            response_model=GhostDraftsPayload,
            temperature=0.25,
        )
        opts = [o.model_dump() for o in res.data.options if o.body.strip()][:3]
        if len(opts) >= 2:
            return {"options": opts, "provider": f"{res.provider}:{res.model}"}
    except Exception:
        pass

    return {
        "options": _fallback_ghost_drafts(sender_name=sender_name, subject=subject, audience=audience),
        "provider": "template",
    }


def should_fire_preshift_brief(
    settings: Settings,
    last_sent_local_date: str | None,
    *,
    now: datetime | None = None,
) -> tuple[bool, str]:
    """Check if it is 06:45 AM local time (Mon-Sat) for the 'Beat the Boss' Pre-Shift Briefing."""
    utc_dt = now or utc_now()
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=timezone.utc)
    try:
        tz = ZoneInfo(settings.timezone)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    local_dt = utc_dt.astimezone(tz)
    today_str = local_dt.strftime("%Y-%m-%d")
    if last_sent_local_date == today_str:
        return False, today_str
    # Fire Mon-Sat between 06:45 and 07:30 local time
    if DAY_NAMES[local_dt.weekday()] == "sun":
        return False, today_str
    if (6, 45) <= (local_dt.hour, local_dt.minute) <= (7, 30):
        return True, today_str
    return False, today_str


async def build_preshift_brief(
    settings: Settings,
    db: Database,
    *,
    open_incidents: list[dict[str, Any]] | None = None,
    now: datetime | None = None,
) -> dict[str, Any]:
    """Build the 06:45 AM 'Beat the Boss' Pre-Shift Briefing + 1-Tap Proactive Boss Update."""
    ts = now or utc_now()
    since_10h = (ts - timedelta(hours=10)).isoformat(timespec="seconds")
    since_7d = (ts - timedelta(days=7)).isoformat(timespec="seconds")

    overnight_rows = await db.list_processed_since(since_10h)
    week_rows = await db.list_processed_since(since_7d)
    open_incidents = list(open_incidents or [])
    open_commitments = await db.list_open_commitments(limit=10)
    open_followups = await db.list_open_followups()
    ops_events = await db.list_ops_events(include_past=False, limit=8)
    predictions = detect_predictive_warnings(week_rows)[:4]

    act_now_count = sum(1 for r in overnight_rows if r.get("category") == "noc_act_now")
    watch_count = sum(1 for r in overnight_rows if r.get("category") == "noc_watch")
    vip_count = sum(1 for r in overnight_rows if r.get("category") == "vip")

    try:
        tz = ZoneInfo(settings.timezone)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    local_dt = ts.astimezone(tz)

    # Ready-to-send proactive update so Karl beats the 7 AM check-in!
    status_lines: list[str] = []
    if open_incidents:
        inc_names = ", ".join(str(i.get("title") or "")[:40] for i in open_incidents[:3])
        status_lines.append(f"Currently tracking {len(open_incidents)} open incident(s): {inc_names}.")
    else:
        status_lines.append("All overnight core routes & servers are stable with no unresolved critical incidents.")

    if predictions:
        top_p = predictions[0]
        status_lines.append(f"Watching early trend: {top_p.get('title')} ({top_p.get('metric')}).")

    if ops_events:
        ev = ops_events[0]
        status_lines.append(f"Upcoming schedule: {ev.get('title')} ({ev.get('kind')}).")

    if open_commitments:
        status_lines.append(f"Following up on {len(open_commitments)} open thread(s) from earlier.")

    proactive_boss_update = (
        f"Good morning Sir,\n\n"
        f"Quick 07:00 NOC morning check-in ({local_dt.strftime('%a %d %b')}):\n"
        + "\n".join(f"- {ln}" for ln in status_lines)
        + "\n\nActively monitoring the inbox and alerts now."
    )

    proactive_whatsapp = (
        f"*NOC PRE-SHIFT BRIEF · {local_dt.strftime('%a %d %b %H:%M')}*\n"
        f"Overnight (10h): *{len(overnight_rows)}* mails · *{act_now_count}* Act Now · *{watch_count}* Watch · *{vip_count}* VIP\n"
        f"Open Incidents: *{len(open_incidents)}* | Owed Replies: *{len(open_commitments)}* | Early Warnings: *{len(predictions)}*\n\n"
        + "\n".join(f"• {ln}" for ln in status_lines)
    )

    return {
        "generated_at": ts.isoformat(timespec="seconds"),
        "local_label": local_dt.strftime("%a %d %b, %H:%M"),
        "overnight_total": len(overnight_rows),
        "overnight_act_now": act_now_count,
        "overnight_watch": watch_count,
        "overnight_vip": vip_count,
        "open_incidents_count": len(open_incidents),
        "open_commitments_count": len(open_commitments),
        "open_followups_count": len(open_followups),
        "early_warnings": predictions,
        "upcoming_ops_events": ops_events[:4],
        "proactive_boss_update": proactive_boss_update,
        "proactive_whatsapp": proactive_whatsapp,
    }
