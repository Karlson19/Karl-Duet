"""Auto-Mined NALO 'Tribal Knowledge' (Who Owns What) & Deja Vu Incident Detector.

Mines processed email history & thread participants to build a zero-token map of who handles
each server, bank, or service at NALO Solutions, and flags 'Deja Vu' repeat incidents with
past resolution context.
"""

from __future__ import annotations

import hashlib
import re
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from typing import Any

from emailbot.db import utc_now, utc_now_iso
from emailbot.mail.noc_entities import extract_entities

_AUTOMATED_SENDERS = (
    "nalo-noc@",
    "noreply",
    "no-reply",
    "mailer-daemon",
    "servicemonitor",
    "alerts@",
    "notifications@",
    "nalopay",
    "monitoring@",
)

_KNOWN_TOPICS = (
    "Gekpenya-s13",
    "Zanmareka-TheBoss",
    "bulksms-01",
    "deadend1",
    "deadend2",
    "smsboc_kannel1",
    "smsboc_kannel2",
    "Kannel",
    "SMSC",
    "Testbed",
    "Load Balancer",
    "GTBank",
    "FirstBankGH",
    "Ecobank",
    "CalBank",
    "Fidelity",
    "Prudential",
    "UBA",
    "Republic",
    "NaloPay",
    "MTN",
    "Telecel",
    "AirtelTigo",
    "USSD",
    "Longcode",
    "Blast",
)


def is_human_colleague(email: str, *, user_email: str = "") -> bool:
    low = (email or "").strip().lower()
    if not low or "@" not in low:
        return False
    if user_email and low == user_email.strip().lower():
        return False
    if any(tok in low for tok in _AUTOMATED_SENDERS):
        return False
    return True


def extract_topics(subject: str, body: str = "") -> list[tuple[str, str]]:
    """Extract normalized (topic_key, topic_label) pairs from an email."""
    blob = f"{subject}\n{body[:1200]}"
    low = blob.lower()
    found: dict[str, str] = {}

    for topic in _KNOWN_TOPICS:
        if topic.lower() in low:
            found[topic.lower()] = topic

    for ent in extract_entities(subject, body):
        if ent["type"] in {"server", "client", "sender_id"}:
            val = ent["value"].strip()
            if len(val) >= 3:
                found.setdefault(val.lower(), val)

    return list(found.items())[:6]


def parse_sender_name_email(raw_sender: str) -> tuple[str, str]:
    s = (raw_sender or "").strip()
    m = re.match(r"^(.*?)\s*<([^>]+)>$", s)
    if m:
        name = m.group(1).strip().strip('"')
        email = m.group(2).strip().lower()
        return (name or email.split("@")[0]), email
    if "@" in s:
        return s.split("@")[0], s.lower()
    return s, ""


def mine_tribal_records_from_rows(
    rows: list[dict[str, Any]],
    *,
    user_email: str = "",
) -> list[dict[str, Any]]:
    """Build aggregated (topic -> human owner) tribal knowledge records from processed email history."""
    counts: dict[tuple[str, str], dict[str, Any]] = {}
    for r in rows:
        sender_raw = str(r.get("sender") or "")
        name, email = parse_sender_name_email(sender_raw)
        if not is_human_colleague(email, user_email=user_email):
            continue
        subj = str(r.get("subject") or "")
        summ = str(r.get("summary") or "")
        topics = extract_topics(subj, summ)
        if not topics:
            continue
        for tkey, tlabel in topics:
            pair = (tkey, email)
            rec = counts.get(pair)
            if rec is None:
                rid = "trb_" + hashlib.sha1(f"{tkey}:{email}".encode()).hexdigest()[:10]
                counts[pair] = {
                    "id": rid,
                    "topic_key": tkey,
                    "topic_label": tlabel,
                    "owner_name": name,
                    "owner_email": email,
                    "mention_count": 1,
                    "last_message_id": str(r.get("message_id") or ""),
                    "last_subject": subj[:120],
                    "sample_snippet": summ[:200],
                    "updated_at": str(r.get("processed_at") or utc_now_iso()),
                }
            else:
                rec["mention_count"] += 1
                ts = str(r.get("processed_at") or "")
                if ts > rec["updated_at"]:
                    rec["updated_at"] = ts
                    rec["last_message_id"] = str(r.get("message_id") or "")
                    rec["last_subject"] = subj[:120]
                    rec["sample_snippet"] = summ[:200]

    result = list(counts.values())
    result.sort(key=lambda x: (x["mention_count"], x["updated_at"]), reverse=True)
    return result


def detect_deja_vu(
    *,
    message_id: str,
    subject: str,
    body_text: str,
    history_rows: list[dict[str, Any]],
    tribal_owners: list[dict[str, Any]],
    runbooks: list[dict[str, Any]],
    now: datetime | None = None,
) -> dict[str, Any]:
    """Detect whether this issue happened before ('Deja Vu') and who usually solves it."""
    ts = now or utc_now()
    topics = extract_topics(subject, body_text)
    topic_keys = {k for k, _ in topics}
    topic_labels = [lbl for _, lbl in topics]

    # Normalized subject signature (strip dates/numbers/Re:/Fwd:)
    norm_subj = re.sub(r"^(?:re|fwd):\s*", "", (subject or "").strip(), flags=re.IGNORECASE)
    norm_subj = re.sub(r"\b\d{4}-\d{2}-\d{2}\b|\b\d+\b", "", norm_subj).strip().lower()
    subj_tokens = {t for t in re.findall(r"[a-z]{4,}", norm_subj) if t not in {"report", "daily", "hourly", "alert", "email", "delivery", "update", "nalosolutions"}}

    # Find matching past occurrences at least 2 hours older (so we don't match the same burst)
    cutoff = ts - timedelta(hours=2)
    matches: list[dict[str, Any]] = []
    for r in history_rows:
        mid = str(r.get("message_id") or "")
        if mid == message_id:
            continue
        raw_ts = str(r.get("processed_at") or "")
        try:
            dt = datetime.fromisoformat(raw_ts.replace("Z", "+00:00"))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        if dt > cutoff:
            continue

        r_subj = str(r.get("subject") or "")
        r_low = f"{r_subj} {r.get('summary', '')}".lower()
        topic_hit = any(tk in r_low for tk in topic_keys) if topic_keys else False
        r_tokens = set(re.findall(r"[a-z]{4,}", r_subj.lower()))
        token_overlap = len(subj_tokens & r_tokens) >= 2 if len(subj_tokens) >= 2 else False
        if topic_hit or token_overlap:
            days_ago = max(0, int((ts - dt).total_seconds() // 86400))
            hours_ago = max(1, int((ts - dt).total_seconds() // 3600))
            matches.append(
                {
                    "message_id": mid,
                    "subject": r_subj[:100],
                    "sender": str(r.get("sender") or ""),
                    "summary": str(r.get("summary") or "")[:180],
                    "processed_at": raw_ts,
                    "days_ago": days_ago,
                    "hours_ago": hours_ago,
                }
            )

    matches.sort(key=lambda x: x["processed_at"], reverse=True)

    # Match likely human owners from tribal knowledge
    owners: list[dict[str, Any]] = []
    seen_emails: set[str] = set()
    by_topic: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for o in tribal_owners:
        by_topic[str(o.get("topic_key") or "").lower()].append(o)

    for tk in topic_keys:
        for o in sorted(by_topic.get(tk, []), key=lambda x: int(x.get("mention_count") or 0), reverse=True):
            em = str(o.get("owner_email") or "").lower()
            if em and em not in seen_emails:
                seen_emails.add(em)
                owners.append(o)

    matched_runbooks = [
        rb for rb in runbooks
        if any(
            kw.strip().lower() in f"{subject} {body_text[:600]}".lower()
            for kw in str(rb.get("keyword") or "").split(",")
            if len(kw.strip()) >= 2
        )
    ]

    has_deja_vu = bool(matches or owners or matched_runbooks)
    headline = ""
    if matches:
        latest = matches[0]
        when = f"{latest['days_ago']}d ago" if latest["days_ago"] >= 1 else f"{latest['hours_ago']}h ago"
        headline = f"Deja Vu: Seen {len(matches)}× before (last {when})"
        if owners:
            headline += f" · Usually handled by {owners[0]['owner_name']}"
    elif owners:
        headline = f"Go-to teammate for {', '.join(topic_labels[:2])}: {owners[0]['owner_name']}"
    elif matched_runbooks:
        headline = f"Saved Runbook match: {matched_runbooks[0].get('title', '')}"

    return {
        "has_deja_vu": has_deja_vu,
        "headline": headline,
        "topics": topic_labels[:5],
        "past_count": len(matches),
        "past_matches": matches[:4],
        "likely_owners": owners[:3],
        "runbook_matches": matched_runbooks[:2],
    }
