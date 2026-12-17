"""Reads what is inside attached files, so nobody has to ask for something that was already sent.

Every reader returns the whole text (up to MAX_TEXT), not a taste of it: which part matters depends on the
question, and [excerpt] picks that later. Scanned pages, screenshots and pictures inside documents go to a
vision model; recordings to the local Whisper. When a file cannot be read, `unread` says why in plain words.
"""

from __future__ import annotations

import asyncio
import csv
import email
import email.policy
import gzip
import io
import json
import re
import threading
import xml.etree.ElementTree as ET
import zipfile
from collections import Counter
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any

from emailbot.config import Settings
from emailbot.llm.vision import analyze_image_bytes
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

MAX_TEXT = 60_000
MAX_ROWS = 20_000
MAX_PAGES = 80
MAX_PICTURES = 6  # scanned pages or screenshots read per file; each is one call to a vision model
MAX_UNPACKED = 80_000_000  # what a zip-based file may grow to
MAX_FILES_IN_ZIP = 12

IMAGE_EXTS = (".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".tif", ".tiff")
AUDIO_EXTS = (".ogg", ".opus", ".mp3", ".m4a", ".wav", ".aac", ".amr", ".flac")
TEXT_EXTS = (
    ".txt", ".log", ".json", ".xml", ".sql", ".md", ".err", ".out", ".yaml", ".yml", ".ini", ".conf", ".cfg", ".ics",
    ".vcf", ".sh", ".py", ".js", ".properties", ".env.example", ".pcap.txt",
)
_SIGNATURE_ICON_RE = re.compile(
    r"(logo|icon|linkedin|facebook|twitter|instagram|youtube|whatsapp|banner|footer|badge|sig\d*)",
    re.IGNORECASE,
)


class UnreadableError(Exception):
    """The file cannot be read; the message says why, for the user."""


@dataclass
class Read:
    """What came out of a file."""

    kind: str
    text: str = ""
    findings: list[str] = field(default_factory=list)
    # Pictures that still have to be read: (where it sits in the file, image bytes, mime type)
    pictures: list[tuple[str, bytes, str]] = field(default_factory=list)
    skipped_pictures: int = 0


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
    return not (mime in ("application/pgp-signature", "application/pkcs7-signature") or fname.endswith((".p7s", ".asc")))


# --- What stands out ---------------------------------------------------------------------------------------

_TROUBLE_RE = re.compile(r"\b(error|failed|failure|exception|timeout|timed out|undelivered|rejected|denied|critical|fatal)\b", re.I)


def _highlights(text: str) -> list[str]:
    found: list[str] = []
    codes = sorted(set(re.findall(r"\b(?:HTTP|status|code|error)[\s:=]*([45]\d{2})\b", text, flags=re.I)))
    if codes:
        found.append(f"Error/HTTP codes seen: {', '.join(codes[:8])}")
    for line in text.splitlines():
        line = line.strip()[:160]
        if _TROUBLE_RE.search(line) and line not in found:
            found.append(line)
            if len(found) >= 5:
                break
    numbers = sorted(set(re.findall(r"\b233\d{9}\b", text)))
    if numbers:
        found.append(f"MSISDNs ({len(numbers)}): {', '.join(numbers[:4])}")
    return found


# --- Tables --------------------------------------------------------------------------------------------------

_NUMBER_RE = re.compile(r"^[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?%?$")
_NOT_A_SUM_RE = re.compile(r"\b(?:id|no|nr|code|msisdn|phone|mobile|contact|account|year|date|time|port|ticket|ref|reference|serial|s/n|sn)\b|#", re.I)


def _number(cell: str) -> float | None:
    cell = cell.strip().replace("GHS", "").replace("GH¢", "").replace("₵", "").replace("$", "").strip()
    return float(cell.replace(",", "").rstrip("%")) if _NUMBER_RE.match(cell) else None


def _nice(value: float) -> str:
    return f"{value:,.0f}" if value == int(value) else f"{value:,.2f}"


def _header_row(rows: list[list[str]]) -> int:
    """Reports often start with a title or two; the header is the first well-filled row of words."""
    width = max((sum(1 for c in r if c) for r in rows[:30]), default=0)
    for i, row in enumerate(rows[:15]):
        filled = [c for c in row if c]
        if len(filled) >= max(2, width * 0.6) and sum(_number(c) is not None for c in filled) <= len(filled) / 3:
            return i
    return 0


def describe_table(rows: list[list[str]], name: str = "") -> tuple[str, list[str]]:
    """The table as text, and what an AI cannot work out reliably from text: totals, highest and lowest."""
    rows = [[c.strip() for c in r] for r in rows]
    rows = [r for r in rows if any(r)]
    if not rows:
        return "", []
    width = max(len(r) for r in rows)
    rows = [r + [""] * (width - len(r)) for r in rows]
    used = [i for i in range(width) if any(r[i] for r in rows)]
    rows = [[r[i] for i in used] for r in rows]
    at = _header_row(rows)
    header, data = rows[at], rows[at + 1 :]
    title = f"Table {name}: " if name else "Table: "
    text = f"{title}{len(data)} rows, {len(header)} columns\n" + "\n".join(" | ".join(r) for r in rows)
    columns = ", ".join(h for h in header if h)[:200]
    found = [f"{name + ': ' if name else ''}{len(data)} rows × {len(header)} columns ({columns})"]

    # A "Total" line would be counted twice
    body = [r for r in data if not re.match(r"(?i)^(?:grand |sub)?\s*-?total\b", next((c for c in r if c), ""))]
    for i, head in enumerate(header):
        values = [(n, r) for r in body if (n := _number(r[i])) is not None]
        filled = sum(1 for r in body if r[i])
        if len(values) < 3 or len(values) < filled * 0.8 or _NOT_A_SUM_RE.search(head) or not head:
            continue
        if all(len(r[i]) >= 9 and r[i].isdigit() for _, r in values):
            continue  # phone numbers and IDs

        def label(row: list[str], skip: int = i) -> str:
            return next((c for j, c in enumerate(row) if j != skip and c and _number(c) is None), "")[:40]

        high, low = max(values, key=lambda v: v[0]), min(values, key=lambda v: v[0])
        share = "%" in high[1][i] or re.search(r"%|rate|ratio|average|avg", head, re.I)
        sums = f"average {_nice(sum(v for v, _ in values) / len(values))}" if share else f"total {_nice(sum(v for v, _ in values))}"
        found.append(f"{head}: {sums}, highest {high[1][i]} ({label(high[1])}), lowest {low[1][i]} ({label(low[1])})".replace(" ()", ""))
        if len(found) >= 8:
            break
    return text, found


def _decode(raw: bytes) -> str:
    if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return raw.decode("utf-16", errors="replace")
    try:
        return raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        return raw.decode("cp1252", errors="replace")


def read_csv(raw: bytes) -> Read:
    text = _decode(raw)
    if text.startswith("sep=") and "\n" in text:
        text = text.split("\n", 1)[1]
    try:
        delimiter = csv.Sniffer().sniff(text[:4096], delimiters=",;\t|").delimiter
    except csv.Error:
        delimiter = "\t" if text[:4096].count("\t") > text[:4096].count(",") else ","
    rows = []
    for row in csv.reader(io.StringIO(text), delimiter=delimiter):
        rows.append(row)
        if len(rows) >= MAX_ROWS:
            break
    table, found = describe_table(rows)
    return Read("table", table, found + _highlights(text[:60_000])[:3])


# --- Office files: zips of XML ----------------------------------------------------------------------------


def _unzip(raw: bytes) -> zipfile.ZipFile:
    try:
        zf = zipfile.ZipFile(io.BytesIO(raw))
    except zipfile.BadZipFile as exc:
        raise UnreadableError("The file is damaged.") from exc
    if sum(i.file_size for i in zf.infolist()) > MAX_UNPACKED:
        raise UnreadableError("The file is too big to unpack.")
    return zf


def _name(el: ET.Element) -> str:
    return el.tag.rsplit("}", 1)[-1]


def _xml(zf: zipfile.ZipFile, name: str) -> ET.Element | None:
    try:
        return ET.fromstring(zf.read(name))
    except (KeyError, ET.ParseError):
        return None


def _by_number(names: Iterable[str], pattern: str) -> list[str]:
    found = [(int(m.group(1)), n) for n in names if (m := re.fullmatch(pattern, n))]
    return [n for _, n in sorted(found)]


def _pictures_in(zf: zipfile.ZipFile, folder: str) -> list[tuple[str, bytes, str]]:
    """Screenshots pasted into a document. Small ones are logos and icons."""
    names = [i for i in zf.infolist() if i.filename.startswith(folder) and i.filename.lower().endswith(IMAGE_EXTS)]
    return [("Picture in the document", zf.read(i), "image/" + i.filename.rsplit(".", 1)[-1].lower()) for i in names if i.file_size >= 15_000]


def _word_blocks(parent: ET.Element) -> Iterator[str]:
    """Paragraphs and tables in reading order."""
    for el in parent:
        kind = _name(el)
        if kind == "p":
            out = []
            for t in el.iter():
                if _name(t) in ("t", "delText") and _name(t) == "t":
                    out.append(t.text or "")
                elif _name(t) == "tab":
                    out.append("\t")
                elif _name(t) in ("br", "cr"):
                    out.append("\n")
            if line := "".join(out).strip():
                yield line
        elif kind == "tbl":
            for row in (r for r in el if _name(r) == "tr"):
                cells = [" ".join(_word_blocks(c)) for c in row if _name(c) == "tc"]
                if any(cells):
                    yield " | ".join(cells)
        elif kind in ("body", "sdt", "sdtContent", "hdr", "ftr", "footnotes", "footnote", "ins", "comments", "comment"):
            yield from _word_blocks(el)


def read_docx(raw: bytes) -> Read:
    with _unzip(raw) as zf:
        body = _xml(zf, "word/document.xml")
        if body is None:
            raise UnreadableError("This Word file has no text in it that I can open.")
        parts = list(_word_blocks(body))
        for extra, title in (("footnotes", "Footnotes"), ("comments", "Comments")):
            root = _xml(zf, f"word/{extra}.xml")
            if root is not None and (lines := list(_word_blocks(root))):
                parts += [f"{title}:", *lines]
        heads = [line for n in _by_number(zf.namelist(), r"word/header(\d+)\.xml") if (r := _xml(zf, n)) is not None for line in _word_blocks(r)]
        pictures = _pictures_in(zf, "word/media/")
    text = "\n".join([*dict.fromkeys(heads), *parts])
    return Read("Word document", text, _highlights(text), pictures)


_DATE_FORMATS = {14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47}


def _excel_date(value: str, code: str, base: datetime) -> str:
    try:
        at = base + timedelta(days=float(value))
    except (ValueError, OverflowError):
        return value
    at = (at + timedelta(milliseconds=500)).replace(microsecond=0)
    if float(value) < 1:
        return f"{at:%H:%M:%S}".removesuffix(":00")
    has_time = re.search(r"[hs]", code, re.I) or at.hour or at.minute
    return f"{at:%Y-%m-%d %H:%M}" if has_time else f"{at:%Y-%m-%d}"


def read_xlsx(raw: bytes) -> Read:
    with _unzip(raw) as zf:
        names = zf.namelist()
        shared: list[str] = []
        if (root := _xml(zf, "xl/sharedStrings.xml")) is not None:
            for si in root:
                # <rPh> holds reading aids for Japanese, not text
                shared.append("".join(t.text or "" for part in si if _name(part) != "rPh" for t in part.iter() if _name(t) == "t"))

        # Which cell styles are dates: Excel stores those as plain numbers
        styles: list[str | None] = []
        if (root := _xml(zf, "xl/styles.xml")) is not None:
            custom = {f.get("numFmtId"): f.get("formatCode", "") for f in root.iter() if _name(f) == "numFmt"}
            for xfs in (e for e in root if _name(e) == "cellXfs"):
                for xf in xfs:
                    fid = xf.get("numFmtId", "0")
                    code = re.sub(r'"[^"]*"|\[[^\]]*\]|\\.', "", custom.get(fid, ""))
                    is_date = int(fid) in _DATE_FORMATS if fid.isdigit() and fid not in custom else bool(re.search(r"[ymdh]", code, re.I))
                    styles.append(("h" if fid in ("18", "19", "20", "21", "22") else code) if is_date else None)

        sheets: list[tuple[str, str]] = []
        base = datetime(1899, 12, 30)
        book, rels = _xml(zf, "xl/workbook.xml"), _xml(zf, "xl/_rels/workbook.xml.rels")
        if book is not None and rels is not None:
            target = {r.get("Id"): (r.get("Target") or "").lstrip("/") for r in rels}
            for el in book.iter():
                if _name(el) == "workbookPr" and el.get("date1904") in ("1", "true"):
                    base = datetime(1904, 1, 1)
                if _name(el) == "sheet":
                    rid = next((v for k, v in el.attrib.items() if k.endswith("}id")), "")
                    path = target.get(rid, "")
                    path = path if path.startswith("xl/") else f"xl/{path}"
                    if path in names and "worksheets" in path:
                        hidden = " (hidden)" if el.get("state") in ("hidden", "veryHidden") else ""
                        sheets.append((f'"{el.get("name", "Sheet")}"{hidden}', path))
        sheets = sheets or [(f'"{i}"', n) for i, n in enumerate(_by_number(names, r"xl/worksheets/sheet(\d+)\.xml"), 1)]
        if not sheets:
            raise UnreadableError("This Excel file has no sheets that I can open.")

        def cell(c: ET.Element) -> str:
            kind = c.get("t", "")
            value = next((v.text or "" for v in c if _name(v) == "v"), "")
            if kind == "inlineStr":
                return "".join(t.text or "" for t in c.iter() if _name(t) == "t")
            if kind == "s":
                return shared[int(value)] if value.isdigit() and int(value) < len(shared) else value
            if kind == "b":
                return "yes" if value == "1" else "no"
            style = int(c.get("s", "0"))
            if value and not kind and style < len(styles) and (code := styles[style]) is not None:
                return _excel_date(value, code, base)
            if value and kind in ("", "n"):
                try:  # 0.1 + 0.2 and 1.2E+3 as a person would write them
                    return f"{float(value):.10g}" if "." in value or "E" in value.upper() else value
                except ValueError:
                    return value
            return value

        parts, found = [], []
        for name, path in sheets:
            root = _xml(zf, path)
            if root is None:
                continue
            rows: list[list[str]] = []
            for row in (e for e in root.iter() if _name(e) == "row"):
                cells: list[str] = []
                for c in (e for e in row if _name(e) == "c"):
                    letters = re.match(r"[A-Z]+", c.get("r", ""))
                    if letters:  # empty cells are left out of the file: keep the columns lined up
                        at = 0
                        for ch in letters.group():
                            at = at * 26 + ord(ch) - 64
                        cells += [""] * (min(at, 400) - 1 - len(cells))
                    cells.append(cell(c))
                rows.append(cells)
                if len(rows) >= MAX_ROWS:
                    break
            text, stands_out = describe_table(rows, name)
            if text:
                parts.append(text)
                found += stands_out[: 8 if len(sheets) == 1 else 4]
        pictures = _pictures_in(zf, "xl/media/")
    text = "\n\n".join(parts)
    return Read(f"Excel workbook, {len(sheets)} sheet{'s' if len(sheets) != 1 else ''}", text, found + _highlights(text[:60_000])[:2], pictures)


def read_xls(raw: bytes) -> Read:
    import xlrd

    try:
        book = xlrd.open_workbook(file_contents=raw, logfile=io.StringIO())
    except Exception as exc:
        if raw.lstrip()[:1] == b"<":  # many systems export HTML and call it .xls
            return read_html(raw)
        raise UnreadableError("The file needs a password or is damaged.") from exc
    parts, found = [], []
    for sheet in book.sheets():
        rows = []
        for r in range(min(sheet.nrows, MAX_ROWS)):
            row = []
            for c in sheet.row(r):
                if c.ctype == xlrd.XL_CELL_DATE:
                    row.append(_excel_date(str(c.value), "", datetime(1904, 1, 1) if book.datemode else datetime(1899, 12, 30)))
                elif c.ctype == xlrd.XL_CELL_NUMBER:
                    row.append(f"{c.value:.10g}" if c.value != int(c.value) else str(int(c.value)))
                else:
                    row.append("" if c.ctype == xlrd.XL_CELL_ERROR else str(c.value))
            rows.append(row)
        text, stands_out = describe_table(rows, f'"{sheet.name}"')
        if text:
            parts.append(text)
            found += stands_out[: 8 if book.nsheets == 1 else 4]
    return Read(f"Excel workbook, {book.nsheets} sheet{'s' if book.nsheets != 1 else ''}", "\n\n".join(parts), found)


def read_pptx(raw: bytes) -> Read:
    def paragraphs(root: ET.Element) -> list[str]:
        out = []
        for p in (e for e in root.iter() if _name(e) == "p"):
            if line := "".join(t.text or "" for t in p.iter() if _name(t) == "t").strip():
                out.append(line)
        return out

    with _unzip(raw) as zf:
        slides = _by_number(zf.namelist(), r"ppt/slides/slide(\d+)\.xml")
        parts = []
        for i, name in enumerate(slides, 1):
            root = _xml(zf, name)
            lines = paragraphs(root) if root is not None else []
            rels = _xml(zf, name.replace("slides/", "slides/_rels/") + ".rels")
            for rel in rels if rels is not None else ():
                if "notesSlide" in (rel.get("Type") or ""):
                    notes = _xml(zf, "ppt/" + (rel.get("Target") or "").removeprefix("../"))
                    said = [n for n in (paragraphs(notes) if notes is not None else []) if not n.isdigit()]
                    if said:
                        lines.append("Notes: " + " ".join(said))
            parts.append(f"Slide {i}:\n" + "\n".join(lines))
        pictures = _pictures_in(zf, "ppt/media/")
    text = "\n\n".join(parts)
    return Read(f"presentation, {len(slides)} slides", text, _highlights(text), pictures)


def read_open_document(raw: bytes) -> Read:
    """.odt, .ods and .odp"""
    with _unzip(raw) as zf:
        root = _xml(zf, "content.xml")
        pictures = _pictures_in(zf, "Pictures/")
    if root is None:
        raise UnreadableError("The file needs a password or is damaged.")
    tables = [e for e in root.iter() if _name(e) == "table"]
    in_tables = {id(e) for t in tables for e in t.iter()}
    lines = ["".join(p.itertext()).strip() for p in root.iter() if _name(p) in ("p", "h") and id(p) not in in_tables]
    parts, found = ["\n".join(x for x in lines if x)], []

    def times(el: ET.Element, what: str, most: int) -> int:
        n = next((v for k, v in el.attrib.items() if k.endswith(f"}}number-{what}-repeated")), "1")
        return min(int(n) if n.isdigit() else 1, most)

    for t in tables:
        rows = []
        for row in (r for r in t.iter() if _name(r) == "table-row"):
            cells: list[str] = []
            for c in (c for c in row if _name(c) in ("table-cell", "covered-table-cell")):
                cells += [" ".join("".join(p.itertext()) for p in c if _name(p) == "p")] * times(c, "columns", 60)
            rows += [cells] * (times(row, "rows", 200) if any(cells) else 1)
        name = next((v for k, v in t.attrib.items() if k.endswith("}name")), "")
        text, stands_out = describe_table(rows[:MAX_ROWS], f'"{name}"' if name else "")
        parts.append(text)
        found += stands_out[:5]
    return Read("document", "\n\n".join(p for p in parts if p), found, pictures)


# --- PDF -------------------------------------------------------------------------------------------------------

_pdfium = threading.Lock()  # PDFium works for one caller at a time


def read_pdf(raw: bytes) -> Read:
    import pypdfium2 as pdfium

    with _pdfium:
        try:
            doc = pdfium.PdfDocument(raw)
        except pdfium.PdfiumError as exc:
            raise UnreadableError("The PDF needs a password." if "password" in str(exc).lower() else "The PDF is damaged.") from exc
        try:
            total = len(doc)
            parts, pictures, skipped = [], [], 0
            for i in range(min(total, MAX_PAGES)):
                page = doc[i]
                words = page.get_textpage().get_text_bounded().replace("\r\n", "\n").strip()
                # Fonts without a character map come out as boxes; a scan has next to no text at all
                readable = sum(ch.isalnum() for ch in words) >= 25 and words.count("\ufffd") + words.count("\ufffe") < len(words) * 0.05
                if readable:
                    parts.append(f"Page {i + 1}:\n{words}" if total > 1 else words)
                elif len(pictures) < MAX_PICTURES:
                    shot = page.render(scale=min(2.2, 2200 / max(page.get_size()))).to_pil().convert("L")
                    out = io.BytesIO()
                    shot.save(out, "JPEG", quality=85)
                    pictures.append((f"Page {i + 1}", out.getvalue(), "image/jpeg"))
                    if words:
                        parts.append(f"Page {i + 1}:\n{words}")
                else:
                    skipped += 1
        finally:
            doc.close()
    text = "\n\n".join(parts)
    found = _highlights(text)
    if total > MAX_PAGES:
        found.insert(0, f"Only the first {MAX_PAGES} of {total} pages were read.")
    return Read(f"PDF, {total} page{'s' if total != 1 else ''}", text, found, pictures, skipped)


# --- Text, mail, archives ------------------------------------------------------------------------------------------


def read_text(raw: bytes, name: str = "") -> Read:
    text = _decode(raw).strip()
    if name.endswith(".json"):
        try:
            text = json.dumps(json.loads(text), indent=1, ensure_ascii=False)
        except ValueError:
            pass
    lines = text.splitlines()
    if len(text) > MAX_TEXT:
        # A long log: how it starts, every different complaint with how often it came, how it ends
        shape = Counter(re.sub(r"\d+", "#", ln.strip())[:200] for ln in lines if _TROUBLE_RE.search(ln))
        first: dict[str, str] = {}
        for ln in lines:
            first.setdefault(re.sub(r"\d+", "#", ln.strip())[:200], ln.strip()[:400])
        trouble = "\n".join(f"({n}x) {first[s]}" for s, n in shape.most_common(80))
        text = f"{text[:15_000]}\n\n[The problem lines, with how often each came]\n{trouble[:25_000]}\n\n[The end of the file]\n{text[-15_000:]}"
    return Read(f"text file, {len(lines)} lines", text, _highlights(text))


def read_html(raw: bytes) -> Read:
    from bs4 import BeautifulSoup

    soup = BeautifulSoup(raw, "html.parser")
    for tag in soup(["script", "style", "noscript"]):
        tag.decompose()
    parts, found = [], []
    for table in soup.find_all("table"):
        if table.find("table"):
            continue  # only a frame around the real one
        rows = [[c.get_text(" ", strip=True) for c in tr.find_all(["td", "th"])] for tr in table.find_all("tr")]
        if len(rows) >= 3 and max((len(r) for r in rows), default=0) >= 2:
            text, stands_out = describe_table(rows[:MAX_ROWS])
            parts.append(text)
            found += stands_out[:5]
            table.decompose()
    parts.insert(0, soup.get_text("\n", strip=True))
    return Read("web page", "\n\n".join(p for p in parts if p), found)


def read_rtf(raw: bytes) -> Read:
    text = raw.decode("latin-1")
    text = re.sub(r"\{\\(?:\*|fonttbl|colortbl|stylesheet|info|pict)[^{}]*(?:\{[^{}]*\}[^{}]*)*\}", "", text)
    text = re.sub(r"\\'([0-9a-fA-F]{2})", lambda m: bytes.fromhex(m[1]).decode("cp1252", "replace"), text)
    text = re.sub(r"\\u(-?\d+)\??", lambda m: chr(int(m[1]) % 65536), text)
    text = re.sub(r"\\(?:par|line|row)\b ?", "\n", text)
    text = re.sub(r"\\(?:tab|cell)\b ?", "\t", text)
    text = re.sub(r"\\[a-z]+-?\d* ?|[{}]|\\\*", "", text)
    return Read("document", re.sub(r"\n{3,}", "\n\n", text).strip())


def read_old_office(raw: bytes) -> Read:
    """.doc, .ppt and .msg from before 2007: the words, without the layout."""
    wide = [m.group().decode("utf-16-le") for m in re.finditer(rb"(?:[\x09\x0a\x0d\x20-\x7e]\x00){12,}", raw)]
    narrow = [m.group().decode("latin-1") for m in re.finditer(rb"[\x09\x0a\x0d\x20-\x7e\xa0-\xff]{24,}", raw)]
    runs = wide if sum(map(len, wide)) > sum(map(len, narrow)) else narrow
    text = "\n".join(r.replace("\r", "\n").strip() for r in runs if sum(ch.isalpha() or ch == " " for ch in r) > len(r) * 0.7)
    if len(text) < 40:
        raise UnreadableError("This is an old Office file that I can't open. Ask for it as PDF, or open it in Gmail.")
    return Read("old Office file (words only, the layout is lost)", text, _highlights(text))


# --- Putting it together ----------------------------------------------------------------------------------------


def _kind_of(raw: bytes, name: str, mime: str) -> str:
    """What the file really is. Its first bytes are more honest than its name."""
    head = raw[:8]
    if head.startswith(b"%PDF") or b"%PDF-" in raw[:1024]:
        return "pdf"
    if head.startswith(b"PK"):
        try:
            with zipfile.ZipFile(io.BytesIO(raw)) as zf:
                names = zf.namelist()
        except zipfile.BadZipFile:
            return "zip"
        for start, kind in (("word/", "docx"), ("xl/", "xlsx"), ("ppt/", "pptx")):
            if "[Content_Types].xml" in names and any(n.startswith(start) for n in names):
                return kind
        return "odf" if "content.xml" in names and "mimetype" in names else "zip"
    if head.startswith((b"\x89PNG", b"\xff\xd8\xff", b"GIF8", b"BM", b"II*\x00", b"MM\x00*")) or raw[8:12] == b"WEBP":
        return "image"
    if head.startswith(b"\xd0\xcf\x11\xe0"):
        return "xls" if name.endswith((".xls", ".xlt")) or "excel" in mime or b"W\x00o\x00r\x00k\x00b\x00o\x00o\x00k\x00" in raw else "ole"
    if head.startswith(b"\x1f\x8b"):
        return "gzip"
    if head.startswith(b"{\\rtf"):
        return "rtf"
    if mime.startswith("audio/") or name.endswith(AUDIO_EXTS):
        return "audio"
    if mime.startswith("video/"):
        return "video"
    if name.endswith((".eml", ".mht")) or mime == "message/rfc822":
        return "eml"
    if name.endswith(".xls"):
        return "xls"
    start = raw[:4096]
    if b"\x00" in start and start[:2] not in (b"\xff\xfe", b"\xfe\xff"):
        return "image" if mime.startswith("image/") or name.endswith(IMAGE_EXTS) else "binary"
    if name.endswith((".html", ".htm")) or mime == "text/html" or re.match(rb"\s*<(?:!doctype html|html|table)", start, re.I):
        return "html"
    if name.endswith((".csv", ".tsv")) or "csv" in mime:
        return "csv"
    return "text"


_READERS = {
    "pdf": read_pdf, "docx": read_docx, "xlsx": read_xlsx, "pptx": read_pptx, "odf": read_open_document,
    "xls": read_xls, "ole": read_old_office, "rtf": read_rtf, "html": read_html, "csv": read_csv,
}


async def _read(settings: Settings, raw: bytes, name: str, mime: str, subject: str, depth: int = 0) -> Read:
    kind = _kind_of(raw, name.lower(), mime)
    if kind == "image":
        seen = await analyze_image_bytes(settings, raw, mime_type=mime, filename=name, email_subject=subject)
        if seen["provider"] in ("none", "failed", "unconfigured"):
            raise UnreadableError(seen["summary"])
        return Read("picture", "\n".join(x for x in (seen["summary"], seen["extracted_text"]) if x), seen["key_findings"])
    if kind == "audio":
        from emailbot.llm.voice import VoiceTranscriptionError, transcribe_audio

        try:
            said = (await transcribe_audio(raw, filename=name)).get("text", "").strip()
        except VoiceTranscriptionError as exc:
            raise UnreadableError("The recording could not be written out.") from exc
        return Read("recording", f'Somebody says: "{said}"' if said else "Nothing is said in it.")
    if kind == "video":
        raise UnreadableError("It is a video. Open it in Gmail to watch it.")
    if kind == "binary":
        raise UnreadableError("I don't know this kind of file.")
    if kind == "gzip":
        with gzip.GzipFile(fileobj=io.BytesIO(raw)) as gz:
            inner = await asyncio.to_thread(gz.read, MAX_UNPACKED)
        return await _read(settings, inner, re.sub(r"\.(?:gz|tgz)$", "", name, flags=re.I), "", subject, depth)
    if kind in ("zip", "eml"):
        return await _read_bundle(settings, raw, kind, subject, depth)
    reader = _READERS.get(kind)
    read = await (asyncio.to_thread(reader, raw) if reader else asyncio.to_thread(read_text, raw, name.lower()))

    for where, picture, pic_mime in read.pictures[:MAX_PICTURES]:
        seen = await analyze_image_bytes(settings, picture, mime_type=pic_mime, filename=name, email_subject=subject)
        if seen["provider"] in ("none", "failed", "unconfigured"):
            read.skipped_pictures += 1
            continue
        words = seen["extracted_text"] or seen["summary"]
        read.text += f"\n\n{where} (read from a picture):\n{words}"
        read.findings += seen["key_findings"][:2]
    read.skipped_pictures += max(0, len(read.pictures) - MAX_PICTURES)
    return read


async def _read_bundle(settings: Settings, raw: bytes, kind: str, subject: str, depth: int) -> Read:
    """A zip, or a mail attached to a mail: everything inside it, one after the other."""
    parts: list[str] = []
    inside: list[tuple[str, bytes, str]] = []
    if kind == "zip":
        with _unzip(raw) as zf:
            files = [i for i in zf.infolist() if not i.is_dir() and not i.filename.startswith("__MACOSX")]
            parts.append(f"Files inside: {', '.join(i.filename for i in files[:40])}")
            for i in files[:MAX_FILES_IN_ZIP]:
                if i.flag_bits & 1:
                    raise UnreadableError("The zip needs a password.")
                inside.append((i.filename, zf.read(i), ""))
        what = f"zip with {len(files)} file{'s' if len(files) != 1 else ''}"
    else:
        msg = email.message_from_bytes(raw, policy=email.policy.default)
        parts.append("\n".join(f"{h}: {msg[h]}" for h in ("From", "To", "Date", "Subject") if msg[h]))
        body = msg.get_body(preferencelist=("plain", "html"))
        if body is not None:
            words = body.get_content()
            parts.append(read_html(words.encode()).text if body.get_content_type() == "text/html" else words)
        for part in msg.iter_attachments():
            data = part.get_payload(decode=True) or (part.get_content().as_bytes() if part.get_content_type() == "message/rfc822" else b"")
            inside.append((part.get_filename() or "file", data, part.get_content_type()))
        what = "forwarded mail"
    found: list[str] = []
    skipped = 0
    for name, data, mime in inside:
        if depth >= 2 or not data or not is_meaningful_attachment({"filename": name, "mime_type": mime, "size": len(data)}):
            continue
        try:
            read = await _read(settings, data, name, mime, subject, depth + 1)
        except UnreadableError as exc:
            parts.append(f"=== {name} ===\nNot read: {exc}")
            continue
        parts.append(f"=== {name} ({read.kind}) ===\n{read.text}")
        found += [f"{name}: {f}" for f in read.findings[:3]]
        skipped += read.skipped_pictures
    return Read(what, "\n\n".join(parts), found, skipped_pictures=skipped)


async def analyze_attachment(
    settings: Settings, raw: bytes, *, filename: str, mime_type: str, email_subject: str = ""
) -> dict[str, Any]:
    """What is in the file: {summary, extracted_text, key_findings, provider}. Never raises."""
    name = filename or "file"
    try:
        read = await _read(settings, raw, name, (mime_type or "").lower(), email_subject)
    except UnreadableError as exc:
        return {"summary": str(exc), "extracted_text": "", "key_findings": [], "provider": "unread", "unread": True}
    except Exception as exc:
        log.warning("attachment_read_failed", kind=name.rsplit(".", 1)[-1][:8], error=type(exc).__name__)
        return {
            "summary": "I could not open this file. Open it in Gmail.",
            "extracted_text": "", "key_findings": [], "provider": "unread", "unread": True,
        }
    text = re.sub(r"[ \t]+\n", "\n", read.text.replace("\x00", "")).strip()
    found = list(dict.fromkeys(f for f in read.findings if f))[:8]
    if read.skipped_pictures:
        n = read.skipped_pictures
        found.append(f"{n} scanned page{'s' if n != 1 else ''} or picture{'s' if n != 1 else ''} in it could not be read.")
    if len(text) > MAX_TEXT:
        text = text[:MAX_TEXT]
        found.append("The file is very long; only the first part was read.")
    summary = read.kind[0].upper() + read.kind[1:]
    return {
        "summary": f"{summary}." if text else f"{summary}, but there are no words in it.",
        "extracted_text": text,
        "key_findings": found,
        "provider": "reader",
    }


# --- Picking the part that matters ------------------------------------------------------------------------------

_COMMON = frozenset(
    "the and for with that this from have has was were are you your our please find attached attachment file files document "
    "kindly regards dear hello will would should could can not but all any its his her their they them been about into what "
    "which when where who how why there here also just than then more some said says tell read see open".split()
)


def _words(text: str) -> set[str]:
    return {w for w in re.findall(r"[a-z0-9][a-z0-9_.-]{2,}", text.lower()) if w not in _COMMON}


def excerpt(text: str, about: str, budget: int) -> str:
    """The parts of [text] that matter for [about], in their own order, within [budget] characters."""
    if len(text) <= budget:
        return text
    pieces: list[str] = []
    for line in text.splitlines():
        if pieces and len(pieces[-1]) + len(line) < 350 and " | " not in line:
            pieces[-1] += "\n" + line
        else:
            pieces.extend(line[i : i + 700] for i in range(0, max(1, len(line)), 700))
    wanted = _words(about)
    rare = Counter(w for p in pieces for w in _words(p) & wanted)

    def score(i: int) -> float:
        s = sum(1 + 3 / rare[w] for w in _words(pieces[i]) & wanted)
        if re.match(r"(?:Table|Slide|Page|===)", pieces[i]):
            s += 0.5
        return s + (0.4 if _TROUBLE_RE.search(pieces[i]) else 0)

    keep: set[int] = set()
    used = 0
    head = budget * (0.25 if rare else 0.75)
    for i, piece in enumerate(pieces):  # how it starts says what it is, and holds a table's header
        if used + len(piece) > head and i > 1:
            break
        keep.add(i)
        used += len(piece) + 1
    for i in sorted(range(len(pieces)), key=lambda i: (-score(i), i)):
        if i not in keep and used + len(pieces[i]) + 6 <= budget:
            keep.add(i)
            used += len(pieces[i]) + 6
    out: list[str] = []
    last = -1
    for i in sorted(keep):
        if i != last + 1:
            out.append("[…]")
        out.append(pieces[i])
        last = i
    if last != len(pieces) - 1:
        out.append("[…]")
    return "\n".join(out)[: budget + 200]
