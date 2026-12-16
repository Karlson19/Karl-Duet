"""Pure-Python email attachment analyzer (CSV, XLSX, PDF, TXT/LOG/JSON, and Vision OCR for images)."""

from __future__ import annotations

import csv
import io
import json
import re
import xml.etree.ElementTree as ET
import zipfile
import zlib
from typing import Any

from emailbot.config import Settings
from emailbot.llm.vision import analyze_image_bytes

IMAGE_EXTS = (".png", ".jpg", ".jpeg", ".gif", ".webp")
TEXT_EXTS = (".txt", ".log", ".json", ".xml", ".sql", ".md", ".err")
_SIGNATURE_ICON_RE = re.compile(
    r"(logo|icon|linkedin|facebook|twitter|instagram|youtube|whatsapp|banner|footer|badge|sig\d*)",
    re.IGNORECASE,
)


def is_meaningful_attachment(att: dict[str, Any]) -> bool:
    """Filter out tiny decorative email signature icons while keeping real screenshots & documents."""
    fname = str(att.get("filename") or "").lower()
    mime = str(att.get("mime_type") or "").lower()
    size = int(att.get("size") or 0)

    is_img = mime.startswith("image/") or fname.endswith(IMAGE_EXTS)
    if is_img and size > 0:
        if size < 2500:
            return False
        if size < 6000 and _SIGNATURE_ICON_RE.search(fname):
            return False
    return True


def parse_docx_bytes(raw: bytes, filename: str) -> dict[str, Any]:
    """Pure-Python DOCX Word document reader via zipfile + word/document.xml."""
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as zf:
            if "word/document.xml" not in zf.namelist():
                return {"summary": f"No readable document body in {filename}.", "extracted_text": "", "key_findings": [], "provider": "docx_parser"}
            root = ET.fromstring(zf.read("word/document.xml"))
            paras: list[str] = []
            for p in root.iter():
                if p.tag.endswith("}p") or p.tag == "p":
                    txt = "".join(t.text or "" for t in p.iter() if t.tag.endswith("}t") or t.tag == "t").strip()
                    if txt:
                        paras.append(txt)
            full_text = "\n".join(paras)
            findings = [f"Word document ({len(paras)} paragraphs)"]
            findings.extend(_extract_error_highlights(full_text[:20000]))
            return {
                "summary": f"Word document ({filename}, {len(paras)} paragraphs).",
                "extracted_text": full_text[:2400],
                "key_findings": findings[:6],
                "provider": "docx_parser",
            }
    except Exception as exc:
        return {
            "summary": f"Could not parse Word document {filename}: {exc}",
            "extracted_text": "",
            "key_findings": [],
            "provider": "docx_parser",
        }


def _extract_error_highlights(text: str) -> list[str]:
    findings: list[str] = []
    # HTTP errors / status codes
    http_hits = sorted(set(re.findall(r"\b(?:HTTP\s*)?([45]\d{2})\b", text, flags=re.IGNORECASE)))
    if http_hits:
        findings.append(f"Error/HTTP codes seen: {', '.join(http_hits[:8])}")
    # Error / failed / timeout lines
    err_lines = [
        ln.strip()[:140]
        for ln in text.splitlines()
        if re.search(r"\b(error|failed|exception|timeout|undelivered|rejected|denied|critical)\b", ln, flags=re.IGNORECASE)
    ]
    for ln in err_lines[:4]:
        if ln not in findings:
            findings.append(ln)
    # Ghana MSISDNs
    msisdns = sorted(set(re.findall(r"\b233\d{9}\b", text)))
    if msisdns:
        findings.append(f"MSISDNs ({len(msisdns)}): {', '.join(msisdns[:4])}")
    return findings[:6]


def parse_csv_bytes(raw: bytes, filename: str) -> dict[str, Any]:
    text = raw.decode("utf-8", errors="replace")
    sample = text[:4096]
    delimiter = "\t" if filename.lower().endswith(".tsv") else ","
    try:
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t|")
        delimiter = dialect.delimiter
    except csv.Error:
        pass

    rows = list(csv.reader(io.StringIO(text), delimiter=delimiter))
    if not rows:
        return {"summary": f"Empty CSV ({filename}).", "extracted_text": "", "key_findings": [], "provider": "csv_parser"}

    headers = [c.strip() for c in rows[0]]
    data_rows = [r for r in rows[1:] if any(c.strip() for c in r)]
    preview_lines = [" | ".join(headers)]
    for r in data_rows[:12]:
        preview_lines.append(" | ".join(c.strip()[:40] for c in r))
    preview = "\n".join(preview_lines)

    findings = [f"{len(data_rows)} data rows × {len(headers)} columns ({', '.join(h for h in headers[:6] if h)})"]
    findings.extend(_extract_error_highlights(text[:20000]))
    return {
        "summary": f"CSV table with {len(data_rows)} rows and {len(headers)} columns.",
        "extracted_text": preview[:2000],
        "key_findings": findings[:6],
        "provider": "csv_parser",
    }


def parse_xlsx_bytes(raw: bytes, filename: str) -> dict[str, Any]:
    """Pure-Python XLSX reader via zipfile + XML (no openpyxl required)."""
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as zf:
            shared: list[str] = []
            if "xl/sharedStrings.xml" in zf.namelist():
                root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
                for si in root.iter():
                    if si.tag.endswith("}si") or si.tag == "si":
                        txt = "".join(t.text or "" for t in si.iter() if t.tag.endswith("}t") or t.tag == "t")
                        shared.append(txt)

            sheet_names = sorted(
                n for n in zf.namelist() if re.match(r"xl/worksheets/sheet\d+\.xml$", n)
            )
            if not sheet_names:
                return {"summary": f"No readable sheets in {filename}.", "extracted_text": "", "key_findings": [], "provider": "xlsx_parser"}

            sheet_root = ET.fromstring(zf.read(sheet_names[0]))
            parsed_rows: list[list[str]] = []
            for row_el in sheet_root.iter():
                if not (row_el.tag.endswith("}row") or row_el.tag == "row"):
                    continue
                vals: list[str] = []
                for c in row_el:
                    if not (c.tag.endswith("}c") or c.tag == "c"):
                        continue
                    cell_type = c.attrib.get("t", "")
                    val_text = ""
                    for child in c:
                        if child.tag.endswith("}v") or child.tag == "v":
                            val_text = child.text or ""
                        elif child.tag.endswith("}is") or child.tag == "is":
                            val_text = "".join(t.text or "" for t in child.iter() if t.tag.endswith("}t") or t.tag == "t")
                    if cell_type == "s" and val_text.isdigit():
                        idx = int(val_text)
                        val_text = shared[idx] if 0 <= idx < len(shared) else val_text
                    vals.append(val_text.strip())
                if any(vals):
                    parsed_rows.append(vals)
                if len(parsed_rows) >= 200:
                    break

            if not parsed_rows:
                return {"summary": f"Empty Excel workbook ({filename}).", "extracted_text": "", "key_findings": [], "provider": "xlsx_parser"}

            preview = "\n".join(" | ".join(r[:8]) for r in parsed_rows[:12])
            all_text = "\n".join(" ".join(r) for r in parsed_rows)
            findings = [f"Sheet 1: {len(parsed_rows)} rows ({len(sheet_names)} sheet(s) total)"]
            findings.extend(_extract_error_highlights(all_text))
            return {
                "summary": f"Excel workbook ({len(sheet_names)} sheet(s), {len(parsed_rows)} rows parsed).",
                "extracted_text": preview[:2000],
                "key_findings": findings[:6],
                "provider": "xlsx_parser",
            }
    except Exception as exc:
        return {
            "summary": f"Could not parse Excel file {filename}: {exc}",
            "extracted_text": "",
            "key_findings": [],
            "provider": "xlsx_parser",
        }


def parse_pdf_bytes(raw: bytes, filename: str) -> dict[str, Any]:
    """Lightweight pure-Python PDF text extractor supporting FlateDecode streams."""
    chunks: list[str] = []
    # Extract both plain and zlib-compressed stream blocks
    for m in re.finditer(rb"stream\r?\n(.*?)\r?\nendstream", raw, flags=re.DOTALL):
        stream_data = m.group(1)
        decoded_bytes = stream_data
        try:
            decoded_bytes = zlib.decompress(stream_data)
        except Exception:
            pass
        text_chunk = decoded_bytes.decode("latin-1", errors="ignore")
        # Extract PDF literal text strings inside (...) followed by Tj/TJ
        literals = re.findall(r"\(([^()\\]*(?:\\.[^()\\]*)*)\)", text_chunk)
        for lit in literals:
            cleaned = (
                lit.replace(r"\(", "(")
                .replace(r"\)", ")")
                .replace(r"\n", " ")
                .replace(r"\r", " ")
                .strip()
            )
            if len(cleaned) >= 2 and any(ch.isalnum() for ch in cleaned):
                chunks.append(cleaned)
        if len(chunks) > 400:
            break

    extracted = re.sub(r"\s+", " ", " ".join(chunks)).strip()
    if not extracted:
        return {
            "summary": f"PDF ({filename}, {len(raw) // 1024}KB) appears image-scanned or compressed with custom fonts.",
            "extracted_text": "",
            "key_findings": ["Open in Gmail to view scanned PDF pages."],
            "provider": "pdf_parser",
        }

    findings = _extract_error_highlights(extracted)
    if not findings:
        findings = [extracted[:160]]
    return {
        "summary": f"Extracted {len(extracted)} chars of text from PDF ({filename}).",
        "extracted_text": extracted[:2200],
        "key_findings": findings[:6],
        "provider": "pdf_parser",
    }


def parse_text_bytes(raw: bytes, filename: str) -> dict[str, Any]:
    text = raw.decode("utf-8", errors="replace").strip()
    if filename.lower().endswith(".json"):
        try:
            obj = json.loads(text)
            text = json.dumps(obj, indent=2)[:2500]
        except Exception:
            pass
    lines = text.splitlines()
    findings = [f"{len(lines)} lines ({len(raw) // 1024 or 1}KB)"]
    findings.extend(_extract_error_highlights(text[:25000]))
    return {
        "summary": f"Text/log attachment ({len(lines)} lines).",
        "extracted_text": text[:2200],
        "key_findings": findings[:6],
        "provider": "text_parser",
    }


async def analyze_attachment(
    settings: Settings,
    raw: bytes,
    *,
    filename: str,
    mime_type: str,
    email_subject: str = "",
) -> dict[str, Any]:
    """Dispatch an attachment to the best zero-cost parser or Vision LLM."""
    low_name = (filename or "").lower()
    low_mime = (mime_type or "").lower()

    if low_mime.startswith("image/") or low_name.endswith(IMAGE_EXTS):
        return await analyze_image_bytes(
            settings,
            raw,
            mime_type=low_mime or "image/png",
            filename=filename,
            email_subject=email_subject,
        )
    if low_name.endswith((".csv", ".tsv")) or "csv" in low_mime:
        return parse_csv_bytes(raw, filename)
    if low_name.endswith(".xlsx") or "spreadsheetml" in low_mime:
        return parse_xlsx_bytes(raw, filename)
    if low_name.endswith(".docx") or "wordprocessingml" in low_mime:
        return parse_docx_bytes(raw, filename)
    if low_name.endswith(".pdf") or low_mime == "application/pdf":
        return parse_pdf_bytes(raw, filename)
    if low_mime.startswith("text/") or low_name.endswith(TEXT_EXTS):
        return parse_text_bytes(raw, filename)

    return {
        "summary": f"Binary attachment ({filename}, {low_mime or 'unknown'}, {len(raw) // 1024}KB).",
        "extracted_text": "",
        "key_findings": ["Unsupported binary format for inline parsing — open directly in Gmail."],
        "provider": "unsupported",
    }
