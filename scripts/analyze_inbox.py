#!/usr/bin/env python3
"""Local, read-only inbox header analyzer.

Reads ONLY headers (From, Subject, Auto-Submitted, List-Unsubscribe) of recent
inbox messages locally on your machine — never prints bodies or sends data to any
LLM — so you can discover recurring alert patterns and tune config/rules.yaml.

Usage:
    python scripts/analyze_inbox.py --limit 150
"""

from __future__ import annotations

import argparse
import re
from collections import Counter
from email.utils import parseaddr
from pathlib import Path

from emailbot.config import Settings, load_rules
from emailbot.mail.base import EmailMessage
from emailbot.mail.gmail import GmailProvider
from emailbot.mail.noc_classifier import classify_stage0


def _normalize_subject(subject: str) -> str:
    s = re.sub(r"\b\d{4}-\d{2}-\d{2}\b", "<DATE>", subject)
    s = re.sub(r"\b\d{1,2}:\d{2}(:\d{2})?\b", "<TIME>", s)
    s = re.sub(r"#\d+", "#<ID>", s)
    s = re.sub(r"\b\d{5,}\b", "<NUM>", s)
    return re.sub(r"\s+", " ", s).strip()


def main() -> int:
    parser = argparse.ArgumentParser(description="Analyze recurring inbox sender/subject templates locally.")
    parser.add_argument("--limit", type=int, default=150, help="Number of recent inbox messages to scan")
    parser.add_argument("--query", type=str, default="in:inbox", help="Gmail search query")
    args = parser.parse_args()

    settings = Settings()
    rules = load_rules(settings.rules_path)
    provider = GmailProvider(settings.gmail_token_path, settings.gmail_credentials_path)
    svc = provider._service()

    if not settings.user_email:
        profile = svc.users().getProfile(userId="me").execute()
        settings.user_email = str(profile.get("emailAddress", "")).lower()

    resp = svc.users().messages().list(userId="me", q=args.query, maxResults=min(args.limit, 500)).execute()
    ids = [m["id"] for m in (resp.get("messages") or [])]

    pattern_counts: Counter[tuple[str, str, str, str]] = Counter()
    tier_counts: Counter[str] = Counter()

    for mid in ids:
        raw = (
            svc.users()
            .messages()
            .get(
                userId="me",
                id=mid,
                format="metadata",
                metadataHeaders=["From", "To", "Subject", "Auto-Submitted", "List-Unsubscribe", "Precedence"],
            )
            .execute()
        )
        hdrs = {
            (h.get("name") or "").lower(): (h.get("value") or "")
            for h in ((raw.get("payload") or {}).get("headers") or [])
        }
        from_raw = hdrs.get("from", "")
        from_name, from_email = parseaddr(from_raw)
        msg = EmailMessage(
            id=raw["id"],
            thread_id=raw.get("threadId", ""),
            from_raw=from_raw,
            from_email=from_email.lower(),
            from_name=from_name,
            subject=hdrs.get("subject", ""),
            headers=hdrs,
            labels=list(raw.get("labelIds") or []),
        )
        res = classify_stage0(msg, settings, rules)
        bucket = f"{res.kind}:{res.tier or res.rule_name or res.reason}"
        tier_counts[bucket] += 1
        sender_disp = f"{from_name or from_email} <{from_email}>"
        pattern_counts[(sender_disp[:42], _normalize_subject(msg.subject)[:60], res.kind, res.tier or res.rule_name)] += 1

    print(f"Scanned {len(ids)} recent messages (headers only, 0 LLM calls)\n")
    print("=== Classification Summary ===")
    for k, v in tier_counts.most_common():
        print(f"  {v:4d}  {k}")

    print("\n=== Top Recurring Sender + Subject Patterns ===")
    print(f"{'CNT':>4}  {'KIND':<14} {'TIER/RULE':<22} {'SENDER':<42} SUBJECT TEMPLATE")
    print("-" * 130)
    for (sender, subj, kind, detail), cnt in pattern_counts.most_common(40):
        print(f"{cnt:4d}  {kind:<14} {detail[:22]:<22} {sender:<42} {subj}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
