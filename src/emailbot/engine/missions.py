"""Autonomous Watch Missions ('Watch X while I sleep').

Compiles plain-English or voice standing instructions into structured watch missions
and evaluates them with zero LLM tokens on every incoming email and 60s tick.
"""

from __future__ import annotations

import re
import uuid
from datetime import timedelta
from typing import Any

from pydantic import BaseModel, Field

from emailbot.db import utc_now
from emailbot.llm.router import FreeLLMRouter


class CompiledMissionSpec(BaseModel):
    title: str
    trigger_type: str = "keyword_match"  # thread_reply | keyword_match | sender_match | metric_threshold | blast_complete_or_stall
    target_sender: str = ""
    target_keyword: str = ""
    metric_entity: str = ""
    metric_op: str = "<"  # < | >
    metric_value: float = 0.0
    min_hits: int = 1
    action_mode: str = "alert_vip"  # alert_vip | alert_storm | draft_escalation
    escalation_to: str = ""
    duration_hours: float = 12.0


def _try_compile_deterministic(
    instruction: str,
    *,
    thread_id: str = "",
    sender_hint: str = "",
    subject_hint: str = "",
) -> dict[str, Any] | None:
    """Zero-token fast compiler for common NOC watch instructions."""
    text = instruction.strip()
    low = text.lower()

    # Duration extraction (e.g., 'for 4 hours', 'for 30 minutes', 'for 2 days')
    duration_hours = 12.0
    dur_m = re.search(r"\b(?:for|next)\s+(\d+(?:\.\d+)?)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes|d|day|days)\b", low)
    if dur_m:
        val = float(dur_m.group(1))
        unit = dur_m.group(2)
        if unit.startswith("m"):
            duration_hours = max(0.25, val / 60.0)
        elif unit.startswith("d"):
            duration_hours = min(168.0, val * 24.0)
        else:
            duration_hours = min(168.0, val)

    # Hit count extraction ('twice', '2 times', '3 times')
    min_hits = 1
    if "twice" in low or "2 times" in low or "two times" in low:
        min_hits = 2
    else:
        hm = re.search(r"\b(\d+)\s*(?:times|hits|alerts)\b", low)
        if hm:
            min_hits = max(1, min(10, int(hm.group(1))))

    # Action mode
    action_mode = "alert_vip"
    if any(k in low for k in ("draft escalation", "escalat", "draft reply")):
        action_mode = "draft_escalation"
    elif any(k in low for k in ("storm", "outage", "sonar", "loud", "alarm")):
        action_mode = "alert_storm"

    # 1. Watch a specific thread for reply
    if thread_id and any(k in low for k in ("reply", "replies", "respond", "responds", "thread", "updates")):
        who = sender_hint.split("@")[0] if sender_hint else "anyone"
        return {
            "title": f"Watch thread: {subject_hint[:45] or 'Reply watch'}",
            "trigger_type": "thread_reply",
            "target_thread_id": thread_id,
            "target_sender": sender_hint.lower() if any(k in low for k in ("boss", "eric", "sender")) else "",
            "target_keyword": "",
            "metric_entity": "",
            "metric_op": "<",
            "metric_value": 0.0,
            "min_hits": 1,
            "action_mode": action_mode,
            "escalation_to": "",
            "duration_hours": duration_hours if dur_m else 24.0,
            "who_label": who,
        }

    # 2. Blast job watch (e.g., 'watch blast 12345')
    blast_m = re.search(r"\bblast(?:\s+job(?:id)?)?\s*#?([a-z0-9_-]{3,24})\b", low)
    if blast_m and any(k in low for k in ("100%", "finish", "complete", "stall", "done", "watch")):
        jid = blast_m.group(1)
        return {
            "title": f"Watch Blast #{jid} (finish or stall)",
            "trigger_type": "blast_complete_or_stall",
            "target_thread_id": "",
            "target_sender": "",
            "target_keyword": jid,
            "metric_entity": jid,
            "metric_op": ">=",
            "metric_value": 99.5,
            "min_hits": 1,
            "action_mode": "alert_storm" if "stall" in low else action_mode,
            "escalation_to": "",
            "duration_hours": duration_hours,
        }

    # 3. Metric threshold watch (e.g., 'watch GTBank ... below 80%')
    pct_m = re.search(r"\b(below|under|drops?\s+(?:below|under)|<|above|over|>)\s*(\d+(?:\.\d+)?)\s*%", low)
    if pct_m:
        op_word = pct_m.group(1)
        val = float(pct_m.group(2))
        op = ">" if any(w in op_word for w in ("above", "over", ">")) else "<"
        # Extract target entity/bank name
        ent = ""
        for bank in (
            "gtbank", "ecobank", "calbank", "fidelity", "prudential", "firstbank",
            "uba", "republic", "stanbic", "absa", "access", "zenith", "gcb", "mtn", "telecel", "vodafone", "nalopay",
        ):
            if bank in low:
                ent = bank.upper() if len(bank) <= 4 else bank.title()
                break
        if not ent:
            em = re.search(r"watch\s+([a-zA-Z0-9_-]{3,24})", text, flags=re.IGNORECASE)
            ent = em.group(1) if em else "Route"
        return {
            "title": f"Watch {ent} ({op} {val:.0f}%{f' ×{min_hits}' if min_hits > 1 else ''})",
            "trigger_type": "metric_threshold",
            "target_thread_id": "",
            "target_sender": "",
            "target_keyword": ent.lower(),
            "metric_entity": ent,
            "metric_op": op,
            "metric_value": val,
            "min_hits": min_hits,
            "action_mode": action_mode,
            "escalation_to": "",
            "duration_hours": duration_hours,
        }

    return None


async def compile_watch_mission(
    *,
    llm: FreeLLMRouter,
    instruction: str,
    thread_id: str = "",
    sender_hint: str = "",
    subject_hint: str = "",
) -> dict[str, Any]:
    """Compile plain English into a structured watch mission dict ready for SQLite."""
    now = utc_now()
    det = _try_compile_deterministic(
        instruction,
        thread_id=thread_id,
        sender_hint=sender_hint,
        subject_hint=subject_hint,
    )
    if det is not None:
        dur = float(det.pop("duration_hours", 12.0))
        det.pop("who_label", None)
        return {
            "id": f"msn_{uuid.uuid4().hex[:10]}",
            "natural_instruction": instruction.strip(),
            "expires_at": (now + timedelta(hours=dur)).isoformat(timespec="seconds"),
            "status": "active",
            "hit_count": 0,
            "created_at": now.isoformat(timespec="seconds"),
            **det,
        }

    # LLM fallback for complex natural language missions
    sys_prompt = """Convert a NOC engineer's plain-English watch mission into a structured JSON trigger spec.
Valid trigger_type:
- "thread_reply": alert when a reply arrives on the thread
- "sender_match": alert when target_sender sends a new email
- "keyword_match": alert when an email matches target_keyword
- "metric_threshold": alert when a delivery/success % for metric_entity crosses metric_op (< or >) metric_value
- "blast_complete_or_stall": alert when a blast jobid finishes (>=99%) or stalls

Valid action_mode: "alert_vip", "alert_storm", "draft_escalation".

Respond ONLY with valid JSON:
{
  "title": "short 3-6 word mission label",
  "trigger_type": "keyword_match",
  "target_sender": "",
  "target_keyword": "keyword or bank/server name",
  "metric_entity": "",
  "metric_op": "<",
  "metric_value": 0,
  "min_hits": 1,
  "action_mode": "alert_vip",
  "escalation_to": "",
  "duration_hours": 12
}"""
    user_prompt = (
        f"Instruction: {instruction.strip()}\n"
        f"Context thread_id: {thread_id or '(none)'}\n"
        f"Context sender: {sender_hint or '(none)'}\n"
        f"Context subject: {subject_hint or '(none)'}"
    )

    try:
        res = await llm.generate_structured(
            system_prompt=sys_prompt,
            user_prompt=user_prompt,
            response_model=CompiledMissionSpec,
            temperature=0.1,
        )
        spec = res.data
        dur = max(0.5, min(168.0, float(spec.duration_hours or 12.0)))
        return {
            "id": f"msn_{uuid.uuid4().hex[:10]}",
            "title": spec.title.strip()[:80] or instruction.strip()[:60],
            "natural_instruction": instruction.strip(),
            "trigger_type": spec.trigger_type,
            "target_thread_id": thread_id if spec.trigger_type == "thread_reply" else "",
            "target_sender": spec.target_sender.strip().lower(),
            "target_keyword": spec.target_keyword.strip().lower(),
            "metric_entity": spec.metric_entity.strip(),
            "metric_op": spec.metric_op if spec.metric_op in {"<", ">", "<=", ">="} else "<",
            "metric_value": float(spec.metric_value or 0.0),
            "min_hits": max(1, min(10, int(spec.min_hits or 1))),
            "hit_count": 0,
            "action_mode": spec.action_mode if spec.action_mode in {"alert_vip", "alert_storm", "draft_escalation"} else "alert_vip",
            "escalation_to": spec.escalation_to.strip(),
            "expires_at": (now + timedelta(hours=dur)).isoformat(timespec="seconds"),
            "status": "active",
            "created_at": now.isoformat(timespec="seconds"),
        }
    except Exception:
        # Clean keyword fallback
        kw = re.sub(r"\b(watch|alert|wake|ping|notify|me|when|if|for|hours?)\b", "", instruction, flags=re.IGNORECASE).strip()
        kw = re.sub(r"\s+", " ", kw)[:40] or instruction.strip()[:40]
        return {
            "id": f"msn_{uuid.uuid4().hex[:10]}",
            "title": f"Watch: {kw[:50]}",
            "natural_instruction": instruction.strip(),
            "trigger_type": "thread_reply" if thread_id else "keyword_match",
            "target_thread_id": thread_id,
            "target_sender": sender_hint.lower() if not thread_id else "",
            "target_keyword": kw.lower(),
            "metric_entity": "",
            "metric_op": "<",
            "metric_value": 0.0,
            "min_hits": 1,
            "action_mode": "alert_vip",
            "escalation_to": "",
            "expires_at": (now + timedelta(hours=12)).isoformat(timespec="seconds"),
            "status": "active",
            "created_at": now.isoformat(timespec="seconds"),
        }


def _extract_delivery_pct(text: str) -> float | None:
    """Extract a delivery/success percentage from an email body/subject."""
    patterns = [
        r"(?:deliv(?:ered|ery)?|success(?:\s+rate)?|completed?)\s*[:=\-]?\s*(\d{1,3}(?:\.\d+)?)\s*%",
        r"(\d{1,3}(?:\.\d+)?)\s*%\s*(?:deliv(?:ered|ery)?|success|complete)",
    ]
    for pat in patterns:
        m = re.search(pat, text, flags=re.IGNORECASE)
        if m:
            val = float(m.group(1))
            if 0.0 <= val <= 100.0:
                return val
    # Fallback: any percentage in a LOW SUBMIT / DELIVERY REPORT email
    if any(k in text.lower() for k in ("delivery", "submit", "blast")):
        nums = [float(x) for x in re.findall(r"\b(\d{1,3}(?:\.\d+)?)\s*%", text)]
        valid = [v for v in nums if 0.0 <= v <= 100.0]
        if valid:
            return valid[0]
    return None


def evaluate_mission_against_email(
    mission: dict[str, Any],
    *,
    message_id: str,
    thread_id: str,
    sender_email: str,
    subject: str,
    body_text: str,
    user_email: str = "",
) -> tuple[bool, str]:
    """Return (matched, human_reason) for a single active watch mission against an incoming email."""
    if mission.get("status") != "active":
        return False, ""
    if user_email and sender_email.lower() == user_email.lower():
        return False, ""

    ttype = str(mission.get("trigger_type") or "")
    blob = f"{subject}\n{body_text}".lower()
    sender_low = sender_email.lower()

    if ttype == "thread_reply":
        target_tid = str(mission.get("target_thread_id") or "")
        if not target_tid or thread_id != target_tid:
            return False, ""
        target_sender = str(mission.get("target_sender") or "").lower()
        if target_sender and target_sender not in sender_low:
            return False, ""
        return True, f"New reply from {sender_email} on watched thread '{subject[:60]}'"

    if ttype == "sender_match":
        target_sender = str(mission.get("target_sender") or "").lower()
        if target_sender and target_sender in sender_low:
            kw = str(mission.get("target_keyword") or "").lower()
            if not kw or kw in blob:
                return True, f"Email arrived from watched sender {sender_email}: {subject[:60]}"
        return False, ""

    if ttype == "metric_threshold":
        ent = str(mission.get("metric_entity") or mission.get("target_keyword") or "").lower()
        if ent and ent not in blob:
            return False, ""
        pct = _extract_delivery_pct(f"{subject}\n{body_text}")
        if pct is None:
            return False, ""
        op = str(mission.get("metric_op") or "<")
        thresh = float(mission.get("metric_value") or 0.0)
        ok = (
            (op == "<" and pct < thresh)
            or (op == "<=" and pct <= thresh)
            or (op == ">" and pct > thresh)
            or (op == ">=" and pct >= thresh)
        )
        if ok:
            return True, f"{mission.get('metric_entity') or ent} measured {pct:.1f}% ({op} {thresh:.0f}% threshold)"
        return False, ""

    if ttype == "blast_complete_or_stall":
        jid = str(mission.get("metric_entity") or mission.get("target_keyword") or "").lower()
        if jid and jid not in blob:
            return False, ""
        pct = _extract_delivery_pct(f"{subject}\n{body_text}")
        if pct is not None and pct >= 99.0:
            return True, f"Blast #{jid} reached {pct:.1f}% completion!"
        return False, ""

    # Default: keyword_match
    kw = str(mission.get("target_keyword") or "").lower().strip()
    if kw and kw in blob:
        return True, f"Matched watched keyword '{kw}' in '{subject[:65]}'"
    return False, ""
