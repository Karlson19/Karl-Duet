"""Structured HTML report extractor & WhatsApp-ready formatter for NALO NOC emails.

Converts HTML stat-card and table emails (BLAST UPDATE, LOW/HIGH SUBMIT, Route
Performance, Hourly Email Bounced/Usage, API LATENCY, Longcode, Major Client,
Daily SMSC, NaloPay, Load Balancer, USSD, ServiceMonitor) into:
  1. Visual `stat_cards` (for crisp Bento metric cards inside Karl Duet)
  2. Structured `tables` (headers + aligned rows)
  3. Clean `whatsapp_text` formatted with WhatsApp *bold*, _italic_, bullets,
     and aligned code-block tables ready for 1-tap copy-paste.
"""

from __future__ import annotations

import re
from typing import Any

from bs4 import BeautifulSoup, Tag


def _fmt_num(raw: str) -> str:
    s = raw.strip()
    if re.fullmatch(r"\d{4,}", s):
        return f"{int(s):,}"
    return s


def _tone_for_metric(label: str, pct_str: str = "") -> str:
    low = label.lower()
    if any(k in low for k in ("undeliv", "fail", "reject", "bounce", "critical", "removed", "error")):
        m = re.search(r"(\d+(?:\.\d+)?)", pct_str)
        if m and float(m.group(1)) == 0.0:
            return "neutral"
        return "bad"
    if any(k in low for k in ("deliv", "success", "sent", "ok", "added", "healthy")):
        return "good"
    if any(k in low for k in ("expir", "ack", "pending", "warn", "review")):
        return "warn"
    return "neutral"


def _clean_cell(text: str) -> str:
    return re.sub(r"\s+", " ", text or "").strip()


def _extract_leaf_tables(soup: BeautifulSoup) -> list[dict[str, Any]]:
    """Extract clean leaf HTML tables with any preceding heading title."""
    tables_out: list[dict[str, Any]] = []
    for tbl in soup.find_all("table"):
        if tbl.find("table") is not None:
            continue
        rows: list[list[str]] = []
        for tr in tbl.find_all("tr"):
            cells = [_clean_cell(c.get_text(" ", strip=True)) for c in tr.find_all(["th", "td"])]
            cells = [c for c in cells if c]
            if not cells:
                continue
            # Deduplicate identical consecutive header rows (common in NALO LOW/HIGH SUBMIT)
            if rows and rows[-1] == cells:
                continue
            rows.append(cells)
        if not rows:
            continue

        # Look for an immediate preceding heading/label above the table
        title = ""
        prev = tbl.find_previous_sibling()
        if isinstance(prev, Tag):
            cand = _clean_cell(prev.get_text(" ", strip=True))
            if 2 <= len(cand) <= 60:
                title = cand

        # If first row is a 1-cell banner like ['ROUTE PERFORMANCE'], lift it as title
        if len(rows) >= 2 and len(rows[0]) == 1 and len(rows[1]) >= 1:
            if not title:
                title = rows[0][0]
            rows = rows[1:]

        headers: list[str] = []
        data_rows = rows
        if len(rows) >= 2:
            first_row_has_digits = any(re.search(r"\d", c) for c in rows[0])
            later_has_digits = any(
                any(re.search(r"\d", c) for c in r) for r in rows[1:4]
            )
            if not first_row_has_digits and later_has_digits and len(rows[0]) >= 2:
                headers = rows[0]
                data_rows = rows[1:]

        tables_out.append({"title": title, "headers": headers, "rows": data_rows})
    return tables_out


def _extract_kv_pairs(lines: list[str]) -> list[tuple[str, str]]:
    """Extract clean Key: Value lines (NaloPay, Load Balancer, USSD, Blast Attempt)."""
    pairs: list[tuple[str, str]] = []
    for ln in lines:
        if "=>" in ln:
            k, v = ln.split("=>", 1)
            if 2 <= len(k.strip()) <= 32 and v.strip():
                pairs.append((k.strip(), v.strip()))
            continue
        m = re.match(r"^([A-Za-z][A-Za-z0-9 _.()/#-]{1,30}):\s+(.+)$", ln)
        if m:
            k, v = m.group(1).strip(), m.group(2).strip()
            if k.lower() not in {"http", "https", "hello team", "kindly find below"}:
                pairs.append((k, v))
    return pairs


def _format_aligned_code_table(headers: list[str], rows: list[list[str]], max_rows: int = 16) -> str:
    """Render a crisp monospaced table inside WhatsApp triple backticks."""
    all_rows = ([headers] if headers else []) + rows[:max_rows]
    if not all_rows:
        return ""
    ncols = max(len(r) for r in all_rows)
    padded = [r + [""] * (ncols - len(r)) for r in all_rows]
    widths = [
        min(20, max(len(str(row[c])) for row in padded))
        for c in range(ncols)
    ]

    def _fmt_row(r: list[str]) -> str:
        parts = []
        for idx, val in enumerate(r):
            s = str(val)[:20]
            # Right-align numeric columns (after col 0)
            if idx > 0 and re.search(r"\d", s):
                parts.append(s.rjust(widths[idx]))
            else:
                parts.append(s.ljust(widths[idx]))
        return "  ".join(parts).rstrip()

    lines = []
    if headers:
        lines.append(_fmt_row(padded[0]))
        lines.append("-" * min(44, len(lines[0])))
        body = padded[1:]
    else:
        body = padded
    for r in body:
        lines.append(_fmt_row(r))
    if len(rows) > max_rows:
        lines.append(f"... +{len(rows) - max_rows} more")
    return "```\n" + "\n".join(lines) + "\n```"


def format_structured_report(
    *,
    subject: str,
    body_text: str,
    body_html: str,
    clean_body: str,
    received_at: str = "",
) -> dict[str, Any]:
    """Parse stat cards, tables, and WhatsApp-ready copy text for any email."""
    subj = (subject or "").strip()
    subj_low = subj.lower()
    raw_html = body_html or (body_text if ("<" in (body_text or "") and ">" in (body_text or "")) else "")

    tables: list[dict[str, Any]] = []
    if raw_html:
        soup = BeautifulSoup(raw_html, "html.parser")
        for tag in list(soup.find_all(["script", "style", "noscript", "head", "blockquote"])):
            tag.decompose()
        tables = _extract_leaf_tables(soup)

    lines = [_clean_cell(ln) for ln in (clean_body or "").splitlines() if _clean_cell(ln)]
    kv_pairs = _extract_kv_pairs(lines)

    stat_cards: list[dict[str, str]] = []
    wa_lines: list[str] = []
    is_structured = False

    # --- 1. BLAST UPDATE ---
    if "blast update" in subj_low and tables:
        is_structured = True
        m_acc = re.search(r"blast\s+update\s+for\s+([A-Za-z0-9_.-]+)", subj, re.I)
        account = m_acc.group(1) if m_acc else subj
        job_id = next((v for k, v in kv_pairs if "job" in k.lower()), "")
        ts_line = next((ln.lstrip("@ ").strip() for ln in lines if ln.startswith("@")), received_at[:16])

        wa_lines.append(f"📢 *BLAST UPDATE — {account}*")
        meta_bits = [x for x in (ts_line, job_id) if x]
        if meta_bits:
            wa_lines.append(f"_{' · '.join(meta_bits)}_")
        wa_lines.append("")

        for row in tables[0]["rows"]:
            label = row[0].rstrip(":- ").strip()
            val = _fmt_num(row[1]) if len(row) > 1 else ""
            pct = row[2].strip() if len(row) > 2 else ""
            if not label:
                continue
            stat_cards.append({
                "label": label.upper(),
                "value": val,
                "sub": pct,
                "tone": _tone_for_metric(label, pct),
            })
            pct_part = f" ({pct})" if pct else ""
            wa_lines.append(f"• *{label}:* {val}{pct_part}")

    # --- 2. LOW / HIGH SUBMIT — SMS DELIVERY REPORT ---
    elif ("low submit" in subj_low or "high submit" in subj_low) and tables:
        is_structured = True
        kind = "LOW SUBMIT" if "low submit" in subj_low else "HIGH SUBMIT"
        m_bank = re.search(r"(?:LOW|HIGH)\s+SUBMIT.*[-–—]\s*([A-Za-z0-9 _&.-]+)$", subj, re.I)
        bank = m_bank.group(1).strip() if m_bank else subj
        icon = "🔻" if kind == "LOW SUBMIT" else "🔺"
        wa_lines.append(f"{icon} *{kind} — {bank}*")
        wa_lines.append("_Hourly SMS Delivery Report_")
        wa_lines.append("")

        total_count = 0
        parsed_rows: list[tuple[str, str, str]] = []
        for row in tables[0]["rows"]:
            label = row[0].rstrip(":/ ").strip()
            val = _fmt_num(row[1]) if len(row) > 1 else ""
            pct = row[2].strip() if len(row) > 2 else ""
            if not label:
                continue
            if re.fullmatch(r"\d+", row[1].strip()) if len(row) > 1 else False:
                if label.upper() != "TOTAL":
                    total_count += int(row[1].strip())
            parsed_rows.append((label, val, pct))

        has_total = any(lbl.upper() == "TOTAL" for lbl, _, _ in parsed_rows)
        if not has_total and total_count > 0:
            stat_cards.append({
                "label": "TOTAL",
                "value": f"{total_count:,}",
                "sub": "1h volume",
                "tone": "neutral",
            })
            wa_lines.append(f"• *TOTAL:* {total_count:,}")

        for label, val, pct in parsed_rows:
            stat_cards.append({
                "label": label.upper(),
                "value": val,
                "sub": pct,
                "tone": _tone_for_metric(label, pct),
            })
            pct_part = f" ({pct})" if pct else ""
            wa_lines.append(f"• *{label}:* {val}{pct_part}")

    # --- 3. ROUTE PERFORMANCE REPORT ---
    elif "route performance" in subj_low and tables:
        is_structured = True
        wa_lines.append(f"📡 *{subj}*")
        wa_lines.append("")
        section_titles = [
            ln for ln in lines
            if ln.isupper() and "PERFORMANCE" in ln and ln not in {"ROUTE PERFORMANCE", "PREFIX PERFORMANCE"}
        ]
        for idx, tbl in enumerate(tables):
            sec = section_titles[idx] if idx < len(section_titles) else (tbl["title"] or f"Section {idx + 1}")
            wa_lines.append(f"*{sec}*")
            current_route = ""
            metrics_buf: list[str] = []
            for row in tbl["rows"]:
                if len(row) == 1:
                    if current_route and metrics_buf:
                        wa_lines.append(f"• *{current_route}:* {' | '.join(metrics_buf)}")
                    parts = [p.strip() for p in row[0].split("-")]
                    if len(parts) == 2 and parts[1].isdigit():
                        current_route = f"{parts[0]} ({int(parts[1]):,})"
                    else:
                        current_route = row[0]
                    metrics_buf = []
                elif len(row) >= 2:
                    k, v = row[0], row[1]
                    short_k = k[:5].title() if k.upper() == "DELIVERED" else (
                        "Undeliv" if k.upper() == "UNDELIVERED" else (
                            "Ack" if k.upper() == "ACKNOWLEDGED" else k.title()
                        )
                    )
                    metrics_buf.append(f"{short_k} {v}")
                    if idx == 0 and len(stat_cards) < 6:
                        stat_cards.append({
                            "label": f"{current_route.split('(')[0].strip()} {short_k}".strip().upper(),
                            "value": v,
                            "sub": current_route,
                            "tone": _tone_for_metric(k, v),
                        })
            if current_route and metrics_buf:
                wa_lines.append(f"• *{current_route}:* {' | '.join(metrics_buf)}")
            wa_lines.append("")

    # --- 4. HOURLY EMAIL BOUNCED REPORT ---
    elif "email bounced" in subj_low and tables:
        is_structured = True
        date_val = next((v for k, v in kv_pairs if k.lower() == "date"), "")
        wa_lines.append(f"📊 *Hourly Email Bounced Report*{f' ({date_val})' if date_val else ''}")
        wa_lines.append("")
        default_names = ["API Emails", "Bulk Emails"]
        for idx, tbl in enumerate(tables):
            sec = tbl["title"] or (default_names[idx] if idx < len(default_names) else f"Table {idx + 1}")
            wa_lines.append(f"*{sec}*")
            for row in tbl["rows"]:
                m_name = row[0]
                daily = row[1] if len(row) > 1 else ""
                hourly = row[2] if len(row) > 2 else ""
                wa_lines.append(f"• *{m_name}:* {daily} daily | {hourly} hourly")
                if idx == 0:
                    stat_cards.append({
                        "label": f"API {m_name}",
                        "value": hourly or daily,
                        "sub": f"Daily: {daily}",
                        "tone": _tone_for_metric(m_name, hourly or daily),
                    })
            wa_lines.append("")

    # --- 5. GENERIC HTML TABLE REPORTS (API LATENCY, Longcode, Major Client, Email Usage, Daily SMSC) ---
    elif tables:
        is_structured = True
        wa_lines.append(f"📋 *{subj}*")
        # Include brief metadata line if present (e.g. Duration / Date)
        for k, v in kv_pairs[:2]:
            wa_lines.append(f"_{k}: {v}_")
        wa_lines.append("")

        for idx, tbl in enumerate(tables[:4]):
            if tbl["title"]:
                wa_lines.append(f"*{tbl['title']}*")
            # Populate up to 6 stat cards from first compact 2-column table (e.g. API LATENCY)
            if idx == 0 and len(tbl["rows"]) <= 12 and all(len(r) == 2 for r in tbl["rows"]):
                for r in tbl["rows"][:6]:
                    stat_cards.append({
                        "label": r[0].upper(),
                        "value": _fmt_num(r[1]),
                        "sub": tbl["headers"][1] if len(tbl["headers"]) > 1 else "",
                        "tone": "neutral",
                    })
            wa_lines.append(_format_aligned_code_table(tbl["headers"], tbl["rows"]))
            wa_lines.append("")

    # --- 6. STRUCTURED KEY-VALUE ALERTS (NaloPay, Load Balancer, USSD, Blast Attempt, Spam) ---
    elif len(kv_pairs) >= 2:
        is_structured = True
        wa_lines.append(f"⚡ *{subj}*")
        wa_lines.append("")
        # Include 1-line intro sentence if not a KV pair
        if lines and ":" not in lines[0] and "=>" not in lines[0] and len(lines[0]) <= 140:
            wa_lines.append(f"_{lines[0]}_")
            wa_lines.append("")
        for k, v in kv_pairs[:10]:
            wa_lines.append(f"• *{k}:* {_fmt_num(v)}")
            if len(stat_cards) < 6 and len(v) <= 28:
                stat_cards.append({
                    "label": k.upper(),
                    "value": _fmt_num(v),
                    "sub": "",
                    "tone": _tone_for_metric(k, v),
                })

    # --- 7. CLEAN FALLBACK FOR REGULAR HUMAN / SERVICEMONITOR EMAILS ---
    else:
        wa_lines.append(f"*{subj}*")
        if received_at:
            wa_lines.append(f"_{received_at}_")
        wa_lines.append("")
        wa_lines.append((clean_body or "").strip())

    whatsapp_text = "\n".join(wa_lines).strip()
    return {
        "is_structured_report": is_structured,
        "stat_cards": stat_cards[:8],
        "tables": [
            {
                "title": t["title"],
                "headers": t["headers"],
                "rows": t["rows"][:30],
            }
            for t in tables[:5]
        ],
        "whatsapp_text": whatsapp_text,
    }
