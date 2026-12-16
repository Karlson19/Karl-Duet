"""Names speech recognition should expect: your clients, colleagues and systems.

Whisper and Android's recognizer both write "to do bank" for "GTBank" until they are told the name
exists. The list is learned from the rules file and from mail already stored on this machine.
"""

from __future__ import annotations

import re
from collections import Counter
from typing import Any

from emailbot.config import RulesConfig

# Telecom and Ghanaian terms that general English models reliably mishear
BASE_TERMS = (
    "Jarvis", "MTN", "Telecel", "AirtelTigo", "SMSC", "SMPP bind", "Kannel", "sender ID", "USSD", "cedis", "MoMo",
    "GTBank", "Ecobank", "CalBank", "Absa", "Stanbic", "Fidelity", "Bolt", "Yango", "East Legon", "Burna Boy",
)
# Capitalised words that start subjects but aren't names
_NOT_NAMES = frozenset(
    """re fw fwd the a an and for from to of on in at by is are was new your our you we it its this that no not all
    alert alerts critical warning info notice update updates report reports daily weekly monthly hourly summary status
    down up high low failed failure recovered request response action required urgent important reminder meeting
    monday tuesday wednesday thursday friday saturday sunday january february march april may june july august
    september october november december hello hi dear team please kindly thanks thank regards attached node server
    noreply no-reply mailer daemon notification notifications support info admin sms email mail gmail com org net
    inbound outbound service services system ticket case opened closed review case id""".split()
)


def build_speech_vocabulary(rules: RulesConfig, emails: list[dict[str, Any]], *, limit: int = 60) -> list[str]:
    """Most useful names first: people with rules, then what keeps appearing in mail, then common terms."""
    names: list[str] = [rules.persona.display_name]
    for vip in rules.vip_senders:
        names += [w for w in re.findall(r"[A-Z][a-zA-Z]{2,}", vip.name) if w.lower() not in _NOT_NAMES]

    seen: Counter[str] = Counter()
    for row in emails:
        sender = re.sub(r"<[^>]*>|\S+@\S+", " ", str(row.get("sender") or ""))
        words = set(re.findall(r"\b(?:[A-Z][a-z]{2,}|[A-Z]{3,6}|[A-Z][a-z]*[A-Z][A-Za-z]+)\b", f"{row.get('subject') or ''} {sender}"))
        seen.update(w for w in words if w.lower() not in _NOT_NAMES)
    learned = [w for w, n in seen.most_common(limit) if n >= 2]

    out: dict[str, str] = {}
    for name in [*names, *learned[: limit // 2], *BASE_TERMS, *learned[limit // 2 :]]:
        if name and name.lower() not in out:
            out[name.lower()] = name
    return list(out.values())[:limit]
