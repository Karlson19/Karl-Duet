"""Live Blast Velocity & Stall Detector + Weekly Proof-of-Work Executive Digest."""

from __future__ import annotations

import re
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from bs4 import BeautifulSoup

KV_LAST_WEEKLY_DIGEST = "last_weekly_digest_iso_week"


def _parse_iso(val: str | None) -> datetime:
    if not val:
        return datetime.now(timezone.utc)
    try:
        dt = datetime.fromisoformat(val)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return datetime.now(timezone.utc)


def _to_int(raw: str) -> int:
    digits = re.sub(r"[^\d]", "", raw or "")
    return int(digits) if digits else 0


def _to_pct(raw: str) -> float:
    m = re.search(r"(\d+(?:\.\d+)?)", raw or "")
    return float(m.group(1)) if m else 0.0


def extract_blast_telemetry(
    *,
    subject: str,
    body_text: str,
    body_html: str,
    clean_body: str,
) -> dict[str, Any] | None:
    """Extract structured metrics + job_id from a NALO BLAST UPDATE email (0 tokens)."""
    subj = (subject or "").strip()
    if "blast update" not in subj.lower():
        return None

    m_acc = re.search(r"blast\s+update\s+for\s+([A-Za-z0-9_.-]+)", subj + "\n" + clean_body, re.I)
    account = m_acc.group(1) if m_acc else "unknown"

    m_job = re.search(r"jobid\s*(?:=>|:)\s*([A-Za-z0-9_.-]+)", clean_body + "\n" + body_text, re.I)
    job_id = m_job.group(1).strip() if m_job else ""

    total = 0
    delivered = 0
    delivered_pct = 0.0
    acknowledged = 0
    ack_pct = 0.0
    failed_pct = 0.0

    raw_html = body_html or (body_text if ("<" in body_text and ">" in body_text) else "")
    if raw_html:
        soup = BeautifulSoup(raw_html, "html.parser")
        for tr in soup.find_all("tr"):
            cells = [" ".join(c.get_text(" ", strip=True).split()) for c in tr.find_all(["th", "td"])]
            cells = [c for c in cells if c]
            if len(cells) < 2:
                continue
            key = cells[0].lower().rstrip(":- ")
            cnt = _to_int(cells[1])
            pct = _to_pct(cells[2]) if len(cells) > 2 else 0.0
            if key == "total":
                total = cnt
            elif key.startswith("deliv"):
                delivered, delivered_pct = cnt, pct
            elif key.startswith("ack"):
                acknowledged, ack_pct = cnt, pct
            elif key.startswith(("undeliv", "expir", "reject", "fail")):
                failed_pct += pct

    if total == 0 and delivered_pct == 0.0:
        # Fallback plain-line extraction
        lines = [ln.strip() for ln in clean_body.splitlines() if ln.strip()]
        for i, ln in enumerate(lines):
            low = ln.lower()
            window = " ".join(lines[i : i + 3])
            if low.startswith("total") and total == 0:
                total = _to_int(" ".join(lines[i : i + 2]))
            elif low.startswith("delivered") and delivered_pct == 0.0:
                delivered_pct = _to_pct(window)
                m_cnt = re.search(r"delivered\D*(\d[\d,]*)", window, re.I)
                if m_cnt:
                    delivered = _to_int(m_cnt.group(1))
            elif low.startswith("acknowledged") and ack_pct == 0.0:
                ack_pct = _to_pct(window)
            elif low.startswith(("undelivered", "expired", "rejected")):
                failed_pct += _to_pct(window)

    if total == 0 and delivered_pct == 0.0:
        return None

    job_key = f"job:{job_id.lower()}" if job_id else f"acct:{account.lower()}"
    return {
        "job_key": job_key,
        "job_id": job_id,
        "account": account,
        "total": total,
        "delivered": delivered,
        "delivered_pct": round(delivered_pct, 2),
        "acknowledged": acknowledged,
        "ack_pct": round(ack_pct, 2),
        "failed_pct": round(failed_pct, 2),
    }


def evaluate_blast_velocity(
    current: dict[str, Any],
    prior_snapshots: list[dict[str, Any]],
    *,
    now: datetime | None = None,
) -> dict[str, Any]:
    """Compare current blast snapshot against prior snapshots to compute velocity, ETA, and stall status."""
    cur_dt = now or _parse_iso(current.get("recorded_at"))
    total = int(current.get("total") or 0)
    cur_deliv = int(current.get("delivered") or 0)
    cur_pct = float(current.get("delivered_pct") or 0.0)
    fail_pct = float(current.get("failed_pct") or 0.0)

    delta_delivered = 0
    delta_pct = 0.0
    elapsed_min = 0.0
    rate_per_min = 0.0
    eta_minutes: int | None = None
    is_stalled = False

    if prior_snapshots:
        prev = prior_snapshots[-1]
        prev_dt = _parse_iso(prev.get("recorded_at"))
        elapsed_min = max(0.5, (cur_dt - prev_dt).total_seconds() / 60.0)
        delta_delivered = max(0, cur_deliv - int(prev.get("delivered") or 0))
        delta_pct = round(cur_pct - float(prev.get("delivered_pct") or 0.0), 2)
        rate_per_min = round(delta_delivered / elapsed_min, 1)

        if cur_pct < 95.0 and rate_per_min > 0 and total > cur_deliv:
            rem = max(0, int(total * 0.95) - cur_deliv)
            eta_minutes = max(1, int(round(rem / rate_per_min)))

        # Stall condition: significant campaign (<92% delivered), >= 8m elapsed, < 1.0% movement
        if total >= 10_000 and cur_pct < 92.0 and elapsed_min >= 8.0 and delta_pct < 1.0:
            is_stalled = True

    if is_stalled:
        status = "stalled"
    elif fail_pct >= 15.0:
        status = "failing"
    elif cur_pct >= 92.0 or (cur_pct + float(current.get("ack_pct") or 0.0) >= 98.0 and cur_pct >= 80.0):
        status = "completed"
    else:
        status = "moving"

    return {
        "status": status,
        "is_stalled": is_stalled,
        "delta_delivered": delta_delivered,
        "delta_pct": delta_pct,
        "elapsed_minutes": round(elapsed_min, 1),
        "rate_per_min": rate_per_min,
        "eta_minutes": eta_minutes,
    }


def aggregate_blast_campaigns(snapshots: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Aggregate chronological blast_snapshots rows into live campaign progress cards."""
    grouped: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for row in snapshots:
        grouped[str(row.get("job_key") or "unknown")].append(row)

    campaigns: list[dict[str, Any]] = []
    for job_key, rows in grouped.items():
        rows.sort(key=lambda r: str(r.get("recorded_at") or ""))
        latest = rows[-1]
        prior = rows[:-1]
        vel = evaluate_blast_velocity(latest, prior)
        sparkline = [round(float(r.get("delivered_pct") or 0.0), 1) for r in rows[-12:]]
        campaigns.append(
            {
                "job_key": job_key,
                "job_id": str(latest.get("job_id") or ""),
                "account": str(latest.get("account") or "unknown"),
                "latest_message_id": str(latest.get("message_id") or ""),
                "total": int(latest.get("total") or 0),
                "delivered": int(latest.get("delivered") or 0),
                "delivered_pct": round(float(latest.get("delivered_pct") or 0.0), 2),
                "ack_pct": round(float(latest.get("ack_pct") or 0.0), 2),
                "failed_pct": round(float(latest.get("failed_pct") or 0.0), 2),
                "snapshot_count": len(rows),
                "first_seen": str(rows[0].get("recorded_at") or ""),
                "last_seen": str(latest.get("recorded_at") or ""),
                "sparkline": sparkline,
                **vel,
            }
        )

    rank = {"stalled": 0, "failing": 1, "moving": 2, "completed": 3}
    campaigns.sort(key=lambda c: c["last_seen"], reverse=True)
    campaigns.sort(key=lambda c: rank.get(c["status"], 9))
    return campaigns


def build_weekly_digest(
    *,
    analytics: dict[str, Any],
    incidents: list[dict[str, Any]],
    blasts: list[dict[str, Any]],
    owner_name: str = "On-Call Engineer",
    tz_name: str = "Africa/Accra",
    days: int = 7,
) -> dict[str, Any]:
    """Generate a Friday Proof-of-Work Weekly Executive Ops Digest (0 LLM tokens)."""
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc

    now_local = datetime.now(timezone.utc).astimezone(tz)
    week_label = now_local.strftime("Week %W · %b %d, %Y")

    total = int(analytics.get("total_processed") or 0)
    noise = int(analytics.get("noise_crushed") or 0)
    mins_saved = float(analytics.get("minutes_saved") or 0.0)
    hours_saved = round(mins_saved / 60.0, 1)
    vip_sla = analytics.get("vip_sla") or {}
    sla_pct = int(vip_sla.get("sla_under_4m_pct") or 100)
    avg_ack_s = int(vip_sla.get("avg_ack_seconds") or 0)
    top_sources = analytics.get("top_sources") or []

    recovered = [i for i in incidents if i.get("status") in {"recovered", "resolved"}]
    mttr_vals = [int(i["recovery_minutes"]) for i in recovered if i.get("recovery_minutes")]
    avg_mttr = int(round(sum(mttr_vals) / len(mttr_vals))) if mttr_vals else 0
    stalled_blasts = [b for b in blasts if b.get("status") == "stalled"]

    ack_str = f"{avg_ack_s // 60}m {avg_ack_s % 60}s" if avg_ack_s >= 60 else (f"{avg_ack_s}s" if avg_ack_s > 0 else "N/A")

    lines = [
        f"🏆 *WEEKLY NOC IMPACT REPORT — {owner_name}*",
        f"_{week_label} (Last {days} days)_",
        "",
        "📊 *OPERATIONAL VOLUME*",
        f"• Total Emails & Alerts Triaged: *{total:,}*",
        f"• Routine Noise Filtered Silently: *{noise:,}* (~*{hours_saved}h* saved)",
        f"• Incidents Tracked: *{len(incidents)}* ({len(recovered)} recovered/resolved{f', avg MTTR {avg_mttr}m' if avg_mttr else ''})",
        f"• SMS Blast Campaigns Tracked: *{len(blasts)}*{f' ({len(stalled_blasts)} stall caught)' if stalled_blasts else ''}",
        "",
        "⚡ *LEADERSHIP / VIP SLA*",
        f"• On-Time Ack SLA (<4 min): *{sla_pct}%*",
        f"• Avg VIP Response Latency: *{ack_str}*",
        f"• Follow-Ups Resolved: *{vip_sla.get('resolved_followups', 0)}* (Open: {vip_sla.get('open_followups', 0)})",
    ]
    if top_sources:
        lines.append("")
        lines.append("🔥 *TOP CHRONIC TRENDS SPOTTED*")
        for src in top_sources[:5]:
            lines.append(f"• {src['name']} — ×{src['count']}")

    return {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "week_label": week_label,
        "days": days,
        "total_triaged": total,
        "noise_crushed": noise,
        "hours_saved": hours_saved,
        "incidents_handled": len(incidents),
        "recovered_count": len(recovered),
        "avg_mttr_minutes": avg_mttr,
        "blasts_monitored": len(blasts),
        "blasts_stalled": len(stalled_blasts),
        "vip_sla_pct": sla_pct,
        "avg_vip_ack_seconds": avg_ack_s,
        "top_chronic": top_sources[:5],
        "report_text": "\n".join(lines).strip(),
    }


def should_fire_weekly_digest(
    *,
    last_sent_iso_week: str | None,
    tz_name: str = "Africa/Accra",
    now: datetime | None = None,
) -> str | None:
    """Return ISO week key (e.g. '2026-W50') if it is Friday >= 17:00 local and not sent yet."""
    ts = now or datetime.now(timezone.utc)
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    local = ts.astimezone(tz)
    if local.weekday() != 4:  # Friday == 4
        return None
    if local.hour < 17:
        return None
    iso_y, iso_w, _ = local.isocalendar()
    week_key = f"{iso_y}-W{iso_w:02d}"
    if last_sent_iso_week == week_key:
        return None
    return week_key
