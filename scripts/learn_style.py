#!/usr/bin/env python3
"""Local sent-mail style learner — extracts YOUR real short reply samples for rules.yaml.

100% local (zero LLM calls, zero data leaves your computer).
Scans your Gmail SENT folder for short replies to VIP senders (e.g., your boss) so
EmailBot clones your genuine voice instead of sounding like an AI.

Usage:
    python scripts/learn_style.py
    python scripts/learn_style.py --to boss@company.com --limit 50
    python scripts/learn_style.py --write   # merges samples into config/rules.yaml (with .bak)
"""

from __future__ import annotations

import argparse
import re
import shutil
from pathlib import Path

from emailbot.config import Settings, load_rules, save_rules
from emailbot.mail.gmail import GmailProvider, parse_gmail_message
from emailbot.security.sanitizer import sanitize_email_content


SIGNATURE_CUT_RE = re.compile(
    r"(?im)^[*_\s]*(?:best regards|kind regards|regards|thanks & regards|warm regards|sent from my|--\s*$)"
)


def extract_short_reply_sample(body_text: str, body_html: str) -> str | None:
    """Clean a sent email down to the core 1-3 sentence human reply."""
    san = sanitize_email_content(body_text, body_html, max_chars=800)
    text = san.text
    m = SIGNATURE_CUT_RE.search(text)
    if m and m.start() > 10:
        text = text[: m.start()].strip()

    # Collapse whitespace into clean single paragraph
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    compact = " ".join(lines)
    compact = re.sub(r"\s+", " ", compact).strip()

    # Keep natural short replies/acks (skip empty, tiny noise, or giant essays)
    if len(compact) < 8 or len(compact) > 260:
        return None
    if "http://" in compact.lower() or "https://" in compact.lower():
        return None
    return compact


def dedup_samples(samples: list[str], max_count: int = 6) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for s in samples:
        key = re.sub(r"[^a-z0-9]+", "", s.lower())[:50]
        if key in seen:
            continue
        seen.add(key)
        out.append(s)
        if len(out) >= max_count:
            break
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description="Learn real reply style examples from Gmail SENT mail.")
    parser.add_argument("--to", type=str, default="", help="Optional specific recipient email to learn from")
    parser.add_argument("--days", type=int, default=180, help="Lookback window in days (default: 180)")
    parser.add_argument("--limit", type=int, default=40, help="Max sent messages to inspect per target")
    parser.add_argument("--max-examples", type=int, default=6, help="Max style examples to keep per VIP")
    parser.add_argument("--write", action="store_true", help="Write discovered samples into config/rules.yaml")
    args = parser.parse_args()

    settings = Settings()
    rules = load_rules(settings.rules_path)
    provider = GmailProvider(settings.gmail_token_path, settings.gmail_credentials_path)
    svc = provider._service()

    targets: list[tuple[str, list[str]]] = []
    if args.to:
        targets.append((args.to, [args.to]))
    else:
        for vip in rules.vip_senders:
            if vip.emails:
                targets.append((vip.name, list(vip.emails)))

    if not targets:
        print("No VIP emails configured in rules.yaml and no --to email provided.")
        return 1

    updated_any = False
    for label, emails in targets:
        to_clause = " OR ".join(f"to:{e}" for e in emails)
        query = f"in:sent ({to_clause}) newer_than:{args.days}d"
        resp = svc.users().messages().list(userId="me", q=query, maxResults=args.limit).execute()
        ids = [m["id"] for m in (resp.get("messages") or [])]

        raw_samples: list[str] = []
        for mid in ids:
            full = svc.users().messages().get(userId="me", id=mid, format="full").execute()
            msg = parse_gmail_message(full)
            sample = extract_short_reply_sample(msg.body_text, msg.body_html)
            if sample:
                raw_samples.append(sample)

        best = dedup_samples(raw_samples, max_count=args.max_examples)
        print(f"\n=== Style Samples for '{label}' ({', '.join(emails)}) — scanned {len(ids)} sent emails ===")
        if not best:
            print("  (No short reply samples found in lookback window)")
            continue
        for i, s in enumerate(best, 1):
            print(f"  {i}. {s}")

        if args.write and not args.to:
            for vip in rules.vip_senders:
                if vip.name == label:
                    merged = dedup_samples(best + list(vip.style_examples), max_count=args.max_examples)
                    vip.style_examples = merged
                    updated_any = True

    if args.write and updated_any:
        rules_path = Path(settings.rules_path)
        if rules_path.exists():
            shutil.copy2(rules_path, rules_path.with_suffix(".yaml.bak"))
        save_rules(rules_path, rules)
        print(f"\nUpdated {rules_path} with learned style_examples (backup saved alongside).")
    elif args.write:
        print("\nTip: pass no --to flag to auto-merge into VIP entries in config/rules.yaml.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
