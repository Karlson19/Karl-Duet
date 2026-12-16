"""Live Incident War-Room stitching, Shift Handover generator, and zero-token NOC/VIP Analytics."""

from __future__ import annotations

from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from emailbot.mail.noc_entities import (
    canonical_incident_key,
    extract_entities,
    is_recovery_signal,
)


def _parse_iso(val: str | None) -> datetime:
    if not val:
        return datetime.now(timezone.utc)
    try:
        dt = datetime.fromisoformat(val)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return datetime.now(timezone.utc)


def _get_tz(tz_name: str) -> Any:
    try:
        return ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        return timezone.utc


def build_live_incidents(
    messages: list[dict[str, Any]],
    resolved_map: dict[str, str] | None = None,
) -> list[dict[str, Any]]:
    """Stitch chronologically ordered alert rows into living Incident Cards with auto-recovery."""
    resolved = resolved_map or {}
    # Sort oldest -> newest so recovery transitions replay cleanly
    ordered = sorted(messages, key=lambda m: str(m.get("processed_at") or ""))

    incidents: dict[str, dict[str, Any]] = {}
    for row in ordered:
        cat = str(row.get("category") or "")
        subj = str(row.get("subject") or "")
        summ = str(row.get("summary") or "")
        ts_str = str(row.get("processed_at") or "")
        ts = _parse_iso(ts_str)
        mid = str(row.get("message_id") or "")

        # Allow recovery emails even if triaged as noc_fyi (e.g. "Server ADDED")
        recovered = is_recovery_signal(subj, summ)
        if cat == "noc_fyi" and not recovered:
            continue

        mapped = canonical_incident_key(subj, summ, cat)
        if mapped is None:
            continue
        key, title, kind = mapped

        entities = extract_entities(subj, summ)
        existing = incidents.get(key)
        if existing is None:
            if recovered:
                # Recovery signal with no prior outage in window still records cleanly as recovered
                initial_status = "recovered"
                sev = "watch"
            elif cat in {"noc_act_now", "vip"}:
                initial_status = "active"
                sev = "critical"
            else:
                initial_status = "degraded"
                sev = "watch"
            incidents[key] = {
                "key": key,
                "title": title,
                "kind": kind,
                "status": initial_status,  # active | degraded | recovered | resolved
                "severity": sev,  # critical | watch
                "occurrence_count": 1,
                "flap_count": 0,
                "first_seen": ts_str,
                "last_seen": ts_str,
                "recovered_at": ts_str if recovered else None,
                "recovery_minutes": 0 if recovered else None,
                "latest_message_id": mid,
                "latest_subject": subj,
                "latest_summary": summ or subj,
                "latest_sender": str(row.get("sender") or ""),
                "entities": entities,
                "_last_active_dt": None if recovered else ts,
                "_seen_entities": {(e["type"], e["value"].lower()) for e in entities},
            }
            continue

        existing["occurrence_count"] += 1
        existing["last_seen"] = ts_str
        existing["latest_message_id"] = mid
        existing["latest_subject"] = subj
        if summ:
            existing["latest_summary"] = summ
        existing["latest_sender"] = str(row.get("sender") or "")

        for ent in entities:
            ek = (ent["type"], ent["value"].lower())
            if ek not in existing["_seen_entities"] and len(existing["entities"]) < 10:
                existing["_seen_entities"].add(ek)
                existing["entities"].append(ent)

        if recovered:
            prev_active = existing["_last_active_dt"]
            existing["status"] = "recovered"
            existing["recovered_at"] = ts_str
            if prev_active is not None:
                mins = max(1, int(round((ts - prev_active).total_seconds() / 60.0)))
                existing["recovery_minutes"] = mins
        else:
            if existing["status"] == "recovered":
                existing["flap_count"] += 1
            if cat in {"noc_act_now", "vip"}:
                existing["status"] = "active"
                existing["severity"] = "critical"
            elif existing["status"] != "active":
                existing["status"] = "degraded"
            if existing["_last_active_dt"] is None or existing["status"] != "recovered":
                existing["_last_active_dt"] = existing["_last_active_dt"] or ts

    # Apply manual resolutions (unless a newer alert arrived after the resolution timestamp)
    result: list[dict[str, Any]] = []
    for inc in incidents.values():
        res_ts = resolved.get(inc["key"])
        if res_ts and _parse_iso(res_ts) >= _parse_iso(inc["last_seen"]):
            inc["status"] = "resolved"
        inc.pop("_last_active_dt", None)
        inc.pop("_seen_entities", None)
        result.append(inc)

    status_rank = {"active": 0, "degraded": 1, "recovered": 2, "resolved": 3}
    sev_rank = {"critical": 0, "watch": 1}
    result.sort(
        key=lambda x: (
            status_rank.get(x["status"], 9),
            sev_rank.get(x["severity"], 9),
            x["last_seen"],
        )
    )
    # Within same status+severity, newest last_seen first
    result.sort(key=lambda x: x["last_seen"], reverse=True)
    result.sort(key=lambda x: (status_rank.get(x["status"], 9), sev_rank.get(x["severity"], 9)))
    return result


def build_shift_handover(
    *,
    incidents: list[dict[str, Any]],
    followups: list[Any],
    pending: list[Any],
    messages: list[dict[str, Any]],
    hours: int = 12,
    tz_name: str = "Africa/Accra",
    owner_name: str = "On-Call Engineer",
) -> dict[str, Any]:
    """Build a crisp WhatsApp / Slack / Email-ready NOC Shift Handover report."""
    tz = _get_tz(tz_name)
    now_local = datetime.now(timezone.utc).astimezone(tz)
    ts_label = now_local.strftime("%Y-%m-%d %H:%M %Z")

    active = [i for i in incidents if i["status"] == "active"]
    degraded = [i for i in incidents if i["status"] == "degraded"]
    recovered = [i for i in incidents if i["status"] in {"recovered", "resolved"}]
    fyi_count = sum(1 for m in messages if m.get("category") == "noc_fyi")

    lines: list[str] = [
        f"📋 *NOC SHIFT HANDOVER — {owner_name}*",
        f"🕒 Generated: {ts_label} (Last {hours}h)",
        f"📊 Total Triaged: {len(messages)} ({fyi_count} routine FYI filtered automatically)",
        "",
    ]

    lines.append(f"🔴 *ACTIVE CRITICAL INCIDENTS ({len(active)})*")
    if active:
        for inc in active[:8]:
            flaps = f" · flapped {inc['flap_count']}×" if inc["flap_count"] else ""
            lines.append(f"• {inc['title']} (×{inc['occurrence_count']}{flaps}) — {inc['latest_summary'][:110]}")
    else:
        lines.append("• None — all critical systems nominal.")
    lines.append("")

    if degraded:
        lines.append(f"🟡 *WATCH / DEGRADED ({len(degraded)})*")
        for inc in degraded[:6]:
            lines.append(f"• {inc['title']} (×{inc['occurrence_count']}) — {inc['latest_summary'][:100]}")
        lines.append("")

    lines.append(f"🟢 *AUTO-RECOVERED / RESOLVED ({len(recovered)})*")
    if recovered:
        for inc in recovered[:8]:
            dur = f" in {inc['recovery_minutes']}m" if inc.get("recovery_minutes") else ""
            lines.append(f"• {inc['title']} — {inc['status'].upper()}{dur} (×{inc['occurrence_count']})")
    else:
        lines.append("• None in this window.")
    lines.append("")

    lines.append(f"⏰ *OPEN VIP / BOSS FOLLOW-UPS ({len(followups)})*")
    if followups:
        for fu in followups[:6]:
            subj = fu.subject if hasattr(fu, "subject") else str(fu.get("subject", ""))
            recip = fu.recipient if hasattr(fu, "recipient") else str(fu.get("recipient", ""))
            lines.append(f"• {subj} ({recip})")
    else:
        lines.append("• All VIP threads updated.")

    if pending:
        lines.append("")
        lines.append(f"📝 *PENDING APPROVAL DRAFTS ({len(pending)})*")
        for act in pending[:5]:
            subj = act.subject if hasattr(act, "subject") else str(act.get("subject", ""))
            lines.append(f"• {subj}")

    report_text = "\n".join(lines).strip()
    return {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "lookback_hours": hours,
        "active_count": len(active),
        "degraded_count": len(degraded),
        "recovered_count": len(recovered),
        "open_followups": len(followups),
        "open_pending": len(pending),
        "noise_filtered": fyi_count,
        "report_text": report_text,
    }


def build_analytics(
    *,
    messages: list[dict[str, Any]],
    followups: list[dict[str, Any]],
    pending_rows: list[dict[str, Any]],
    days: int = 7,
    tz_name: str = "Africa/Accra",
) -> dict[str, Any]:
    """Compute zero-token NOC & VIP SLA analytics directly from SQLite records."""
    tz = _get_tz(tz_name)
    hourly = [0] * 24
    cat_counts: Counter[str] = Counter()
    source_counts: Counter[str] = Counter()
    source_sev: dict[str, str] = {}

    for row in messages:
        cat = str(row.get("category") or "other")
        cat_counts[cat] += 1
        dt = _parse_iso(row.get("processed_at")).astimezone(tz)
        hourly[dt.hour] += 1

        mapped = canonical_incident_key(
            str(row.get("subject") or ""),
            str(row.get("summary") or ""),
            cat,
        )
        if mapped:
            _, title, _ = mapped
            source_counts[title] += 1
            if cat in {"noc_act_now", "vip"} or title not in source_sev:
                source_sev[title] = "critical" if cat in {"noc_act_now", "vip"} else "watch"

    total_messages = len(messages)
    noise_crushed = cat_counts.get("noc_fyi", 0)
    # Conservative time-saved estimate: 12s per routine FYI skipped + 35s per Watch/Act Now triaged
    seconds_saved = (
        noise_crushed * 12
        + cat_counts.get("noc_watch", 0) * 25
        + cat_counts.get("noc_act_now", 0) * 35
        + cat_counts.get("vip", 0) * 60
    )
    minutes_saved = round(seconds_saved / 60.0, 1)

    # VIP SLA calculations from pending_actions where vip_email != ''
    vip_actions = [p for p in pending_rows if str(p.get("vip_email") or "").strip()]
    sent_latencies: list[float] = []
    under_3m = 0
    for p in vip_actions:
        if p.get("status") in {"sent", "aborted_user_replied"}:
            c_dt = _parse_iso(p.get("created_at"))
            u_dt = _parse_iso(p.get("updated_at"))
            delta = max(1.0, (u_dt - c_dt).total_seconds())
            if delta <= 3600:  # Ignore stale outliers > 1h
                sent_latencies.append(delta)
                if delta <= 240:
                    under_3m += 1

    avg_ack_seconds = int(round(sum(sent_latencies) / len(sent_latencies))) if sent_latencies else 0
    sla_pct = int(round((under_3m / len(sent_latencies)) * 100)) if sent_latencies else 100

    top_sources = [
        {"name": name, "count": count, "severity": source_sev.get(name, "watch")}
        for name, count in source_counts.most_common(8)
    ]

    return {
        "days": days,
        "timezone": tz_name,
        "total_processed": total_messages,
        "noise_crushed": noise_crushed,
        "minutes_saved": minutes_saved,
        "category_counts": {
            "noc_act_now": cat_counts.get("noc_act_now", 0),
            "noc_watch": cat_counts.get("noc_watch", 0),
            "noc_fyi": cat_counts.get("noc_fyi", 0),
            "vip": cat_counts.get("vip", 0),
            "human": cat_counts.get("human", 0),
        },
        "hourly_heatmap": hourly,
        "top_sources": top_sources,
        "vip_sla": {
            "total_vip_threads": len(vip_actions),
            "responded_count": len(sent_latencies),
            "avg_ack_seconds": avg_ack_seconds,
            "sla_under_4m_pct": sla_pct,
            "open_followups": sum(1 for f in followups if f.get("status") in {"open", "reminded"}),
            "resolved_followups": sum(1 for f in followups if f.get("status") in {"resolved", "dismissed"}),
        },
    }
