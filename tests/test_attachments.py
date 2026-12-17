"""Reading files: each kind is generated here, so what must come out is known exactly."""

from __future__ import annotations

import email.message
import gzip
import io
import zipfile
from types import SimpleNamespace

import pytest

from emailbot.config import Settings
from emailbot.mail import attachments as A


def make_zip(files: dict[str, str | bytes]) -> bytes:
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in files.items():
            zf.writestr(name, data)
    return out.getvalue()


def make_xlsx() -> bytes:
    main = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
    rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    rows = "".join(
        f'<row r="{i + 3}"><c r="A{i + 3}" t="inlineStr"><is><t>Client {i}</t></is></c>'
        f'<c r="C{i + 3}"><v>{i * 10}</v></c><c r="D{i + 3}" s="1"><v>{46372 + i}</v></c></row>'
        for i in range(40)
    )
    return make_zip({
        "[Content_Types].xml": "<Types/>",
        "xl/workbook.xml": f'<workbook {main} xmlns:r="{rel}"><sheets><sheet name="Totals" sheetId="1" r:id="rId2"/>'
                           f'<sheet name="Failures" sheetId="2" r:id="rId1"/></sheets></workbook>',
        "xl/_rels/workbook.xml.rels": '<Relationships xmlns="x"><Relationship Id="rId1" Target="worksheets/sheet1.xml"/>'
                                      '<Relationship Id="rId2" Target="worksheets/sheet2.xml"/></Relationships>',
        "xl/styles.xml": f'<styleSheet {main}><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs></styleSheet>',
        "xl/sharedStrings.xml": f"<sst {main}><si><t>Client</t></si><si><r><t>Fail</t></r><r><t>ed</t></r></si></sst>",
        "xl/worksheets/sheet1.xml": f'<worksheet {main}><sheetData>'
                                    '<row r="1"><c r="A1" t="inlineStr"><is><t>Failed messages, December</t></is></c></row>'
                                    '<row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2" t="inlineStr"><is><t>Note</t></is></c>'
                                    '<c r="C2" t="s"><v>1</v></c><c r="D2" t="inlineStr"><is><t>Day</t></is></c></row>'
                                    f"{rows}"
                                    '<row r="50"><c r="B50" t="inlineStr"><is><t>bind lost</t></is></c></row></sheetData></worksheet>',
        "xl/worksheets/sheet2.xml": f'<worksheet {main}><sheetData><row r="1"><c r="A1"><v>0.30000000000000004</v></c></row></sheetData></worksheet>',
    })


def make_docx() -> bytes:
    w = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
    p = lambda t: f"<w:p><w:r><w:t>{t}</w:t></w:r></w:p>"  # noqa: E731
    row = lambda *c: "<w:tr>" + "".join(f"<w:tc>{p(x)}</w:tc>" for x in c) + "</w:tr>"  # noqa: E731
    return make_zip({
        "[Content_Types].xml": "<Types/>",
        "word/document.xml": f"<w:document {w}><w:body>{p('Service agreement')}<w:tbl>{row('Item', 'Price')}{row('Short code', 'GHS 1,200')}</w:tbl>{p('Signed in Accra')}</w:body></w:document>",
        "word/header1.xml": f"<w:hdr {w}>{p('Contract 77-B')}</w:hdr>",
        "word/footnotes.xml": f"<w:footnotes {w}><w:footnote>{p('Prices exclude VAT')}</w:footnote></w:footnotes>",
    })


def make_pdf(lines: list[str], pages: int = 1) -> bytes:
    """A small but valid PDF with real text in it."""
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", ""]
    kids = []
    for n in range(pages):
        stream = "BT /F1 12 Tf 50 780 Td 16 TL " + " ".join(f"({t.replace('#', str(n + 1))}) Tj T*" for t in lines) + " ET"
        objects.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents {len(objects) + 2} 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>")
        kids.append(f"{len(objects)} 0 R")
        objects.append(f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream")
    objects[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {pages} >>"
    out, at = "%PDF-1.4\n", []
    for i, o in enumerate(objects, 1):
        at.append(len(out))
        out += f"{i} 0 obj\n{o}\nendobj\n"
    table = "".join(f"{a:010d} 00000 n \n" for a in at)
    return (out + f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n{table}trailer << /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{len(out)}\n%%EOF").encode("latin-1")


def make_scan() -> bytes:
    """A PDF that is only a picture of a page."""
    from PIL import Image, ImageDraw

    im = Image.new("RGB", (600, 800), "white")
    ImageDraw.Draw(im).text((40, 40), "INVOICE 4471", fill="black")
    out = io.BytesIO()
    im.save(out, "PDF")
    return out.getvalue()


@pytest.fixture
def eyes(monkeypatch):
    """Stands in for the vision model; records what it was shown."""
    shown: list[dict] = []
    answer = {"summary": "A scanned invoice.", "extracted_text": "INVOICE 4471\nTotal due GHS 9,310", "key_findings": ["GHS 9,310 due"], "provider": "fake"}

    async def look(settings, raw, **kw):
        shown.append({"size": len(raw), **kw})
        return dict(answer)

    monkeypatch.setattr(A, "analyze_image_bytes", look)
    return SimpleNamespace(shown=shown, answer=answer)


async def read(raw: bytes, name: str, mime: str = "") -> dict:
    return await A.analyze_attachment(Settings(_env_file=None), raw, filename=name, mime_type=mime)


async def test_excel_reads_every_sheet_keeps_columns_and_dates_and_adds_up():
    got = await read(make_xlsx(), "report.xlsx")
    text = got["extracted_text"]
    assert text.index('"Totals"') < text.index('"Failures"')  # in the order of the workbook, not of the files
    assert "Client 39 | 390 | 2027-01-24" in text.replace(" |  | ", " | ")
    assert "Client | Note | Failed | Day" in text
    assert "\n | bind lost |  |" in text  # a gap in the row does not shift the cells after it
    assert "0.3" in text and "0.30000000000000004" not in text
    facts = " ".join(got["key_findings"])
    assert "Failed: total 7,800, highest 390 (Client 39), lowest 0 (Client 0)" in facts


async def test_csv_totals_cover_all_rows_and_skip_numbers_that_are_names():
    rows = "\n".join(f"23324400{i:04d};Client {i};{i};{i % 3}%" for i in range(3000))
    got = await read(f"MSISDN;Client;Sent;Failure rate\n{rows}\nTotal;;4498500;\n".encode(), "x.csv", "text/csv")
    facts = " ".join(got["key_findings"])
    assert "Sent: total 4,498,500" in facts
    assert "Failure rate: average 1" in facts
    assert "MSISDN: total" not in facts


async def test_word_reads_tables_headers_and_footnotes():
    text = (await read(make_docx(), "contract.docx"))["extracted_text"]
    assert text.splitlines() == ["Contract 77-B", "Service agreement", "Item | Price", "Short code | GHS 1,200", "Signed in Accra", "Footnotes:", "Prices exclude VAT"]


async def test_pdf_reads_every_page():
    got = await read(make_pdf(["Maintenance window # starts at 23:00", "Expected downtime forty minutes for all clients"], pages=4), "notice.pdf")
    assert got["summary"] == "PDF, 4 pages."
    assert "Page 4:\nMaintenance window 4 starts at 23:00" in got["extracted_text"]


async def test_a_scanned_pdf_is_read_with_the_eyes(eyes):
    got = await read(make_scan(), "scan.pdf")
    assert "Total due GHS 9,310" in got["extracted_text"]
    assert eyes.shown[0]["mime_type"] == "image/jpeg"


async def test_a_scan_nobody_could_read_is_admitted(eyes):
    eyes.answer["provider"] = "failed"
    got = await read(make_scan(), "scan.pdf")
    assert got["extracted_text"] == ""
    assert "could not be read" in got["key_findings"][0]


async def test_the_real_kind_wins_over_the_name():
    got = await read(make_pdf(["This was uploaded without a proper name at all"]), "document", "application/octet-stream")
    assert "without a proper name" in got["extracted_text"]
    html = await read(b"<html><table><tr><th>Route</th><th>Count</th></tr><tr><td>MTN</td><td>5</td></tr><tr><td>AT</td><td>7</td></tr></table></html>", "export.xls")
    assert "MTN | 5" in html["extracted_text"]


async def test_zip_and_forwarded_mail_are_opened():
    mail = email.message.EmailMessage()
    mail["From"], mail["Subject"] = "Ama <ama@client.example>", "Numbers"
    mail.set_content("See the sheet.")
    mail.add_attachment(b"Route,Count\nMTN,5\nAT,7\nTelecel,9\n", maintype="text", subtype="csv", filename="n.csv")
    got = await read(make_zip({"a/notes.txt": "Call the vendor at four", "mail.eml": mail.as_bytes()}), "all.zip")
    text = got["extracted_text"]
    assert "Call the vendor at four" in text and "Subject: Numbers" in text and "Telecel | 9" in text
    assert any("Count: total 21" in f for f in got["key_findings"])


async def test_a_long_log_keeps_the_start_the_complaints_and_the_end():
    lines = [f"{i:06d} INFO submit ok" for i in range(40_000)]
    lines[20_000] = "020000 ERROR bind rejected by SMSC 7"
    lines[30_000] = "030000 ERROR bind rejected by SMSC 9"
    for raw, name in (("\n".join(lines).encode(), "app.log"), (gzip.compress("\n".join(lines).encode()), "app.log.gz")):
        text = (await read(raw, name))["extracted_text"]
        assert len(text) <= A.MAX_TEXT
        assert "(2x) 020000 ERROR bind rejected" in text and "039999 INFO" in text and text.startswith("000000 INFO")


@pytest.mark.parametrize(
    ("raw", "name", "why"),
    [
        (b"%PDF-1.4 nothing of use", "x.pdf", "damaged"),
        (b"PK\x03\x04 broken", "x.xlsx", "damaged"),
        (b"\x00\x01\x02\x03" * 50, "x.bin", "don't know this kind"),
        (b"\x00\x00\x00\x20ftypmp42" + b"\x00" * 40, "clip.mp4", "don't know this kind"),
    ],
)
async def test_says_plainly_when_a_file_cannot_be_read(raw, name, why):
    got = await read(raw, name)
    assert got["unread"] is True and why in got["summary"]


async def test_a_zip_that_explodes_is_refused(monkeypatch):
    monkeypatch.setattr(A, "MAX_UNPACKED", 1000)
    got = await read(make_zip({"a.txt": "x" * 5000}), "a.zip")
    assert got["unread"] is True and "too big" in got["summary"]


def test_the_excerpt_keeps_the_header_and_the_rows_that_were_asked_about():
    table = "Table: 900 rows, 3 columns\nClient | Sent | Failed\n" + "\n".join(f"Client {i} | {i} | 0" for i in range(900))
    table = table.replace("Client 777 | 777 | 0", "Telecel Cash | 777 | 41")
    got = A.excerpt(table, "how many failed for Telecel Cash?", 1500)
    assert len(got) < 1800
    assert got.startswith("Table: 900 rows") and "Client | Sent | Failed" in got and "Telecel Cash | 777 | 41" in got and "[…]" in got
    assert A.excerpt("short", "x", 100) == "short"


# --- What the assistant does with them ---------------------------------------------------------------------

SHEET = ("Client,Sent,Failed\n" + "\n".join(f"Client {i},{i * 100},{i}" for i in range(200))).encode()


def with_file(m, name: str = "december.csv", att_id: str = "one", size: int = len(SHEET)):
    m.attachments = [{"attachment_id": att_id, "filename": name, "mime_type": "text/csv", "size": size}]
    return m


async def test_a_draft_uses_the_file_and_never_reads_it_twice():
    from tests.test_mail_desk import CLIENT, REPLY, Desk, mail, reading

    async with Desk([reading(), REPLY, REPLY]) as d:
        asked: list[str] = []

        async def fetch(message_id: str, attachment_id: str) -> bytes:
            asked.append(attachment_id)
            return SHEET

        d.mail.get_attachment_bytes = fetch
        m = with_file(mail("a", CLIENT, group=True, body="Alex, is the failure count for Client 150 right? See the sheet."))
        await d.arrives(m)
        # (how the mail is understood, how the reply is written)
        for call in d.calls[-2:]:
            said = str(call)
            assert "Failed: total 19,900" in said and "Client 150 | 15000 | 150" in said
        # Gmail gives the same file a new id every time
        with_file(m, att_id="two")
        await d.pipeline.generate_magic_reply("a", rough_notes="yes it is right")
        assert asked == ["one"]


async def test_the_same_file_in_another_mail_is_remembered(monkeypatch):
    from tests.test_mail_desk import CLIENT, REPLY, Desk, mail, reading

    import emailbot.engine.pipeline as P

    read_files: list[str] = []

    async def once(settings, raw, *, filename, **kw):
        read_files.append(filename)
        return await A.analyze_attachment(settings, raw, filename=filename, **kw)

    monkeypatch.setattr(P, "analyze_attachment", once)
    async with Desk([reading(), REPLY, reading(), REPLY]) as d:
        d.mail.attachment_blobs = {"a:one": SHEET, "b:other": SHEET}
        await d.arrives(with_file(mail("a", CLIENT, group=True, body="Alex, see the sheet."), name="report.csv"))
        await d.arrives(
            with_file(mail("b", CLIENT, group=True, body="Alex, again: Client 42?", thread="t2"), name="forwarded.csv", att_id="other")
        )
        assert read_files == ["report.csv"]
        assert "File: forwarded.csv" in str(d.calls[-1]) and "Client 42 | 4200 | 42" in str(d.calls[-1])


async def test_a_file_from_earlier_in_the_conversation_is_still_known():
    from tests.test_mail_desk import CLIENT, REPLY, Desk, mail, reading

    async with Desk([reading(), REPLY, reading(), REPLY]) as d:
        d.mail.attachment_blobs = {"a:one": SHEET}
        await d.arrives(with_file(mail("a", CLIENT, group=True, body="Alex, the sheet is attached.")))
        await d.arrives(mail("b", CLIENT, group=True, body="Alex, so what about Client 42?", minutes=5))
        said = str(d.calls[-1])
        assert "sent earlier by Ama" in said and "Client 42 | 4200 | 42" in said


async def test_a_file_that_cannot_be_opened_is_named_and_not_guessed():
    from tests.test_mail_desk import CLIENT, REPLY, Desk, mail, reading

    async with Desk([reading(), REPLY]) as d:
        d.mail.attachment_blobs = {"a:one": b"\x00\x01" * 2000}
        await d.arrives(with_file(mail("a", CLIENT, group=True, body="Alex, see attached."), name="dump.bin"))
        assert "File: dump.bin ---" in str(d.calls[-1]) and "NOT READ: I don't know this kind of file." in str(d.calls[-1])


async def test_the_chat_answers_from_the_file():
    from datetime import timedelta

    from emailbot.db import utc_now_iso
    from tests.test_mail_desk import CLIENT, Desk, mail

    async with Desk([]) as d:
        m = with_file(mail("a", CLIENT, body="The December numbers are attached."))
        m.subject = "GTBank delivery report"
        m.received_at += timedelta(0)
        d.mail.messages_by_id["a"] = m
        d.mail.attachment_blobs = {"a:one": SHEET}
        await d.db.conn.execute(
            "INSERT INTO processed_messages(message_id, thread_id, sender, subject, category, action_taken, summary, processed_at)"
            " VALUES ('a', 't1', ?, 'GTBank delivery report', 'noc_fyi', 'x', '', ?)",
            (CLIENT, utc_now_iso()),
        )
        context = await d.pipeline._build_chat_context("how many failed for Client 150 in the GTBank report?", [])
        assert "Client 150 | 15000 | 150" in context and "Failed: total 19,900" in context
        assert context.index("<untrusted_email>") < context.index("[ATTACHED FILES CONTENT]")


async def test_long_files_share_the_room_fairly():
    from tests.test_mail_desk import Desk

    async with Desk([]) as d:
        async def fetch(message_id: str, attachment_id: str) -> bytes:
            return {"s": b"The code is 4471.", "l": b"word " * 9000}[attachment_id]

        d.mail.get_attachment_bytes = fetch
        files = [("a", "", {"attachment_id": i, "filename": f"{i}.txt", "size": n}) for i, n in (("l", 45000), ("s", 17))]
        text = await d.pipeline._files_text(files, about="", max_chars=3000)
        assert "The code is 4471." in text and 2500 < len(text) < 3800
