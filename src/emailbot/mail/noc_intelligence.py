"""Metric-aware local NOC alert intelligence (0 LLM tokens, 100% local).

Parses structured metrics directly out of NALO NOC / ServiceMonitor / NaloPay HTML
alert bodies to:
  1. Dynamically promote or demote severity based on REAL numbers (e.g. healthy 0.06s
     API latency -> FYI, >=3.0s spike -> Act now; bank LOW SUBMIT with >=20% failure ->
     escalate to Act now; mega blast >=100k recipients -> Act now).
  2. Produce tight, human-readable 1-2 line Telegram alert summaries instead of raw HTML.
  3. Compute granular deduplication keys (e.g. per USSD account+shortcode, per blast
     account/jobid, per bank, per ServiceMonitor host) to kill alert floods like 88x
     repeated USSD threshold emails.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Literal

from emailbot.mail.base import EmailMessage
from emailbot.security.sanitizer import sanitize_email_content


@dataclass
class SmartNocInsight:
    """Structured override produced when a known NOC template is parsed."""

    rule_name: str
    tier: Literal["act_now", "watch", "fyi"]
    summary: str
    dedup_key: str
    dedup_minutes: int
    notify_telegram: bool
    incident_entity: str = ""  # host / service / bank name for storm correlation


def _find_after_label(lines: list[str], label_prefix: str) -> str:
    low_pref = label_prefix.lower()
    for i, ln in enumerate(lines):
        low = ln.lower()
        if low.startswith(low_pref):
            rest = ln[len(label_prefix) :].lstrip(": ").strip()
            if rest:
                return rest
            if i + 1 < len(lines):
                return lines[i + 1].strip()
    return ""


def _parse_int(val: str) -> int | None:
    cleaned = re.sub(r"[^\d]", "", val or "")
    return int(cleaned) if cleaned else None


def _parse_float(val: str) -> float | None:
    m = re.search(r"(\d+(?:\.\d+)?)", val or "")
    return float(m.group(1)) if m else None


def _parse_api_latency(lines: list[str]) -> SmartNocInsight | None:
    """Parse API PROCESSING TIME table rows: (API_NAME, latency_seconds)."""
    latencies: list[tuple[str, float]] = []
    # Match paired lines like: ECOBANK \n 0.00030  OR inline "ECOBANK 0.00030"
    i = 0
    while i < len(lines):
        ln = lines[i].strip()
        inline = re.fullmatch(r"([A-Z][A-Z0-9_ -]{1,30})\s+(\d+\.\d+)", ln)
        if inline:
            latencies.append((inline.group(1).strip(), float(inline.group(2))))
            i += 1
            continue
        if (
            re.fullmatch(r"[A-Z][A-Z0-9_]{2,30}", ln)
            and ln not in {"API", "LATENCY", "TOTAL", "STATUS"}
            and i + 1 < len(lines)
            and re.fullmatch(r"\d+\.\d+", lines[i + 1].strip())
        ):
            latencies.append((ln, float(lines[i + 1].strip())))
            i += 2
            continue
        i += 1

    if not latencies:
        return None

    latencies.sort(key=lambda x: x[1], reverse=True)
    worst_api, worst_s = latencies[0]
    slow_crit = [(a, v) for a, v in latencies if v >= 3.0]
    slow_warn = [(a, v) for a, v in latencies if 1.0 <= v < 3.0]

    if slow_crit:
        top_str = ", ".join(f"{a}={v:.2f}s" for a, v in slow_crit[:4])
        return SmartNocInsight(
            rule_name="api_latency_spike",
            tier="act_now",
            summary=f"API latency spike (>=3s): {top_str}",
            dedup_key=f"api_latency_crit:{worst_api.lower()}",
            dedup_minutes=10,
            notify_telegram=True,
            incident_entity=f"API:{worst_api}",
        )
    if slow_warn:
        top_str = ", ".join(f"{a}={v:.2f}s" for a, v in slow_warn[:4])
        return SmartNocInsight(
            rule_name="api_latency_elevated",
            tier="watch",
            summary=f"Elevated API latency (1-3s): {top_str}",
            dedup_key=f"api_latency_warn:{worst_api.lower()}",
            dedup_minutes=30,
            notify_telegram=True,
            incident_entity=f"API:{worst_api}",
        )
    return SmartNocInsight(
        rule_name="api_latency_healthy",
        tier="fyi",
        summary=f"All {len(latencies)} APIs healthy (max {worst_api}={worst_s:.3f}s)",
        dedup_key="api_latency_ok",
        dedup_minutes=0,
        notify_telegram=False,
    )


def _parse_ussd_threshold(lines: list[str]) -> SmartNocInsight | None:
    account = _find_after_label(lines, "Account name")
    ext = _find_after_label(lines, "Extension")
    bal_raw = _find_after_label(lines, "Current balance")
    thresh_raw = _find_after_label(lines, "Threshold Set")
    if not account and not ext:
        return None

    bal = _parse_int(bal_raw)
    thresh = _parse_int(thresh_raw)
    acc_key = re.sub(r"[^a-z0-9]+", "_", f"{account}_{ext}".lower()).strip("_") or "unknown"
    summary = f"{account or 'Unknown'} ({ext or '?'}) — Balance: {bal if bal is not None else bal_raw} / Threshold: {thresh if thresh is not None else thresh_raw}"

    # Balance == 0 -> Watch (deduped 6 hours per account+shortcode to stop 88x spam!); >0 -> FYI
    if bal is not None and bal == 0:
        return SmartNocInsight(
            rule_name="ussd_balance_zero",
            tier="watch",
            summary=f"USSD balance exhausted (0): {summary}",
            dedup_key=f"ussd_zero:{acc_key}",
            dedup_minutes=360,
            notify_telegram=True,
            incident_entity=f"USSD:{account or ext}",
        )
    return SmartNocInsight(
        rule_name="ussd_threshold_low",
        tier="fyi",
        summary=f"USSD low balance: {summary}",
        dedup_key=f"ussd_low:{acc_key}",
        dedup_minutes=360,
        notify_telegram=False,
    )


def _parse_blast_attempt(lines: list[str]) -> SmartNocInsight | None:
    account = _find_after_label(lines, "Account name")
    rec_raw = _find_after_label(lines, "Number of recipients")
    count = _parse_int(rec_raw)
    if not account and count is None:
        return None

    acc_key = re.sub(r"[^a-z0-9]+", "_", (account or "unknown").lower()).strip("_")
    cnt_disp = f"{count:,}" if count is not None else (rec_raw or "?")
    if count is not None and count >= 100_000:
        return SmartNocInsight(
            rule_name="blast_attempt_mega",
            tier="act_now",
            summary=f"MEGA Blast Attempt: {account} — {cnt_disp} recipients",
            dedup_key=f"blast_mega:{acc_key}",
            dedup_minutes=15,
            notify_telegram=True,
            incident_entity=f"BLAST:{account}",
        )
    if count is not None and count >= 10_000:
        return SmartNocInsight(
            rule_name="blast_attempt_large",
            tier="watch",
            summary=f"Blast Attempt: {account} — {cnt_disp} recipients",
            dedup_key=f"blast_large:{acc_key}",
            dedup_minutes=30,
            notify_telegram=True,
            incident_entity=f"BLAST:{account}",
        )
    return SmartNocInsight(
        rule_name="blast_attempt_small",
        tier="fyi",
        summary=f"Small Blast Attempt: {account} — {cnt_disp} recipients",
        dedup_key=f"blast_small:{acc_key}",
        dedup_minutes=60,
        notify_telegram=False,
    )


def _parse_blast_update(subject: str, lines: list[str]) -> SmartNocInsight | None:
    text = "\n".join(lines)
    m_acc = re.search(r"blast\s+update\s+for\s+([A-Za-z0-9_.-]+)", subject + "\n" + text, re.I)
    account = m_acc.group(1) if m_acc else "unknown"

    def _pct_after(label: str) -> float | None:
        for i, ln in enumerate(lines):
            if ln.lower().startswith(label.lower()):
                window = " ".join(lines[i : i + 3])
                m = re.search(r"(\d+(?:\.\d+)?)\s*%", window)
                if m:
                    return float(m.group(1))
        return None

    total = None
    for i, ln in enumerate(lines):
        if ln.lower().startswith("total"):
            window = " ".join(lines[i : i + 2])
            total = _parse_int(window)
            if total is not None:
                break

    deliv = _pct_after("Delivered")
    ack = _pct_after("Acknowledged")
    undeliv = _pct_after("Undelivered") or 0.0
    expired = _pct_after("Expired") or 0.0
    rejected = _pct_after("Rejected") or 0.0
    fail_pct = undeliv + expired + rejected

    if total is None and deliv is None:
        return None

    tot_s = f"{total:,}" if total is not None else "?"
    summary = (
        f"Blast {account}: {tot_s} total | "
        f"Deliv {deliv if deliv is not None else '?'}% | "
        f"Ack {ack if ack is not None else '?'}% | "
        f"Fail/Exp {fail_pct:.1f}%"
    )
    acc_key = re.sub(r"[^a-z0-9]+", "_", account.lower()).strip("_")

    if fail_pct >= 15.0 or (total is not None and total >= 50_000 and deliv is not None and deliv < 10.0 and (ack or 0.0) < 20.0):
        return SmartNocInsight(
            rule_name="blast_update_failing",
            tier="act_now",
            summary=f"HIGH BLAST FAILURE — {summary}",
            dedup_key=f"blast_fail:{acc_key}",
            dedup_minutes=20,
            notify_telegram=True,
            incident_entity=f"BLAST:{account}",
        )
    if total is not None and total >= 100_000:
        return SmartNocInsight(
            rule_name="blast_update_large",
            tier="watch",
            summary=summary,
            dedup_key=f"blast_upd:{acc_key}",
            dedup_minutes=45,
            notify_telegram=True,
        )
    return SmartNocInsight(
        rule_name="blast_update_normal",
        tier="fyi",
        summary=summary,
        dedup_key=f"blast_ok:{acc_key}",
        dedup_minutes=60,
        notify_telegram=False,
    )


def _parse_delivery_anomaly(subject: str, lines: list[str]) -> SmartNocInsight | None:
    m_bank = re.search(r"(?:LOW|HIGH)\s+SUBMIT.*-\s*([A-Za-z0-9 _]+)$", subject, re.I)
    bank = m_bank.group(1).strip() if m_bank else "UNKNOWN"
    kind = "LOW SUBMIT" if "low submit" in subject.lower() else "HIGH SUBMIT"

    def _row_pct(code: str) -> float | None:
        for i, ln in enumerate(lines):
            if ln.upper().startswith(code):
                window = " ".join(lines[i : i + 3])
                m = re.search(r"(\d+(?:\.\d+)?)\s*%", window)
                if m:
                    return float(m.group(1))
        return None

    total = None
    for i, ln in enumerate(lines):
        if ln.upper().startswith("TOTAL"):
            window = " ".join(lines[i : i + 2])
            total = _parse_int(window)
            if total is not None:
                break

    deliv = _row_pct("DELIVRD")
    ack = _row_pct("ACK")
    undeliv = _row_pct("UNDELIV") or 0.0
    expired = _row_pct("EXPIRED") or 0.0
    rejected = _row_pct("REJECTD") or 0.0
    fail_pct = undeliv + expired + rejected

    if deliv is None and total is None:
        return None

    summary = (
        f"{kind} {bank}: {total if total is not None else '?'} msgs | "
        f"Deliv {deliv if deliv is not None else '?'}% | "
        f"Ack {ack if ack is not None else '?'}% | "
        f"Fail {fail_pct:.0f}%"
    )
    bank_key = re.sub(r"[^a-z0-9]+", "_", bank.lower()).strip("_")

    # Escalate to ACT NOW if high failure/rejection OR total > 0 with 0% delivered & 0% ack!
    if fail_pct >= 20.0 or (total and total >= 10 and (deliv or 0.0) == 0.0 and (ack or 0.0) == 0.0):
        return SmartNocInsight(
            rule_name="bank_sms_delivery_failure",
            tier="act_now",
            summary=f"SMS DELIVERY FAILURE — {summary}",
            dedup_key=f"sms_fail:{bank_key}",
            dedup_minutes=15,
            notify_telegram=True,
            incident_entity=f"BANK:{bank}",
        )
    return SmartNocInsight(
        rule_name="sms_delivery_anomaly",
        tier="watch",
        summary=summary,
        dedup_key=f"sms_anomaly:{bank_key}",
        dedup_minutes=30,
        notify_telegram=True,
    )


def _parse_stale_sms_jobs(subject: str, lines: list[str]) -> SmartNocInsight | None:
    cnt = _parse_int(_find_after_label(lines, "Total jobs found"))
    if cnt is None:
        m = re.search(r"(\d+)\s+found", subject, re.I)
        cnt = int(m.group(1)) if m else None
    job_ids = _find_after_label(lines, "Job IDs")
    if cnt is None and not job_ids:
        return None
    tier: Literal["act_now", "watch"] = "act_now" if (cnt is not None and cnt >= 5) else "watch"
    return SmartNocInsight(
        rule_name="stale_scheduled_sms_jobs",
        tier=tier,
        summary=f"Stale scheduled SMS jobs: {cnt or '?'} found (e.g. {job_ids[:60]})",
        dedup_key="stale_sms_jobs",
        dedup_minutes=60 if tier == "watch" else 15,
        notify_telegram=True,
        incident_entity="SMS:StaleJobs",
    )


def _parse_spam_detection(lines: list[str]) -> SmartNocInsight | None:
    user_acc = _find_after_label(lines, "User account")
    sender_id = _find_after_label(lines, "Sender ID")
    content = _find_after_label(lines, "Message content")
    if not user_acc and not sender_id:
        return None
    key = re.sub(r"[^a-z0-9]+", "_", f"{user_acc}_{sender_id}".lower()).strip("_") or "spam"
    return SmartNocInsight(
        rule_name="spam_detection_urgent",
        tier="act_now",
        summary=f"SPAM ALERT | Account: {user_acc or '?'} | Sender: {sender_id or '?'} | \"{content[:90]}\"",
        dedup_key=f"spam:{key}",
        dedup_minutes=15,
        notify_telegram=True,
        incident_entity=f"SPAM:{sender_id or user_acc}",
    )


def _parse_servicemonitor(subject: str, lines: list[str]) -> SmartNocInsight | None:
    m_host = re.search(r"\[CRITICAL\]\s*([A-Za-z0-9_.-]+)", subject, re.I)
    host = m_host.group(1) if m_host else "server"
    bullet = next((ln.lstrip("•-* ").strip() for ln in lines if ln.startswith(("•", "-", "*"))), "")
    summary = bullet[:180] if bullet else " | ".join(lines[:2])[:180]
    return SmartNocInsight(
        rule_name="servicemonitor_critical",
        tier="act_now",
        summary=summary or subject,
        dedup_key=f"servicemonitor:{host.lower()}",
        dedup_minutes=5,
        notify_telegram=True,
        incident_entity=f"HOST:{host}",
    )


def analyze_noc_alert_smart(msg: EmailMessage) -> SmartNocInsight | None:
    """Inspect a known automated NOC alert's structured metrics locally (0 LLM tokens)."""
    subj_low = msg.subject.lower()
    from_low = f"{msg.from_name} {msg.from_email}".lower()

    san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=4000)
    lines = [ln.strip() for ln in san.text.splitlines() if ln.strip()]

    if "servicemonitor" in from_low and ("critical" in subj_low or "alert" in subj_low):
        return _parse_servicemonitor(msg.subject, lines)
    if "api latency" in subj_low:
        return _parse_api_latency(lines)
    if "ussd threshold limit" in subj_low:
        return _parse_ussd_threshold(lines)
    if "blast attempt" in subj_low:
        return _parse_blast_attempt(lines)
    if "blast update" in subj_low:
        return _parse_blast_update(msg.subject, lines)
    if "low submit" in subj_low or "high submit" in subj_low:
        return _parse_delivery_anomaly(msg.subject, lines)
    if "stale scheduled sms jobs" in subj_low:
        return _parse_stale_sms_jobs(msg.subject, lines)
    if "spam detection" in subj_low:
        return _parse_spam_detection(lines)
    return None
