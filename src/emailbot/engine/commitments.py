"""Zero-token 'Owed Replies' & Commitment Radar extractor."""

from __future__ import annotations

import re
from typing import Any

_ASK_PATTERNS = [
    re.compile(r"\b(?:please|kindly)\s+(?:check|find out|investigate|confirm|update|share|verify|look into|acknowledge|revert)\b", re.I),
    re.compile(r"\b(?:can|could)\s+you\s+(?:please\s+)?(?:check|update|confirm|share|help|look|assist)\b", re.I),
    re.compile(r"\b(?:any\s+update|please\s+advise|waiting\s+for\s+(?:your|an)\s+update|awaiting\s+your)\b", re.I),
]

_PROMISE_PATTERNS = [
    re.compile(r"\b(?:i\s+will|i'll|we\s+will)\s+(?:update|revert|get\s+back|check|share|confirm)\b", re.I),
    re.compile(r"\b(?:checking\s+(?:this\s+)?now|looking\s+into\s+it|will\s+update\s+(?:you\s+)?shortly)\b", re.I),
]

_DUE_RE = re.compile(
    r"\b(?:by\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?|in\s+\d+\s*(?:mins?|minutes?|hours?|hrs?)|asap|as\s+soon\s+as\s+possible|today|before\s+eod|urgently)\b",
    re.I,
)


def extract_owed_commitment(
    *,
    subject: str,
    body: str,
    sender_email: str,
    user_email: str,
    user_aliases: list[str],
    is_vip: bool = False,
) -> dict[str, str] | None:
    """Detect whether an email creates an explicit commitment / owed reply for the user."""
    text = (body or "").strip()
    if not text:
        return None

    low_text = text.lower()
    is_self = bool(user_email and sender_email.lower().strip() == user_email.lower().strip())

    # Extract concise sentence excerpt containing the trigger
    sentences = [s.strip() for s in re.split(r"(?<=[.!?])\s+|\n+", text) if s.strip()]

    if is_self:
        for pat in _PROMISE_PATTERNS:
            for s in sentences:
                if pat.search(s):
                    due_m = _DUE_RE.search(s)
                    return {
                        "kind": "promise",
                        "excerpt": s[:220],
                        "due_hint": due_m.group(0) if due_m else "Follow-up promised",
                    }
        return None

    # Check direct @mention of any user alias
    mentioned = False
    mention_sentence = ""
    for alias in user_aliases:
        al = alias.strip().lower()
        if len(al) < 3:
            continue
        if f"@{al}" in low_text or re.search(rf"\b{re.escape(al)}\b", low_text):
            mentioned = True
            for s in sentences:
                if al in s.lower():
                    mention_sentence = s
                    break
            break

    # Check direct ask phrase
    ask_sentence = ""
    for pat in _ASK_PATTERNS:
        for s in sentences:
            if pat.search(s):
                ask_sentence = s
                break
        if ask_sentence:
            break

    if mentioned and (ask_sentence or is_vip or "?" in mention_sentence):
        best = mention_sentence or ask_sentence or sentences[0]
        due_m = _DUE_RE.search(f"{best} {text[:400]}")
        return {
            "kind": "mention",
            "excerpt": best[:220],
            "due_hint": due_m.group(0) if due_m else "Direct @mention",
        }

    if ask_sentence:
        due_m = _DUE_RE.search(f"{ask_sentence} {text[:400]}")
        return {
            "kind": "ask",
            "excerpt": ask_sentence[:220],
            "due_hint": due_m.group(0) if due_m else ("VIP request" if is_vip else "Reply requested"),
        }

    if is_vip and "?" in text[:600]:
        q_sent = next((s for s in sentences if "?" in s), sentences[0])
        return {
            "kind": "ask",
            "excerpt": q_sent[:220],
            "due_hint": "VIP question",
        }

    return None
