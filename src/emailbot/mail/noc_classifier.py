"""Stage 0 deterministic, zero-token NOC and automated-vs-human classifier.

CRITICAL DESIGN RULE:
Classification runs PER INDIVIDUAL MESSAGE — never by muting an entire thread.
If an automated sender starts a 'Daily SMSC Report' thread and a human boss later
replies inside that same thread, the automated message goes to '3 NOC FYI' while
the boss's reply is classified as HUMAN and immediately promoted to VIP / Act now!
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Literal

from emailbot.config import NocRule, RulesConfig, Settings, VipSenderRule
from emailbot.mail.base import EmailMessage
from emailbot.mail.noc_intelligence import analyze_noc_alert_smart


@dataclass
class Stage0Result:
    kind: Literal["skip_self_or_system", "automated_noc", "human"]
    tier: Literal["act_now", "watch", "fyi", ""] = ""
    rule_name: str = ""
    label: str = ""
    notify_telegram: bool = False
    dedup_key: str = ""
    dedup_minutes: int = 0
    auto_archive: bool = False
    vip_rule: VipSenderRule | None = None
    reason: str = ""
    smart_summary: str = ""
    incident_entity: str = ""


def _pattern_matches(pattern: str, text: str) -> bool:
    if not pattern:
        return True
    if pattern.startswith("re:"):
        return re.search(pattern[3:], text, flags=re.IGNORECASE) is not None
    return pattern.lower() in text.lower()


def _any_pattern_matches(patterns: list[str], text: str) -> bool:
    if not patterns:
        return True
    return any(_pattern_matches(p, text) for p in patterns)


def match_vip_sender(msg: EmailMessage, rules: RulesConfig) -> VipSenderRule | None:
    """Return matching VIP rule if the message sender is a configured VIP."""
    sender = msg.from_email.lower().strip()
    if not sender:
        return None
    domain = sender.split("@", 1)[1] if "@" in sender else ""
    for vip in rules.vip_senders:
        if any(sender == e.lower().strip() for e in vip.emails):
            return vip
        if domain and any(domain == d.lower().strip().lstrip("@") for d in vip.domains):
            return vip
    return None


def _is_automated_sender(msg: EmailMessage, rules: RulesConfig, user_domain: str) -> tuple[bool, str]:
    """Determine if this individual message came from an automated system/mailer.

    Note: Mailing-list headers like List-Id or Precedence: list alone do NOT mark a
    human teammate's email to a group alias (e.g., noc@company.com) as automated!
    """
    from_combined = f"{msg.from_name} <{msg.from_email}> {msg.from_raw}".lower()

    for pat in rules.automated_senders:
        if _pattern_matches(pat, from_combined):
            return True, f"automated_sender:{pat}"

    auto_submitted = msg.header("auto-submitted").strip().lower()
    if auto_submitted and auto_submitted != "no":
        return True, f"header:auto-submitted={auto_submitted}"

    if msg.has_label("CATEGORY_PROMOTIONS") or msg.has_label("CATEGORY_SOCIAL"):
        return True, "gmail_category_promo_or_social"

    # External bulk newsletters with List-Unsubscribe (skip internal company lists!)
    sender_domain = msg.from_email.split("@", 1)[1].lower() if "@" in msg.from_email else ""
    if msg.header("list-unsubscribe") and (not user_domain or sender_domain != user_domain):
        return True, "external_list_unsubscribe"

    precedence = msg.header("precedence").strip().lower()
    if precedence in {"bulk", "junk", "auto_reply"} and (
        not user_domain or sender_domain != user_domain
    ):
        return True, f"external_precedence:{precedence}"

    return False, ""


def _extract_dedup_key(rule: NocRule, msg: EmailMessage) -> str:
    if rule.dedup_key_regex:
        m = re.search(rule.dedup_key_regex, msg.subject, flags=re.IGNORECASE)
        if m:
            captured = (m.group(1) if m.lastindex else m.group(0)).strip().lower()
            captured = re.sub(r"\s+", " ", captured)[:80]
            return f"{rule.name}:{captured}"
    # Default dedup key: rule name + normalized subject (strip dates/numbers/timestamps)
    norm = re.sub(r"\b\d{4}-\d{2}-\d{2}\b", "", msg.subject.lower())
    norm = re.sub(r"\b\d+\b", "#", norm)
    norm = re.sub(r"\s+", " ", norm).strip()[:80]
    return f"{rule.name}:{norm}"


def classify_stage0(
    msg: EmailMessage,
    settings: Settings,
    rules: RulesConfig,
) -> Stage0Result:
    """Classify an incoming message locally using zero LLM tokens."""
    user_email = settings.user_email.lower().strip()
    user_domain = user_email.split("@", 1)[1] if "@" in user_email else ""

    # 1. Never process self-sent, draft, spam, or trashed messages
    if msg.has_label("SENT") or msg.has_label("DRAFT"):
        return Stage0Result(kind="skip_self_or_system", reason="sent_or_draft_label")
    if msg.has_label("SPAM") or msg.has_label("TRASH"):
        return Stage0Result(kind="skip_self_or_system", reason="spam_or_trash_label")
    if user_email and msg.from_email.lower().strip() == user_email:
        return Stage0Result(kind="skip_self_or_system", reason="self_sent_email")

    # 2. VIP senders ALWAYS bypass automated filters (even if replying inside an automated report thread)
    vip_rule = match_vip_sender(msg, rules)
    if vip_rule is not None:
        return Stage0Result(
            kind="human",
            vip_rule=vip_rule,
            reason=f"vip_sender:{vip_rule.name}",
        )

    # 3. Check if this individual message is from an automated sender / newsletter
    is_auto, auto_reason = _is_automated_sender(msg, rules, user_domain)
    if not is_auto:
        return Stage0Result(kind="human", reason="human_sender")

    # 3a. Smart metric-aware NOC parser (0 tokens; overrides static rules when structured metrics exist)
    smart = analyze_noc_alert_smart(msg)
    if smart is not None:
        return Stage0Result(
            kind="automated_noc",
            tier=smart.tier,
            rule_name=smart.rule_name,
            label=settings.label_for_tier(smart.tier),
            notify_telegram=smart.notify_telegram
            if smart.tier != "fyi"
            else settings.telegram_notify_fyi,
            dedup_key=smart.dedup_key,
            dedup_minutes=smart.dedup_minutes,
            auto_archive=(smart.tier == "fyi" and settings.auto_archive_fyi),
            reason=f"{auto_reason};smart={smart.rule_name}",
            smart_summary=smart.summary,
            incident_entity=smart.incident_entity,
        )

    from_combined = f"{msg.from_name} <{msg.from_email}> {msg.from_raw}"
    body_preview = (msg.body_text or msg.snippet or "")[:4000]

    for rule in rules.noc_rules:
        if rule.sender_patterns and not _any_pattern_matches(rule.sender_patterns, from_combined):
            continue
        if rule.subject_patterns and not _any_pattern_matches(rule.subject_patterns, msg.subject):
            continue
        if rule.body_patterns and not _any_pattern_matches(rule.body_patterns, body_preview):
            continue

        label = settings.label_for_tier(rule.tier)
        notify = (
            rule.notify_telegram
            if rule.notify_telegram is not None
            else (
                True
                if rule.tier in {"act_now", "watch"}
                else settings.telegram_notify_fyi
            )
        )
        dedup_minutes = (
            rule.dedup_minutes
            if rule.dedup_minutes > 0
            else (settings.telegram_watch_dedup_minutes if rule.tier == "watch" else 0)
        )
        auto_archive = (
            rule.auto_archive
            if rule.auto_archive is not None
            else (rule.tier == "fyi" and settings.auto_archive_fyi)
        )
        return Stage0Result(
            kind="automated_noc",
            tier=rule.tier,
            rule_name=rule.name,
            label=label,
            notify_telegram=notify,
            dedup_key=_extract_dedup_key(rule, msg),
            dedup_minutes=dedup_minutes,
            auto_archive=auto_archive,
            reason=f"{auto_reason};rule={rule.name}",
        )

    # Unmatched automated sender -> default safely to FYI (0 tokens, no inbox loss unless configured)
    return Stage0Result(
        kind="automated_noc",
        tier="fyi",
        rule_name="unmatched_automated_fyi",
        label=settings.label_for_tier("fyi"),
        notify_telegram=settings.telegram_notify_fyi,
        dedup_key=f"auto_fyi:{msg.from_email.lower()}",
        dedup_minutes=60,
        auto_archive=settings.auto_archive_fyi,
        reason=f"{auto_reason};default_fyi",
    )
