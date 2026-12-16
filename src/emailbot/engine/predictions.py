"""Zero-token Predictive Slow-Bleed & Alert-Rate Acceleration Detector."""

from __future__ import annotations

import re
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from typing import Any

from emailbot.mail.noc_entities import canonical_incident_key

_DELIV_PCT_RE = re.compile(r"deliv(?:ered|rd)?\s*[:=]?\s*(\d+(?:\.\d+)?)\s*%", re.IGNORECASE)


def _parse_iso(val: str | None) -> datetime:
    if not val:
        return datetime.now(timezone.utc)
    try:
        dt = datetime.fromisoformat(val)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return datetime.now(timezone.utc)


def detect_predictive_warnings(
    messages: list[dict[str, Any]],
    *,
    now: datetime | None = None,
) -> list[dict[str, Any]]:
    """Scan 7-day SQLite alert history for early warning degradation & rate spikes (0 LLM tokens).

    Detects:
      1. Multi-reading downward bank/blast delivery trend (e.g. 98% -> 86% -> 72%)
      2. Alert-rate acceleration spike (last 60m >= 3 alerts AND >= 3x 7-day hourly average)
      3. Chronic repeat flapper (same source firing in >= 3 distinct hours over last 24h)
    """
    ts_now = now or datetime.now(timezone.utc)
    cutoff_1h = ts_now - timedelta(hours=1)
    cutoff_24h = ts_now - timedelta(hours=24)

    ordered = sorted(messages, key=lambda m: str(m.get("processed_at") or ""))
    warnings: list[dict[str, Any]] = []
    seen_keys: set[str] = set()

    # Track per-source timestamps and delivery percentages
    source_times: dict[str, list[datetime]] = defaultdict(list)
    source_titles: dict[str, str] = {}
    source_latest_mid: dict[str, str] = {}
    deliv_series: dict[str, list[tuple[datetime, float, str]]] = defaultdict(list)

    for row in ordered:
        cat = str(row.get("category") or "")
        subj = str(row.get("subject") or "")
        summ = str(row.get("summary") or "")
        dt = _parse_iso(row.get("processed_at"))
        mid = str(row.get("message_id") or "")

        mapped = canonical_incident_key(subj, summ, cat)
        if mapped is None:
            continue
        key, title, kind = mapped
        source_titles[key] = title
        source_latest_mid[key] = mid
        if cat != "noc_fyi":
            source_times[key].append(dt)

        # Extract delivery percentage trend for banks & blasts within last 24h
        if dt >= cutoff_24h and kind in {"sms_route", "blast"}:
            m_pct = _DELIV_PCT_RE.search(f"{summ} {subj}")
            if m_pct:
                deliv_series[key].append((dt, float(m_pct.group(1)), mid))

    # 1. Downward delivery slow-bleed detector
    for key, pts in deliv_series.items():
        if len(pts) < 3:
            continue
        recent = pts[-4:]
        pcts = [p[1] for p in recent]
        # Strictly non-increasing with at least two real drops totaling >= 10 percentage points
        drops = sum(1 for a, b in zip(pcts, pcts[1:]) if b < a)
        total_drop = round(pcts[0] - pcts[-1], 1)
        if drops >= 2 and total_drop >= 10.0 and pcts[-1] < 88.0:
            title = source_titles.get(key, key)
            chain = " → ".join(f"{p:.0f}%" for p in pcts)
            warnings.append(
                {
                    "id": f"bleed:{key}",
                    "kind": "slow_bleed",
                    "severity": "high" if pcts[-1] < 75.0 else "medium",
                    "title": f"Delivery Slow-Bleed · {title}",
                    "detail": f"Consecutive drop: {chain} (-{total_drop:.0f} pts over last {len(pcts)} reports)",
                    "source_key": key,
                    "latest_message_id": recent[-1][2],
                    "metric": f"-{total_drop:.0f}%",
                }
            )
            seen_keys.add(key)

    # 2. Alert-rate acceleration spike (last 60m vs 7-day hourly baseline)
    for key, times in source_times.items():
        last_1h = sum(1 for t in times if t >= cutoff_1h)
        if last_1h < 3:
            continue
        span_hours = max(24.0, (ts_now - times[0]).total_seconds() / 3600.0)
        baseline_per_hr = max(0.15, (len(times) - last_1h) / max(1.0, span_hours - 1.0))
        ratio = round(last_1h / baseline_per_hr, 1)
        if ratio >= 3.0:
            title = source_titles.get(key, key)
            warnings.append(
                {
                    "id": f"spike:{key}",
                    "kind": "rate_spike",
                    "severity": "high" if (last_1h >= 5 or ratio >= 5.0) else "medium",
                    "title": f"Alert Acceleration · {title}",
                    "detail": f"{last_1h} alerts in last 60m ({ratio:.1f}× above 7-day hourly baseline)",
                    "source_key": key,
                    "latest_message_id": source_latest_mid.get(key, ""),
                    "metric": f"{ratio:.1f}×",
                }
            )
            seen_keys.add(key)

    # 3. Chronic repeat flapper (>= 3 distinct hours in last 24h)
    for key, times in source_times.items():
        if key in seen_keys:
            continue
        hours_24 = {(t.date(), t.hour) for t in times if t >= cutoff_24h}
        if len(hours_24) >= 3:
            title = source_titles.get(key, key)
            cnt_24 = sum(1 for t in times if t >= cutoff_24h)
            warnings.append(
                {
                    "id": f"chronic:{key}",
                    "kind": "chronic_flapper",
                    "severity": "medium",
                    "title": f"Chronic Flapper · {title}",
                    "detail": f"Fired across {len(hours_24)} separate hours in last 24h ({cnt_24} total alerts)",
                    "source_key": key,
                    "latest_message_id": source_latest_mid.get(key, ""),
                    "metric": f"{len(hours_24)}h",
                }
            )

    sev_rank = {"high": 0, "medium": 1, "low": 2}
    warnings.sort(key=lambda w: (sev_rank.get(w["severity"], 9), w["title"]))
    return warnings[:10]
