"""Unit tests for Gmail MIME parsing and threaded reply building."""

from __future__ import annotations

import base64
from email import message_from_bytes

from emailbot.mail.gmail import build_reply_mime_b64, parse_gmail_message


def test_parse_gmail_multipart_and_build_threaded_reply() -> None:
    plain_b64 = base64.urlsafe_b64encode(b"Please check SMSC counts ASAP.").decode()
    html_b64 = base64.urlsafe_b64encode(b"<p>Please check <b>SMSC counts</b> ASAP.</p>").decode()
    raw = {
        "id": "gmail_msg_1",
        "threadId": "gmail_thr_1",
        "snippet": "Please check SMSC counts ASAP.",
        "internalDate": "1765700000000",
        "labelIds": ["INBOX", "UNREAD"],
        "payload": {
            "mimeType": "multipart/alternative",
            "headers": [
                {"name": "From", "value": "Boss Lead <boss@company.com>"},
                {"name": "To", "value": "Karl <karl@company.com>, noc@company.com"},
                {"name": "Subject", "value": "Daily SMSC Report"},
                {"name": "Message-ID", "value": "<msg-123@company.com>"},
                {"name": "References", "value": "<root-000@company.com>"},
            ],
            "parts": [
                {"mimeType": "text/plain", "body": {"data": plain_b64}},
                {"mimeType": "text/html", "body": {"data": html_b64}},
            ],
        },
    }

    parsed = parse_gmail_message(raw)
    assert parsed.from_email == "boss@company.com"
    assert parsed.from_name == "Boss Lead"
    assert parsed.to_emails == ["karl@company.com", "noc@company.com"]
    assert parsed.body_text == "Please check SMSC counts ASAP."
    assert "<p>Please check" in parsed.body_html

    reply_b64 = build_reply_mime_b64(
        parsed,
        "Acknowledged, checking now.",
        to_email="boss@company.com",
    )
    mime = message_from_bytes(base64.urlsafe_b64decode(reply_b64))
    assert mime["To"] == "boss@company.com"
    assert mime["Subject"] == "Re: Daily SMSC Report"
    assert mime["In-Reply-To"] == "<msg-123@company.com>"
    assert mime["References"] == "<root-000@company.com> <msg-123@company.com>"
    assert "Acknowledged, checking now." in mime.get_payload()
