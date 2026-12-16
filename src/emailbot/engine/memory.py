"""Jarvis Long-Term Memory Vault ('Remember this forever').

Stores durable personal & work knowledge (people, system owners, boss preferences, personal facts)
and retrieves the most relevant memories to inject into Chat, Playbooks, Drafts, and Morning Briefs.
"""

from __future__ import annotations

import re
import uuid
from typing import Any

from emailbot.db import utc_now_iso

_REMEMBER_PREFIX_RE = re.compile(
    r"^(?:hey\s+jarvis[,:\s]+|jarvis[,:\s]+)?(?:please\s+)?(?:remember(?:\s+that)?|note\s+that|save\s+memory|don'?t\s+forget(?:\s+that)?)\s+(.+)$",
    re.IGNORECASE,
)


def detect_remember_intent(text: str) -> str | None:
    """If the user says 'Remember that ...', return the memory statement; else None."""
    m = _REMEMBER_PREFIX_RE.match((text or "").strip())
    if not m:
        return None
    content = m.group(1).strip().rstrip(".")
    return content if len(content) >= 4 else None


def classify_memory(content: str, *, explicit_category: str = "") -> tuple[str, str]:
    """Return (category, subject_key) using fast zero-token heuristics."""
    low = content.lower()
    cat = explicit_category.strip().lower()
    if cat not in {"person", "system", "preference", "personal", "fact"}:
        if any(k in low for k in ("eric", "boss", "prefers", "hates", "likes", "tone", "always lead", "never say")):
            cat = "preference"
        elif any(k in low for k in ("owns", "handles", "in charge", "on leave", "team", "bash", "courage", "contact")):
            cat = "person"
        elif any(k in low for k in ("kannel", "smsc", "deadend", "gekpenya", "bulksms", "nalopay", "bank", "server", "route", "blast", "smpp")):
            cat = "system"
        elif any(k in low for k in ("rent", "birthday", "gym", "family", "shift", "home", "car", "personal", "salary")):
            cat = "personal"
        else:
            cat = "fact"

    # Pick a crisp subject key (first capitalized proper noun or key entity)
    for kw in (
        "Eric", "Bash", "Courage", "GTBank", "FirstBankGH", "Ecobank", "Fidelity",
        "CalBank", "Prudential", "NaloPay", "Kannel", "SMSC", "deadend1", "deadend2",
        "Gekpenya-s13", "bulksms-01", "testbed", "MTN", "Telecel", "Exness",
    ):
        if kw.lower() in low:
            return cat, kw

    words = [w.strip(".,:;!?\"'") for w in content.split() if len(w.strip(".,:;!?\"'")) >= 3]
    key = " ".join(words[:3]) if words else "General"
    return cat, key[:40]


def build_memory_record(
    content: str,
    *,
    category: str = "",
    subject_key: str = "",
    source: str = "user",
) -> dict[str, Any]:
    clean = content.strip()
    inferred_cat, inferred_key = classify_memory(clean, explicit_category=category)
    now = utc_now_iso()
    return {
        "id": f"mem_{uuid.uuid4().hex[:10]}",
        "category": inferred_cat,
        "subject_key": (subject_key or inferred_key).strip()[:50],
        "content": clean[:500],
        "source": source,
        "created_at": now,
        "updated_at": now,
    }


def select_relevant_memories(
    memories: list[dict[str, Any]],
    *,
    query_text: str = "",
    limit: int = 6,
) -> list[dict[str, Any]]:
    """Rank memories by token overlap with query_text + always include boss/preference rules."""
    if not memories:
        return []
    q_low = (query_text or "").lower()
    q_tokens = {t for t in re.findall(r"[a-z0-9_-]{3,}", q_low)}

    scored: list[tuple[int, dict[str, Any]]] = []
    for m in memories:
        score = 0
        cat = str(m.get("category") or "")
        subj = str(m.get("subject_key") or "").lower()
        body = str(m.get("content") or "").lower()

        if cat == "preference":
            score += 3  # Always prioritize Karl's preferences / boss rules
        if subj and subj in q_low:
            score += 8
        m_tokens = set(re.findall(r"[a-z0-9_-]{3,}", f"{subj} {body}"))
        overlap = len(q_tokens & m_tokens)
        score += overlap * 2

        if score > 0 or not q_tokens:
            scored.append((score, m))

    scored.sort(key=lambda pair: (pair[0], str(pair[1].get("updated_at") or "")), reverse=True)
    return [m for _, m in scored[:limit]]


def format_memories_for_prompt(memories: list[dict[str, Any]]) -> str:
    if not memories:
        return ""
    lines = [
        f"- [{str(m.get('category', 'fact')).upper()} · {m.get('subject_key', '')}]: {m.get('content', '')}"
        for m in memories
    ]
    return "Karl's Personal Long-Term Memory Vault (honor these facts):\n" + "\n".join(lines)
