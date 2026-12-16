"""Find the emails a question is about.

Jarvis used to see only the newest 25 subject lines, so "what did GTBank say about the sender ID on
Monday?" had no chance. This picks a time window and search terms out of the question, finds the
matching emails in the local database, and ranks them, so the answer comes from the emails themselves.
Pure functions, no LLM and no network: the pipeline does the fetching.
"""

from __future__ import annotations

import math
import re
from collections import OrderedDict
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Any

_STOPWORDS = frozenset(
    """a about above after again all already also am an and any anybody anyone anything are around as ask asked at
    back be because been before being best between both bring but by call can check checked come could date day days
    detail details did do does doing done down draft during each else email emails emailed ever every everything
    find first for from full get getting gimme give go going gonna good got great had happen happened happening has
    have he hear her here hers hey him his hour hours how i if im in inbox into is it its jarvis just karl duet keep
    know last later latest let like list look looking mail mails main make many may me message messages might minute
    minutes more morning most much must my name need needed needs new news next night no not note nothing now of off ok okay on one
    only open or other our out over own past please put question quick read really recent regarding remind reply
    replied respond right said same saw say says see send sender sends sent she should show since so some someone
    something soon still subject such summarise summarize summary sure take tell than thank thanks that the their
    them then there these they thing things think this those time to today told tomorrow tonight too under until up
    update updates us use very wait want was we week weekend well went were what whats when where which while who
    whom whose why will with without would write wrote yes yesterday yet you your
    monday tuesday wednesday thursday friday saturday sunday month evening afternoon
    urgent important attention status alert alerts vip boss""".split()
)
_FOLLOW_UP_RE = re.compile(r"\b(?:he|she|him|her|they|them|it|that|this|those|these|there)\b", re.IGNORECASE)
_WEEKDAYS = ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")

# Words that make a question about work even when no email matches it
_WORK_QUESTION_RE = re.compile(
    r"\b(?:e-?mails?|mails?|inbox|alerts?|noc|incidents?|outages?|servers?|boss|vip|clients?|customers?|blasts?|"
    r"campaigns?|smsc|kannel|binds?|delivery|tickets?|reports?|drafts?|approvals?|pending|follow-?ups?|repl(?:y|ied|ies)|"
    r"respond(?:ed)?|urgent|attention|missed?|important|happening|happened|status|down|failed|failing|failures?|"
    r"work|shift|handover|team|deadline|sla|maintenance|downtime|who\s+handles|sender\s*id|traffic|queue|"
    r"links?|nodes?|systems?|anything\s+(?:new|else|today|from|for\s+me)|what(?:'?s|\s+is)\s+new|"
    r"brief(?:ing)?|summar(?:y|ise|ize)|catch\s+me\s+up|update\s+me)\b",
    re.IGNORECASE,
)

CATEGORY_NAMES = {"vip": "VIP", "noc_act_now": "ACT NOW", "noc_watch": "WATCH", "noc_fyi": "FYI"}


@dataclass(frozen=True)
class TimeWindow:
    start: datetime
    end: datetime
    label: str


def time_window(question: str, now: datetime) -> TimeWindow | None:
    """The period a question names ("last night", "on Monday", "past 3 hours"), in the timezone of `now`."""
    low = (question or "").lower()
    day0 = now.replace(hour=0, minute=0, second=0, microsecond=0)

    m = re.search(r"\b(?:last|past|previous)\s+(\d+|few|couple\s+of)\s+(minutes?|hours?|days?|weeks?)\b", low)
    if m:
        qty = int(m.group(1)) if m.group(1).isdigit() else 3
        unit = m.group(2).rstrip("s")
        start = now - timedelta(**{f"{unit}s": qty})
        return TimeWindow(start, now, f"the last {qty} {unit}s")
    if re.search(r"\b(?:last|past)\s+hour\b", low):
        return TimeWindow(now - timedelta(hours=1), now, "the last hour")
    if re.search(r"\b(?:last\s+night|overnight|while\s+i\s+(?:was\s+)?(?:slept|sleeping|asleep))\b", low):
        start = day0 - timedelta(hours=6)  # 6 pm yesterday; asked at 1 am, that night is still going on
        return TimeWindow(start, min(now, start + timedelta(hours=14)), "last night")
    if "yesterday" in low:
        return TimeWindow(day0 - timedelta(days=1), day0, "yesterday")
    if re.search(r"\bthis\s+morning\b", low):
        return TimeWindow(day0, min(now, day0 + timedelta(hours=12)), "this morning")
    if re.search(r"\b(?:today|tonight|this\s+(?:afternoon|evening))\b", low):
        return TimeWindow(day0, now, "today")
    monday = day0 - timedelta(days=day0.weekday())
    if re.search(r"\blast\s+week\b", low):
        return TimeWindow(monday - timedelta(days=7), monday, "last week")
    if re.search(r"\bthis\s+week\b", low):
        return TimeWindow(monday, now, "this week")
    if re.search(r"\b(?:last|this|past)\s+month\b", low):
        return TimeWindow(now - timedelta(days=31), now, "the last month")
    for idx, name in enumerate(_WEEKDAYS):
        if re.search(rf"\b{name}\b", low) and not re.search(rf"\b(?:next|by|until|before|this\s+coming)\s+{name}\b", low):
            back = (day0.weekday() - idx) % 7
            start = day0 - timedelta(days=back)
            return TimeWindow(start, min(now, start + timedelta(days=1)), name.title() + (" (today)" if back == 0 else ""))
    return None


_RELATIVE_DAY_RE = re.compile(
    r"\b(?P<word>today|tonight|tomorrow|(?<!last )(?<!next )(?:" + "|".join(_WEEKDAYS) + r"))\b"
    r"(?!\s*,?\s*(?:\d|\[=|(?:the\s+)?\d|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))",
    re.IGNORECASE,
)


def anchor_relative_days(text: str, received: datetime) -> str:
    """Write the real date next to "tomorrow" or "Friday" in an email, counted from when it arrived.

    "Before 5pm tomorrow", sent yesterday, is due today. Models get that wrong often enough to matter.
    """

    def _with_date(m: re.Match[str]) -> str:
        word = m.group("word").lower()
        if word in _WEEKDAYS:
            ahead = (_WEEKDAYS.index(word) - received.weekday()) % 7
        else:
            ahead = 1 if word == "tomorrow" else 0
        return f"{m.group(0)} [= {(received + timedelta(days=ahead)).strftime('%a %d %b')}]"

    return _RELATIVE_DAY_RE.sub(_with_date, text)


def _terms(text: str) -> list[str]:
    out: OrderedDict[str, None] = OrderedDict()
    for tok in re.findall(r"[a-z0-9][a-z0-9_.@-]*[a-z0-9]|[a-z0-9]", text.lower().replace("’", "'").replace("'s ", " ")):
        tok = tok.strip(".-_")
        if len(tok) >= 3 and tok not in _STOPWORDS and not re.fullmatch(r"\d{1,2}(?:am|pm)?", tok):
            out[tok] = None
    return list(out)[:8]


def search_terms(question: str, history: list[dict[str, str]] | None = None) -> list[str]:
    """Names and topics worth searching for. "What did he say about it?" borrows from the last question."""
    terms = _terms(question)
    if len(terms) < 2 and _FOLLOW_UP_RE.search(question or ""):
        for turn in reversed(history or []):
            if turn.get("role") == "user" and (turn.get("text") or "").strip() != question.strip():
                terms += [t for t in _terms(str(turn.get("text") or "")) if t not in terms]
                break
    return terms[:8]


def _stem(term: str) -> str:
    for suffix in ("ing", "ed", "es", "s"):
        if len(term) > len(suffix) + 3 and term.endswith(suffix):
            return term[: -len(suffix)]
    return term


def like_patterns(terms: list[str]) -> list[str]:
    """SQL LIKE patterns (escape character is a backslash)."""
    return ["%" + re.sub(r"([\\%_])", r"\\\1", _stem(t)) + "%" for t in terms]


def rank_emails(rows: list[dict[str, Any]], terms: list[str]) -> list[tuple[float, dict[str, Any]]]:
    """Best match first. Rare words count more: in "Ecobank blast", "Ecobank" is what narrows it down."""
    if not rows or not terms:
        return []
    patterns = [re.compile(rf"(?<![a-z0-9]){re.escape(_stem(t))}") for t in terms]
    hays = [
        (str(r.get("subject") or "").lower(), str(r.get("sender") or "").lower(), str(r.get("summary") or "").lower())
        for r in rows
    ]
    weights = []
    for p in patterns:
        seen = sum(1 for h in hays if any(p.search(part) for part in h))
        weights.append(math.log(1 + len(rows) / seen) if seen else 0.0)
    scored: list[tuple[float, dict[str, Any]]] = []
    for row, (subject, sender, summary) in zip(rows, hays, strict=True):
        score = sum(
            w * (3.0 * bool(p.search(subject)) + 3.0 * bool(p.search(sender)) + 1.5 * bool(p.search(summary)))
            for p, w in zip(patterns, weights, strict=True)
        )
        matched = sum(1 for p in patterns if any(p.search(part) for part in (subject, sender, summary)))
        if score > 0:
            scored.append((score * matched, row))
    scored.sort(key=lambda pair: (pair[0], str(pair[1].get("processed_at") or "")), reverse=True)
    return scored


def group_similar(rows: list[dict[str, Any]], limit: int = 14) -> list[list[dict[str, Any]]]:
    """Put repeated alerts ("node 12 down", "node 14 down") together, newest first. Most urgent group first."""
    groups: OrderedDict[tuple[str, str], list[dict[str, Any]]] = OrderedDict()
    for row in rows:
        subject = re.sub(r"^(?:(?:re|fwd?|fw)\s*:\s*)+", "", str(row.get("subject") or "").lower())
        key = (str(row.get("category") or ""), re.sub(r"[\d\W_]+", " ", subject).strip()[:60])
        groups.setdefault(key, []).append(row)
    order = {"vip": 0, "noc_act_now": 1, "noc_watch": 2}
    ranked = sorted(groups.items(), key=lambda kv: order.get(kv[0][0], 3))  # stable: newest first within a tier
    return [items for _, items in ranked[:limit]]


def describe_repeats(items: list[dict[str, Any]]) -> str:
    """What differs between repeats, so "node 3 down" x6 doesn't hide nodes 4 to 8."""
    if len(items) < 2:
        return ""
    first = set(re.findall(r"\d+", str(items[0].get("subject") or "")))
    others = OrderedDict(
        (num, None)
        for row in items[1:]
        for num in re.findall(r"\d+", str(row.get("subject") or ""))
        if num not in first
    )
    also = f"; also {', '.join(list(others)[:10])}" if 0 < len(others) <= 30 else ""
    return f" (x{len(items)} similar, newest shown{also})"


def is_work_question(question: str) -> bool:
    return bool(_WORK_QUESTION_RE.search(question or ""))


def gmail_query(terms: list[str], window: TimeWindow | None) -> str:
    """Gmail search for what the local database doesn't have. Only plain words ever reach the query."""
    words = [t for t in terms if re.fullmatch(r"[a-z0-9][a-z0-9.@-]*", t)][:4]
    if not words:
        return ""
    when = f" after:{int(window.start.timestamp())} before:{int(window.end.timestamp())}" if window else " newer_than:1y"
    return " ".join(words) + when
