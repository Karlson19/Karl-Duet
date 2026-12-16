"""Deterministic VIP schedule, directness, and 6-gate auto-ack safety policy."""

from __future__ import annotations

import re
from datetime import datetime, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from emailbot.config import Settings, VipSenderRule
from emailbot.llm.models import VipAckAnalysis
from emailbot.mail.base import EmailMessage

DAY_NAMES = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]


def is_within_schedule(
    active_days: list[str],
    active_hours: str,
    tz_name: str = "UTC",
    now: datetime | None = None,
) -> bool:
    """Check whether current local time falls inside configured active_days and active_hours."""
    utc_dt = now or datetime.now(timezone.utc)
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=timezone.utc)
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    local_dt = utc_dt.astimezone(tz)

    if active_days:
        normalized_days = {d.strip().lower()[:3] for d in active_days if d.strip()}
        today_name = DAY_NAMES[local_dt.weekday()]
        if today_name not in normalized_days:
            return False

    if active_hours and "-" in active_hours:
        try:
            start_s, end_s = [p.strip() for p in active_hours.split("-", 1)]
            sh, sm = [int(x) for x in start_s.split(":", 1)]
            eh, em = [int(x) for x in end_s.split(":", 1)]
            cur_min = local_dt.hour * 60 + local_dt.minute
            start_min = sh * 60 + sm
            end_min = eh * 60 + em
            if start_min <= end_min:
                return start_min <= cur_min <= end_min
            # Overnight window (e.g., 22:00-06:00)
            return cur_min >= start_min or cur_min <= end_min
        except (ValueError, IndexError):
            return True

    return True


def is_user_directly_addressed(
    msg: EmailMessage,
    user_email: str,
    aliases: list[str],
    clean_body: str,
) -> tuple[bool, str]:
    """Verify the user is in To: or explicitly mentioned by name/alias in body or subject."""
    user_lower = user_email.strip().lower()
    if user_lower and any(e.lower() == user_lower for e in msg.to_emails):
        return True, "in_to_header"

    haystack = f"{msg.subject}\n{clean_body}"
    for alias in aliases:
        token = alias.strip()
        if len(token) < 2:
            continue
        if re.search(rf"(?i)(?:@|\b){re.escape(token)}\b", haystack):
            return True, f"mentioned:{token}"

    return False, "not_in_to_or_mentioned"


def evaluate_vip_auto_ack_gates(
    *,
    settings: Settings,
    vip_rule: VipSenderRule,
    msg: EmailMessage,
    clean_body: str,
    analysis: VipAckAnalysis,
    cleaned_ack: str,
    local_injection_signals: list[str],
    prompt_guard_flagged: bool,
    thread_ack_count: int,
    auto_sends_today: int,
    is_paused: bool,
    now: datetime | None = None,
) -> tuple[bool, list[str]]:
    """Enforce all 6 hard guardrails before queuing a delayed VIP auto-ack.

    Any failed gate safely downgrades the email to a Telegram approval draft.
    """
    reasons: list[str] = []

    # Gate 1: Master switches & VIP rule mode
    if settings.dry_run:
        reasons.append("dry_run_enabled")
    if not settings.vip_auto_ack_enabled:
        reasons.append("vip_auto_ack_disabled_in_env")
    if vip_rule.mode != "auto_ack":
        reasons.append(f"vip_rule_mode={vip_rule.mode}")
    if is_paused:
        reasons.append("bot_paused_by_user")

    # Gate 2: Schedule window
    if not is_within_schedule(
        vip_rule.active_days,
        vip_rule.active_hours,
        tz_name=settings.timezone,
        now=now,
    ):
        reasons.append("outside_active_schedule")

    # Gate 3: Direct addressing / @mention check
    if vip_rule.require_direct_or_mention:
        addressed, addr_reason = is_user_directly_addressed(
            msg, settings.user_email, settings.alias_list(), clean_body
        )
        if not addressed:
            reasons.append(addr_reason)

    # Gate 4: Thread ack lock (prevent loops on follow-up messages)
    if thread_ack_count >= vip_rule.max_acks_per_thread:
        reasons.append(f"thread_already_acked({thread_ack_count}/{vip_rule.max_acks_per_thread})")

    # Gate 5: Global daily cap
    if auto_sends_today >= settings.max_auto_sends_per_day:
        reasons.append(f"daily_cap_reached({auto_sends_today}/{settings.max_auto_sends_per_day})")

    # Gate 6: LLM intent, confidence, non-empty reply, and injection checks
    if analysis.injection_detected:
        reasons.append("llm_flagged_injection")
    if local_injection_signals:
        reasons.append("local_injection:" + ",".join(local_injection_signals[:3]))
    if prompt_guard_flagged:
        reasons.append("prompt_guard_flagged")
    if not analysis.safe_to_auto_ack:
        reasons.append(f"llm_marked_unsafe(intent={analysis.intent})")
    if analysis.intent not in {"task_assignment", "fyi_update"}:
        reasons.append(f"intent_requires_human({analysis.intent})")
    if analysis.confidence < settings.ack_confidence_threshold:
        reasons.append(
            f"low_confidence({analysis.confidence:.2f}<{settings.ack_confidence_threshold:.2f})"
        )
    if not cleaned_ack.strip():
        reasons.append("empty_suggested_ack")

    return len(reasons) == 0, reasons
