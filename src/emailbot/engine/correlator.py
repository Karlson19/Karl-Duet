"""Root-Cause Blast-Radius Correlator + 1-Tap Post-Mortem / RCA Report Generator.

Zero-token causal clustering connects upstream server/LB/SMSC triggers with downstream bank
and client alerts arriving within a 20-minute blast window, then formats a ready-to-share RCA.
"""

from __future__ import annotations

import hashlib
import re
from datetime import datetime, timedelta, timezone
from typing import Any

from emailbot.mail.noc_entities import extract_entities


UPSTREAM_HINTS = (
    "load balancer",
    "server removed",
    "server added",
    "load average",
    "critical",
    "gekpenya",
    "bulksms",
    "zanmareka",
    "kannel",
    "smsc",
    "api latency",
    "endpoint down",
    "timeout",
    "unreachable",
)

DOWNSTREAM_HINTS = (
    "low submit",
    "high submit",
    "delivery report",
    "pending delivery",
    "route performance",
    "bounced",
    "spam detection",
    "blast update",
    "nalopay",
    "case opened",
)


def _parse_iso(val: str) -> datetime | None:
    if not val:
        return None
    try:
        dt = datetime.fromisoformat(val.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except ValueError:
        return None


def _alert_role(subject: str, summary: str) -> str:
    blob = f"{subject} {summary}".lower()
    if any(k in blob for k in UPSTREAM_HINTS):
        return "upstream"
    if any(k in blob for k in DOWNSTREAM_HINTS):
        return "downstream"
    return "symptom"


def _is_recovery(subject: str) -> bool:
    low = subject.lower()
    return any(k in low for k in ("server added", "recovered", "resolved", "back online", "normalized"))


def correlate_root_causes(
    rows: list[dict[str, Any]],
    *,
    window_minutes: int = 20,
) -> list[dict[str, Any]]:
    """Cluster recent alerts into causal blast-radius incidents (100% zero-token)."""
    events: list[dict[str, Any]] = []
    for r in rows:
        cat = str(r.get("category") or "")
        if cat not in {"noc_act_now", "noc_watch", "vip"}:
            continue
        ts = _parse_iso(str(r.get("processed_at") or ""))
        if not ts:
            continue
        subj = str(r.get("subject") or "")
        summ = str(r.get("summary") or "")
        ents_list = extract_entities(subj, summ)
        hosts = [e["value"] for e in ents_list if e["type"] == "server"]
        banks = [e["value"] for e in ents_list if e["type"] == "client"]
        ips = [e["value"] for e in ents_list if e["type"] == "ip"]
        job_ids = [e["value"] for e in ents_list if e["type"] in {"case_id", "lb_id"}]
        events.append(
            {
                "message_id": str(r.get("message_id") or ""),
                "subject": subj,
                "sender": str(r.get("sender") or ""),
                "summary": summ,
                "category": cat,
                "ts": ts,
                "ts_iso": ts.isoformat(timespec="seconds"),
                "role": _alert_role(subj, summ),
                "is_recovery": _is_recovery(subj),
                "hosts": hosts,
                "banks": banks,
                "ips": ips,
                "job_ids": job_ids,
            }
        )

    events.sort(key=lambda e: e["ts"])
    if len(events) < 2:
        return []

    clusters: list[list[dict[str, Any]]] = []
    gap = timedelta(minutes=window_minutes)

    for ev in events:
        if not clusters:
            clusters.append([ev])
            continue
        cur = clusters[-1]
        if (ev["ts"] - cur[-1]["ts"]) <= gap:
            cur.append(ev)
        else:
            clusters.append([ev])

    correlated: list[dict[str, Any]] = []
    for cl in clusters:
        # Only surface meaningful multi-signal blast-radius clusters (>= 3 alerts or upstream + >=1 downstream)
        upstreams = [e for e in cl if e["role"] == "upstream" and not e["is_recovery"]]
        downstreams = [e for e in cl if e["role"] == "downstream"]
        distinct_subjects = {re.sub(r"\d+", "", e["subject"].lower()).strip()[:35] for e in cl}
        if len(cl) < 3 and not (upstreams and downstreams):
            continue
        if len(distinct_subjects) < 2:
            continue

        root = upstreams[0] if upstreams else cl[0]
        hosts = sorted({h for e in cl for h in e["hosts"]})
        banks = sorted({b for e in cl for b in e["banks"]})
        ips = sorted({ip for e in cl for ip in e["ips"]})
        recovered = any(e["is_recovery"] for e in cl)

        start_ts = cl[0]["ts"]
        end_ts = cl[-1]["ts"]
        dur_mins = max(1, int((end_ts - start_ts).total_seconds() // 60))

        # Probable root cause narrative
        if upstreams and banks:
            trigger_name = hosts[0] if hosts else root["subject"][:55]
            probable_cause = (
                f"Upstream alert on {trigger_name} preceded {len(downstreams)} downstream alert(s) "
                f"across {', '.join(banks[:4])}"
            )
            confidence = "high"
        elif upstreams:
            trigger_name = hosts[0] if hosts else root["subject"][:55]
            probable_cause = (
                f"Infrastructure trigger ({trigger_name}) correlated with {len(cl) - 1} related alert(s) within {dur_mins}m"
            )
            confidence = "high" if len(cl) >= 4 else "medium"
        elif banks:
            probable_cause = (
                f"Coordinated multi-bank degradation across {', '.join(banks[:5])} ({len(cl)} alerts in {dur_mins}m) — likely shared telco/SMSC route"
            )
            confidence = "medium"
        else:
            probable_cause = (
                f"Burst of {len(cl)} related NOC alerts within {dur_mins}m starting with '{root['subject'][:55]}'"
            )
            confidence = "medium"

        cid_seed = f"{root['message_id']}:{start_ts.isoformat()}:{len(cl)}"
        cid = "rca_" + hashlib.sha1(cid_seed.encode()).hexdigest()[:10]

        correlated.append(
            {
                "id": cid,
                "title": (
                    f"{hosts[0]} → {', '.join(banks[:3])}"
                    if (hosts and banks)
                    else (hosts[0] if hosts else (f"Multi-Bank ({', '.join(banks[:3])})" if banks else root["subject"][:52]))
                ),
                "probable_root_cause": probable_cause,
                "confidence": confidence,
                "status": "recovered" if recovered else "active",
                "alert_count": len(cl),
                "duration_minutes": dur_mins,
                "started_at": start_ts.isoformat(timespec="seconds"),
                "ended_at": end_ts.isoformat(timespec="seconds"),
                "root_message_id": root["message_id"],
                "root_subject": root["subject"],
                "impacted_hosts": hosts,
                "impacted_banks": banks,
                "impacted_ips": ips,
                "timeline": [
                    {
                        "message_id": e["message_id"],
                        "at": e["ts_iso"],
                        "role": e["role"],
                        "subject": e["subject"][:90],
                        "category": e["category"],
                    }
                    for e in cl[:15]
                ],
            }
        )

    correlated.sort(key=lambda c: c["started_at"], reverse=True)
    return correlated[:12]


def build_rca_report(cluster: dict[str, Any]) -> dict[str, str]:
    """Generate both WhatsApp-ready and formal Email Post-Mortem / RCA reports for a cluster."""
    title = cluster.get("title") or "NOC Incident"
    status = "RESOLVED / RECOVERED" if cluster.get("status") == "recovered" else "ONGOING INVESTIGATION"
    start = str(cluster.get("started_at") or "")[:16].replace("T", " ") + " UTC"
    end = str(cluster.get("ended_at") or "")[:16].replace("T", " ") + " UTC"
    dur = int(cluster.get("duration_minutes") or 1)
    hosts = ", ".join(cluster.get("impacted_hosts") or []) or "N/A"
    banks = ", ".join(cluster.get("impacted_banks") or []) or "N/A"
    cause = str(cluster.get("probable_root_cause") or "")
    timeline = cluster.get("timeline") or []

    tl_wa = "\n".join(
        f"• `{str(t.get('at', ''))[11:16]}` [{str(t.get('role', '')).upper()}] {t.get('subject', '')[:65]}"
        for t in timeline[:8]
    )
    whatsapp_text = (
        f"*INCIDENT RCA · {title}*\n"
        f"Status: *{status}* | Duration: *{dur}m* | Alerts Correlated: *{cluster.get('alert_count', 0)}*\n"
        f"Window: {start} → {end}\n\n"
        f"*Probable Root Cause*\n{cause}\n\n"
        f"*Blast Radius*\n"
        f"• Hosts: {hosts}\n"
        f"• Clients/Banks: {banks}\n\n"
        f"*Timeline*\n{tl_wa}\n\n"
        f"_Generated by Karl Duet NOC Correlator_"
    )

    tl_mail = "\n".join(
        f"  - {str(t.get('at', ''))[:16].replace('T', ' ')} UTC | {t.get('subject', '')}"
        for t in timeline[:10]
    )
    email_text = (
        f"Hi Team,\n\n"
        f"Please find below the incident summary & root-cause correlation for {title}:\n\n"
        f"Status: {status}\n"
        f"Window: {start} to {end} (~{dur} mins, {cluster.get('alert_count', 0)} correlated alerts)\n"
        f"Impacted Infrastructure: {hosts}\n"
        f"Impacted Clients/Routes: {banks}\n\n"
        f"Probable Root Cause:\n{cause}\n\n"
        f"Chronological Timeline:\n{tl_mail}\n\n"
        f"Next Steps:\nMonitoring affected routes/nodes to confirm sustained stability."
    )

    return {
        "cluster_id": str(cluster.get("id") or ""),
        "title": str(title),
        "whatsapp_text": whatsapp_text,
        "email_text": email_text,
    }
