"""Zero-token NOC entity extraction, incident fingerprinting, and recovery detection."""

from __future__ import annotations

import re
from typing import Any

# Common NALO / NOC server hostnames & cluster nodes
_SERVER_RE = re.compile(
    r"\b("
    r"[A-Za-z][A-Za-z0-9_-]*-(?:s\d+|TheBoss|0\d+|\d{2})"
    r"|bulksms-\d+"
    r"|smsboc_kannel\d+"
    r"|deadend\d+"
    r"|kannel[-_]?\d+"
    r"|smpp[-_]?\d+"
    r"|nalo(?:pay|sms|ussd|db|api)[-_]?\d+"
    r")\b",
    re.IGNORECASE,
)
_IP_RE = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
_SENDER_ID_RE = re.compile(r"(?:SENDER(?:\s+ID)?|FROM\s+SENDER)\s*[:=]\s*([A-Za-z0-9_.-]{3,24})", re.IGNORECASE)
_MSISDN_RE = re.compile(r"\b(?:233[235]\d{8}|0[235]\d{8})\b")
_CASE_RE = re.compile(r"\b(?:Case|Decision|Ticket|Incident)\s*#\s*(\d{4,10})\b", re.IGNORECASE)
_LB_ID_RE = re.compile(r"Load\s+Balancer\s*\(ID:\s*(\d+)\)", re.IGNORECASE)

_LOW_HIGH_SUBMIT_RE = re.compile(r"(?:LOW|HIGH)\s+SUBMIT!*\s*[-–—].*[-–—]\s*([A-Za-z0-9_ &.-]{2,40})", re.IGNORECASE)
_BLAST_CLIENT_RE = re.compile(r"BLAST\s+(?:UPDATE|ATTEMPT|ALERT)\s+(?:for|by|on)?\s*([A-Za-z0-9_.-]{2,40})", re.IGNORECASE)
_NALOPAY_MERCHANT_RE = re.compile(r"Case\s+opened:\s*\w+\s*[—–-]\s*([A-Za-z0-9_ &.-]{2,50})", re.IGNORECASE)
_USSD_ACCOUNT_RE = re.compile(r"USSD\s+THRESHOLD\s+LIMIT.*?(?:for|account|client)?\s*[:\-]?\s*([A-Za-z0-9_.-]{2,32})", re.IGNORECASE)
_SERVICEMONITOR_HOST_RE = re.compile(r"\[(?:CRITICAL|WARNING|OK|RESOLVED|RECOVERY)\]\s*([A-Za-z0-9_.-]{3,40})", re.IGNORECASE)
_LB_SERVER_RE = re.compile(r"Server\s+(?:ADDED|REMOVED|DOWN|UP)\s*[-–—:]?\s*(?:Server\s+)?([A-Za-z0-9_.-]{3,40})", re.IGNORECASE)

_RECOVERY_RE = re.compile(
    r"(?:Server\s+ADDED\b|ADDED\s+back\s+to\s+Load\s+Balancer|\b\[(?:OK|RECOVERY|RESOLVED)\]\b|"
    r"\bRECOVERED\b|\bAUTO-RECOVERED\b|\bload\s+normalized\b|\bback\s+online\b|\brestored\b)",
    re.IGNORECASE,
)


def extract_entities(subject: str, body: str = "") -> list[dict[str, str]]:
    """Extract clickable operational entities (server, ip, client, sender_id, msisdn, case_id)."""
    combined = f"{subject}\n{body[:4000]}"
    found: list[dict[str, str]] = []
    seen: set[tuple[str, str]] = set()

    def _add(kind: str, value: str) -> None:
        v = value.strip(" .,;:()[]{}")
        if not v or len(v) < 2:
            return
        key = (kind, v.lower())
        if key in seen:
            return
        seen.add(key)
        found.append({"type": kind, "value": v})

    # Structured subject/body patterns first (highest precision)
    for m in _SERVICEMONITOR_HOST_RE.finditer(subject):
        host = m.group(1)
        if not host.isdigit() and host.lower() not in {"server", "alerts", "alert"}:
            _add("server", host)

    for m in _LB_SERVER_RE.finditer(combined):
        if m.group(1).lower() not in {"load", "balancer"}:
            _add("server", m.group(1))

    for m in _SERVER_RE.finditer(combined):
        _add("server", m.group(1))

    for m in _LOW_HIGH_SUBMIT_RE.finditer(subject):
        _add("client", m.group(1).strip().upper())

    for m in _BLAST_CLIENT_RE.finditer(subject):
        _add("client", m.group(1).strip())

    for m in _NALOPAY_MERCHANT_RE.finditer(subject):
        _add("client", m.group(1).strip())

    for m in _SENDER_ID_RE.finditer(combined):
        _add("sender_id", m.group(1))

    for m in _CASE_RE.finditer(combined):
        _add("case_id", f"#{m.group(1)}")

    for m in _LB_ID_RE.finditer(combined):
        _add("lb_id", m.group(1))

    for m in _IP_RE.finditer(combined):
        ip = m.group(0)
        parts = ip.split(".")
        if all(p.isdigit() and 0 <= int(p) <= 255 for p in parts):
            _add("ip", ip)

    for m in _MSISDN_RE.finditer(combined):
        _add("msisdn", m.group(0))

    return found[:12]


def is_recovery_signal(subject: str, summary: str = "") -> bool:
    """Return True if an alert signals recovery / normalization of a prior outage."""
    return bool(_RECOVERY_RE.search(f"{subject} {summary}"))


def canonical_incident_key(
    subject: str, summary: str = "", category: str = ""
) -> tuple[str, str, str] | None:
    """Map an alert email into (incident_key, human_title, incident_kind) for War-Room stitching.

    Returns None for pure routine FYI noise that should not clutter the Incident War-Room.
    """
    subj = (subject or "").strip()
    summ = (summary or "").strip()
    low = subj.lower()

    # Load Balancer Server REMOVED <-> ADDED stitches onto the EXACT same server key!
    if "load balancer alert" in low:
        m = _LB_SERVER_RE.search(f"{subj} {summ}")
        host = m.group(1) if m else "load-balancer"
        return (f"server:{host.lower()}", f"Load Balancer · {host}", "server")

    # ServiceMonitor critical/warning/ok alerts stitch by hostname
    if "servicemonitor" in low or "[critical]" in low or "[ok]" in low or "server alert" in low:
        m = _SERVICEMONITOR_HOST_RE.search(subj)
        host = m.group(1) if m else ""
        if not host or host.isdigit():
            sm = _SERVER_RE.search(f"{subj} {summ}")
            host = sm.group(1) if sm else "multi-server"
        return (f"server:{host.lower()}", f"Server Alert · {host}", "server")

    # SMS Delivery LOW/HIGH SUBMIT stitches per bank/client
    m_sub = _LOW_HIGH_SUBMIT_RE.search(subj)
    if m_sub:
        client = m_sub.group(1).strip().upper()
        return (f"sms_submit:{client.lower()}", f"SMS Submit Anomaly · {client}", "sms_route")

    # Blast Attempt / Blast Update stitches per blast account
    m_bl = _BLAST_CLIENT_RE.search(subj)
    if m_bl:
        client = m_bl.group(1).strip()
        return (f"blast:{client.lower()}", f"SMS Blast · {client}", "blast")

    # NaloPay monitoring case
    m_np = _NALOPAY_MERCHANT_RE.search(subj)
    if m_np:
        merchant = m_np.group(1).strip()
        return (f"nalopay:{merchant.lower()}", f"NaloPay Review · {merchant}", "nalopay")

    # API Latency
    if "api latency" in low:
        return ("api_latency:global", "API Latency Spike", "latency")

    # Spam detection
    if "spam detection" in low:
        return ("spam:sms_gateway", "SMS Spam Detection", "security")

    # USSD Threshold
    if "ussd threshold" in low:
        m_u = _USSD_ACCOUNT_RE.search(f"{subj} {summ}")
        acct = m_u.group(1) if m_u else "gateway"
        return (f"ussd:{acct.lower()}", f"USSD Threshold · {acct}", "ussd")

    # Stale scheduled SMS jobs
    if "stale scheduled sms" in low:
        return ("sms_jobs:stale", "Stale Scheduled SMS Jobs", "sms_route")

    # Any remaining Act Now, Watch, or VIP escalation gets its own stitched card by normalized subject
    if category in {"noc_act_now", "noc_watch", "vip"}:
        stem = re.sub(r"^(?:re|fwd?)\s*:\s*", "", subj, flags=re.IGNORECASE).strip()
        norm = re.sub(r"[^a-z0-9]+", "_", stem.lower()).strip("_")[:48] or "incident"
        kind = "vip" if category == "vip" else "noc"
        return (f"{kind}:{norm}", stem[:80] or "Active Alert", kind)

    return None
