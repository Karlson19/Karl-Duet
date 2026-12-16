"""Plain-English Rule Builder + 100-Email Dry-Run Simulator + Smart Escalation Router."""

from __future__ import annotations

import re
from collections import Counter
from typing import Any, Literal

from pydantic import BaseModel, Field


class ProposedNocRulePayload(BaseModel):
    name: str = Field(min_length=2, max_length=60)
    tier: Literal["act_now", "watch", "fyi"] = "watch"
    sender_patterns: list[str] = Field(default_factory=list)
    subject_patterns: list[str] = Field(default_factory=list)
    body_patterns: list[str] = Field(default_factory=list)
    notify_telegram: bool | None = None
    dedup_minutes: int = Field(default=15, ge=0, le=1440)
    auto_archive: bool | None = None


class ProposedVipRulePayload(BaseModel):
    name: str = Field(min_length=2, max_length=60)
    emails: list[str] = Field(default_factory=list)
    domains: list[str] = Field(default_factory=list)
    mode: Literal["auto_ack", "ask_first", "draft_only"] = "ask_first"
    instructions: str = Field(
        default="Acknowledge promptly and concisely in 1-2 natural sentences.",
        max_length=500,
    )


class RuleProposalLLM(BaseModel):
    """Structured LLM output compiling plain English into a safe Karl Duet rule."""

    rule_kind: Literal["noc_rule", "vip_sender"] = "noc_rule"
    explanation: str = Field(min_length=3, max_length=400)
    noc_rule: ProposedNocRulePayload | None = None
    vip_sender: ProposedVipRulePayload | None = None


def build_rule_proposal_prompts(
    *,
    instruction: str,
    existing_rule_names: list[str],
) -> tuple[str, str]:
    system_prompt = """You compile plain-English email triage instructions into a validated Karl Duet rule JSON object.
Karl Duet has two rule types:
1. "noc_rule": Matches automated alerts/reports/emails by substring or regex ("re:...") on sender_patterns, subject_patterns, or body_patterns, and routes them to tier "act_now" (1 NOC Act now), "watch" (2 NOC Watch), or "fyi" (3 NOC FYI).
   - Use simple lowercase substring patterns whenever possible (e.g. ["FirstBankGH"], ["USSD THRESHOLD"]). Only use "re:..." if needed.
   - Set dedup_minutes to 15-60 for noisy watch/act_now alerts, or 0 for fyi.
   - Set notify_telegram=false when user says mute/silent/ignore/fyi; true when user says alert/promote/urgent/act_now.
   - Give a clean snake_case name (e.g. "firstbank_act_now").
2. "vip_sender": When user asks to add a VIP person/boss/client email or domain.

Respond ONLY with valid JSON:
{
  "rule_kind": "noc_rule",
  "explanation": "1-sentence plain English summary of what this rule will do",
  "noc_rule": {
    "name": "rule_snake_name",
    "tier": "act_now",
    "sender_patterns": [],
    "subject_patterns": ["keyword"],
    "body_patterns": [],
    "notify_telegram": true,
    "dedup_minutes": 15,
    "auto_archive": null
  },
  "vip_sender": null
}"""
    user_prompt = (
        f"Existing rule names (avoid duplicates unless updating): {', '.join(existing_rule_names[:20])}\n\n"
        f"User plain-English instruction:\n{instruction.strip()}"
    )
    return system_prompt, user_prompt


def _pattern_matches(pattern: str, text: str) -> bool:
    if not pattern:
        return True
    if pattern.startswith("re:"):
        try:
            return re.search(pattern[3:], text, flags=re.IGNORECASE) is not None
        except re.error:
            return False
    return pattern.lower() in (text or "").lower()


def _any_matches(patterns: list[str], text: str) -> bool:
    if not patterns:
        return True
    return any(_pattern_matches(p, text) for p in patterns)


def simulate_rule_against_history(
    proposal: dict[str, Any],
    history_rows: list[dict[str, Any]],
) -> dict[str, Any]:
    """Dry-run a proposed rule against recent real processed_messages rows (0 LLM tokens)."""
    kind = str(proposal.get("rule_kind") or "noc_rule")
    matched: list[dict[str, Any]] = []
    transitions: Counter[str] = Counter()
    changed_count = 0

    if kind == "noc_rule":
        rule = proposal.get("noc_rule") or {}
        sender_pats = list(rule.get("sender_patterns") or [])
        subj_pats = list(rule.get("subject_patterns") or [])
        body_pats = list(rule.get("body_patterns") or [])
        new_cat = f"noc_{rule.get('tier', 'watch')}"

        for row in history_rows:
            sender = str(row.get("sender") or "")
            subj = str(row.get("subject") or "")
            summ = str(row.get("summary") or "")
            old_cat = str(row.get("category") or "unknown")

            if sender_pats and not _any_matches(sender_pats, sender):
                continue
            if subj_pats and not _any_matches(subj_pats, subj):
                continue
            if body_pats and not _any_matches(body_pats, f"{subj} {summ}"):
                continue
            if not sender_pats and not subj_pats and not body_pats:
                continue

            changed = old_cat != new_cat
            if changed:
                changed_count += 1
            transitions[f"{old_cat} → {new_cat}"] += 1
            matched.append(
                {
                    "message_id": str(row.get("message_id") or ""),
                    "subject": subj[:90],
                    "sender": sender[:50],
                    "old_tier": old_cat,
                    "new_tier": new_cat,
                    "changed": changed,
                }
            )
    else:
        vip = proposal.get("vip_sender") or {}
        emails = [e.strip().lower() for e in (vip.get("emails") or []) if e.strip()]
        domains = [d.strip().lower().lstrip("@") for d in (vip.get("domains") or []) if d.strip()]
        for row in history_rows:
            sender = str(row.get("sender") or "").lower()
            old_cat = str(row.get("category") or "unknown")
            hit = any(e in sender for e in emails) or any(f"@{d}" in sender for d in domains)
            if not hit:
                continue
            changed = old_cat != "vip"
            if changed:
                changed_count += 1
            transitions[f"{old_cat} → vip"] += 1
            matched.append(
                {
                    "message_id": str(row.get("message_id") or ""),
                    "subject": str(row.get("subject") or "")[:90],
                    "sender": str(row.get("sender") or "")[:50],
                    "old_tier": old_cat,
                    "new_tier": "vip",
                    "changed": changed,
                }
            )

    return {
        "total_scanned": len(history_rows),
        "matched_count": len(matched),
        "changed_count": changed_count,
        "transitions": dict(transitions.most_common(6)),
        "samples": matched[:8],
    }


def match_escalation_route(
    *,
    subject: str,
    clean_body: str,
    entities: list[dict[str, str]],
    routes: list[dict[str, Any]],
    whatsapp_text: str = "",
) -> dict[str, Any] | None:
    """Match an email to the best team escalation route and pre-build a crisp escalation brief."""
    if not routes:
        return None
    ent_str = " ".join(e.get("value", "") for e in entities)
    hay = f"{subject} {clean_body[:1500]} {ent_str}".lower()

    best_route: dict[str, Any] | None = None
    best_score = 0
    matched_kws: list[str] = []

    for r in routes:
        kws = [k.strip().lower() for k in str(r.get("keywords") or "").split(",") if k.strip()]
        hits = [k for k in kws if k in hay]
        if len(hits) > best_score:
            best_score = len(hits)
            best_route = r
            matched_kws = hits

    if best_route is None:
        return None

    team = str(best_route.get("team_name") or "NOC Team")
    email = str(best_route.get("email") or "")
    wg = str(best_route.get("whatsapp_group") or team)
    tmpl = str(best_route.get("note_template") or f"Escalating to {team}:").strip()

    ent_bits = [f"{e['type']}: {e['value']}" for e in entities[:5]]
    ent_line = " | ".join(ent_bits)

    email_note = f"Hi {team},\n\n{tmpl}\nSubject: {subject}"
    if ent_line:
        email_note += f"\nKey details: {ent_line}"
    email_note += "\n\nPlease assist with checking and updating us."

    wa_lines = [f"🚨 *ESCALATION → {wg}*", f"_{tmpl}_", ""]
    if whatsapp_text:
        wa_lines.append(whatsapp_text[:900])
    else:
        wa_lines.append(f"• *Subject:* {subject}")
        if ent_line:
            wa_lines.append(f"• *Details:* {ent_line}")

    return {
        "route_id": str(best_route.get("id") or ""),
        "team_name": team,
        "email": email,
        "whatsapp_group": wg,
        "matched_keywords": matched_kws[:4],
        "email_note": email_note,
        "whatsapp_message": "\n".join(wa_lines).strip(),
    }
