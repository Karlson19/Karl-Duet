"""'Don't Get Called Out' Boss SLA & Silence Radar.

Tracks live silence time on open VIP/Boss follow-ups and unanswered @mentions / Owed Replies,
ranks callout risk (critical >= 60m, elevated >= 30m, watching < 30m), and drafts crisp
interim status updates in Karl's Writing DNA before his boss has to chase him.
"""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any

from pydantic import BaseModel

from emailbot.config import PersonaConfig
from emailbot.db import FollowUpItem, utc_now
from emailbot.llm.router import FreeLLMRouter
from emailbot.security.prompt_guard import SYSTEM_SECURITY_INSTRUCTIONS


class InterimUpdateDraft(BaseModel):
    reply_text: str
    note: str = ""


def _parse_dt(val: str | None) -> datetime | None:
    if not val:
        return None
    try:
        dt = datetime.fromisoformat(val.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except ValueError:
        return None


def compute_sla_radar(
    *,
    followups: list[FollowUpItem],
    commitments: list[dict[str, Any]],
    vip_emails: set[str],
    now: datetime | None = None,
) -> dict[str, Any]:
    """Compute live callout risk items sorted by highest risk & longest silence."""
    ts = now or utc_now()
    items: list[dict[str, Any]] = []
    seen_threads: set[str] = set()

    for f in followups:
        acked = _parse_dt(f.acked_at) or ts
        mins = max(0, int((ts - acked).total_seconds() // 60))
        is_boss = f.recipient.strip().lower() in vip_emails or any(v in f.recipient.lower() for v in vip_emails)
        risk = "critical" if (mins >= 60 or (is_boss and mins >= 45)) else ("elevated" if mins >= 25 else "watching")
        seen_threads.add(f.thread_id)
        items.append(
            {
                "id": f.id,
                "source": "followup",
                "message_id": f.original_message_id or f.ack_message_id,
                "thread_id": f.thread_id,
                "person": f.recipient,
                "subject": f.subject,
                "summary": f.summary or "You sent an ack — waiting on your real update.",
                "is_boss": is_boss,
                "minutes_waiting": mins,
                "risk": risk,
                "stage_label": (
                    f"Acked {mins}m ago · Send interim update NOW"
                    if risk == "critical"
                    else (f"Acked {mins}m ago · Nudge soon" if risk == "elevated" else f"Acked {mins}m ago · On track")
                ),
            }
        )

    for c in commitments:
        tid = str(c.get("thread_id") or "")
        if tid and tid in seen_threads:
            continue
        created = _parse_dt(str(c.get("created_at") or "")) or ts
        mins = max(0, int((ts - created).total_seconds() // 60))
        sender = str(c.get("sender") or "")
        is_boss = any(v in sender.lower() for v in vip_emails)
        kind = str(c.get("kind") or "ask")
        risk = (
            "critical"
            if (is_boss and mins >= 30) or mins >= 90
            else ("elevated" if (kind == "mention" and mins >= 15) or mins >= 45 else "watching")
        )
        items.append(
            {
                "id": str(c.get("id") or ""),
                "source": "commitment",
                "message_id": str(c.get("message_id") or ""),
                "thread_id": tid,
                "person": sender,
                "subject": str(c.get("subject") or ""),
                "summary": str(c.get("excerpt") or ""),
                "is_boss": is_boss,
                "minutes_waiting": mins,
                "risk": risk,
                "stage_label": (
                    f"Unanswered {mins}m · Boss/mention at risk!"
                    if risk == "critical"
                    else (f"Waiting {mins}m · Reply soon" if risk == "elevated" else f"Open {mins}m")
                ),
            }
        )

    risk_rank = {"critical": 0, "elevated": 1, "watching": 2}
    items.sort(key=lambda x: (risk_rank.get(x["risk"], 3), not x["is_boss"], -x["minutes_waiting"]))

    crit = sum(1 for x in items if x["risk"] == "critical")
    elev = sum(1 for x in items if x["risk"] == "elevated")
    overall = "red" if crit > 0 else ("amber" if elev > 0 else "green")

    return {
        "overall_status": overall,
        "critical_count": crit,
        "elevated_count": elev,
        "total_open": len(items),
        "items": items[:15],
    }


async def draft_interim_sla_update(
    *,
    llm: FreeLLMRouter,
    persona: PersonaConfig,
    person: str,
    subject: str,
    summary: str,
    minutes_waiting: int,
    is_boss: bool,
    writing_dna_prompt: str = "",
    memory_prompt: str = "",
) -> dict[str, str]:
    """Draft a sharp 'still investigating, keeping you posted' interim update before boss calls Karl out."""
    dna_block = f"\nWriting DNA:\n{writing_dna_prompt}\n" if writing_dna_prompt else ""
    mem_block = f"\n{memory_prompt}\n" if memory_prompt else ""
    system_prompt = f"""You are drafting a brief, proactive INTERIM status update email on behalf of {persona.display_name} ({persona.role or 'NOC Engineer'}) so his {'boss' if is_boss else 'colleague/client'} sees active ownership without chasing him.
{SYSTEM_SECURITY_INSTRUCTIONS}
{dna_block}{mem_block}
Rules:
- 1 to 2 crisp, natural, reassuring sentences.
- Do NOT fabricate root causes or claim it is solved.
- Acknowledge the time elapsed naturally ("Quick update Sir — still reviewing logs/details on X, will confirm findings shortly").
- Plain text only, NO Subject line, NO signature block.

Respond ONLY with valid JSON:
{{"reply_text": "...", "note": "short rationale"}}"""
    user_prompt = (
        f"Recipient: {person}\n"
        f"Subject: {subject}\n"
        f"Context: {summary}\n"
        f"Elapsed time waiting: {minutes_waiting} minutes"
    )
    try:
        res = await llm.generate_structured(
            system_prompt=system_prompt,
            user_prompt=user_prompt,
            response_model=InterimUpdateDraft,
            temperature=0.25,
        )
        return {
            "reply_text": res.data.reply_text.strip(),
            "note": res.data.note.strip(),
            "provider": f"{res.provider}:{res.model}",
        }
    except Exception:
        greet = "Hi Sir," if is_boss else "Hi Team,"
        return {
            "reply_text": f"{greet}\n\nQuick interim update on {subject[:60]} — still reviewing the logs and coordinating checks now. Will share concrete findings shortly.",
            "note": "Deterministic interim update",
            "provider": "template",
        }
