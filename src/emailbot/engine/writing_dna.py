"""Karl's 'Writing DNA' Clone — learns Karl's real voice from Gmail Sent mail.

Buckets Karl's recent sent replies by audience (boss / teammate / client), extracts real
stylometrics (greetings, sign-offs, brevity, favorite phrases), and synthesizes a compact
style fingerprint injected into all Auto-Acks, Ghost Drafts, Magic Replies, and Findings Updates.
"""

from __future__ import annotations

import json
import re
from collections import Counter
from typing import Any

from pydantic import BaseModel, Field

from emailbot.db import utc_now_iso
from emailbot.llm.router import FreeLLMRouter
from emailbot.mail.base import EmailMessage

KV_WRITING_DNA = "writing_dna_json"


class AudienceVoice(BaseModel):
    greeting_examples: list[str] = Field(default_factory=list)
    signoff_examples: list[str] = Field(default_factory=list)
    tone_summary: str = ""
    signature_phrases: list[str] = Field(default_factory=list)
    avg_words: int = 24


class WritingDnaSynthesis(BaseModel):
    overall_style: str
    boss_voice: AudienceVoice
    teammate_voice: AudienceVoice
    client_voice: AudienceVoice
    do_use: list[str] = Field(default_factory=list)
    avoid: list[str] = Field(default_factory=list)


def _strip_quoted_reply(text: str) -> str:
    """Keep only Karl's newly written text, stripping quoted thread history & email signatures."""
    lines: list[str] = []
    for raw_line in (text or "").splitlines():
        ln = raw_line.strip()
        if ln.startswith(">"):
            break
        if re.match(r"^on .+ wrote:$", ln, flags=re.IGNORECASE):
            break
        if ln.startswith("---------- Forwarded message"):
            break
        if ln in {"--", "___", "________________________________"}:
            break
        if re.match(r"^(best regards|kind regards|regards|warm regards),?$", ln, flags=re.IGNORECASE):
            lines.append(ln)
            break
        lines.append(raw_line)
    return "\n".join(lines).strip()


def _extract_greeting(body: str) -> str:
    for ln in body.splitlines():
        clean = ln.strip()
        if not clean:
            continue
        if len(clean) <= 45 and re.match(
            r"^(hi|hello|hey|good\s+(morning|afternoon|evening)|dear|noted|well\s+noted|thank)",
            clean,
            flags=re.IGNORECASE,
        ):
            return clean[:40]
        break
    return ""


def _extract_signoff(body: str) -> str:
    lines = [ln.strip() for ln in body.splitlines() if ln.strip()]
    for ln in reversed(lines[-4:]):
        if len(ln) <= 40 and re.match(
            r"^(thanks|thank you|regards|best regards|kind regards|cheers|best|karl)",
            ln,
            flags=re.IGNORECASE,
        ):
            return ln[:40]
    return ""


def _bucket_sent_messages(
    sent_msgs: list[EmailMessage],
    *,
    vip_emails: set[str],
    company_domain: str = "nalosolutions.com",
) -> dict[str, list[str]]:
    buckets: dict[str, list[str]] = {"boss": [], "teammate": [], "client": []}
    for m in sent_msgs:
        clean = _strip_quoted_reply(m.body_text or m.snippet or "")
        if len(clean) < 8:
            continue
        recips = [e.lower() for e in (m.to_emails + m.cc_emails)]
        if any(r in vip_emails for r in recips):
            buckets["boss"].append(clean[:450])
        elif recips and all(company_domain in r for r in recips):
            buckets["teammate"].append(clean[:450])
        else:
            buckets["client"].append(clean[:450])
    return buckets


def _stylometrics_for_bucket(samples: list[str], default_tone: str) -> dict[str, Any]:
    if not samples:
        return {
            "greeting_examples": [],
            "signoff_examples": [],
            "tone_summary": default_tone,
            "signature_phrases": [],
            "avg_words": 22,
        }
    greetings = Counter(g for s in samples if (g := _extract_greeting(s)))
    signoffs = Counter(so for s in samples if (so := _extract_signoff(s)))
    word_counts = [len(s.split()) for s in samples]
    avg_w = max(8, int(round(sum(word_counts) / max(1, len(word_counts)))))
    return {
        "greeting_examples": [k for k, _ in greetings.most_common(3)],
        "signoff_examples": [k for k, _ in signoffs.most_common(3)],
        "tone_summary": default_tone,
        "signature_phrases": [],
        "avg_words": avg_w,
    }


async def learn_writing_dna(
    *,
    llm: FreeLLMRouter,
    sent_messages: list[EmailMessage],
    vip_emails: set[str],
    user_email: str,
) -> dict[str, Any]:
    """Build Karl's Writing DNA profile from recent Gmail Sent messages."""
    domain = user_email.split("@", 1)[1].lower() if "@" in user_email else "nalosolutions.com"
    buckets = _bucket_sent_messages(sent_messages, vip_emails=vip_emails, company_domain=domain)
    total_samples = sum(len(v) for v in buckets.values())

    boss_stats = _stylometrics_for_bucket(
        buckets["boss"], "Respectful, crisp, immediate ownership with concise engineering updates."
    )
    team_stats = _stylometrics_for_bucket(
        buckets["teammate"], "Direct, collaborative, practical NOC teammate style."
    )
    client_stats = _stylometrics_for_bucket(
        buckets["client"], "Polite, clear, reassuring client support tone."
    )

    profile: dict[str, Any] = {
        "enabled": True,
        "learned_at": utc_now_iso(),
        "sample_count": total_samples,
        "bucket_counts": {k: len(v) for k, v in buckets.items()},
        "overall_style": (
            f"Concise Ghanaian Application Support / NOC engineer style (~{boss_stats['avg_words']} words to boss, "
            f"~{team_stats['avg_words']} words to team). Direct, respectful, zero fluff."
        ),
        "boss_voice": boss_stats,
        "teammate_voice": team_stats,
        "client_voice": client_stats,
        "do_use": list(
            dict.fromkeys(
                boss_stats["greeting_examples"][:2]
                + team_stats["greeting_examples"][:2]
                + ["Noted, checking now", "Will update shortly"]
            )
        )[:6],
        "avoid": ["I hope this email finds you well", "Delve into", "Rest assured", "At your earliest convenience"],
        "provider": "stylometrics",
    }

    if total_samples == 0:
        return profile

    sample_text_parts: list[str] = []
    for label, items in (("BOSS/VIP", buckets["boss"][:8]), ("TEAMMATE", buckets["teammate"][:8]), ("CLIENT", buckets["client"][:8])):
        if items:
            joined = "\n---\n".join(x[:260] for x in items)
            sample_text_parts.append(f"=== SENT TO {label} ===\n{joined}")

    sys_prompt = """Analyze real Sent emails written by the user (Application Support / NOC Engineer) and distill their exact personal Writing DNA.
Capture authentic habits: greetings, sign-offs, sentence length, politeness markers, technical shorthand, and how their voice shifts between Boss, Teammates, and Clients.
Never invent phrases they don't use; keep each field ultra-compact and practical for prompt injection.

Respond ONLY with valid JSON:
{
  "overall_style": "2-sentence summary of the user's real writing voice",
  "boss_voice": {"greeting_examples": ["..."], "signoff_examples": ["..."], "tone_summary": "...", "signature_phrases": ["..."], "avg_words": 20},
  "teammate_voice": {"greeting_examples": ["..."], "signoff_examples": ["..."], "tone_summary": "...", "signature_phrases": ["..."], "avg_words": 25},
  "client_voice": {"greeting_examples": ["..."], "signoff_examples": ["..."], "tone_summary": "...", "signature_phrases": ["..."], "avg_words": 35},
  "do_use": ["authentic habits/phrases"],
  "avoid": ["robotic AI phrases to avoid"]
}"""
    user_prompt = "\n\n".join(sample_text_parts)[:4200]

    try:
        res = await llm.generate_structured(
            system_prompt=sys_prompt,
            user_prompt=user_prompt,
            response_model=WritingDnaSynthesis,
            temperature=0.2,
        )
        synthesized = res.data.model_dump()
        profile.update(synthesized)
        profile["provider"] = f"{res.provider}:{res.model}"
    except Exception:
        pass

    return profile


def format_writing_dna_for_prompt(profile: dict[str, Any] | None, *, audience: str = "boss") -> str:
    """Format a compact Writing DNA instruction block to inject into reply generation prompts."""
    if not profile or not profile.get("enabled", True):
        return ""
    key = f"{audience}_voice"
    voice = profile.get(key) or profile.get("boss_voice") or {}
    parts: list[str] = []
    if profile.get("overall_style"):
        parts.append(f"Overall voice: {profile['overall_style']}")
    if voice.get("tone_summary"):
        parts.append(f"For {audience}: {voice['tone_summary']} (target ~{voice.get('avg_words', 24)} words)")
    if voice.get("greeting_examples"):
        parts.append(f"Preferred greetings: {', '.join(voice['greeting_examples'][:3])}")
    if voice.get("signature_phrases"):
        parts.append(f"Natural phrasing: {', '.join(voice['signature_phrases'][:4])}")
    if profile.get("avoid"):
        parts.append(f"Never use: {', '.join(profile['avoid'][:4])}")
    return "\n".join(parts)
