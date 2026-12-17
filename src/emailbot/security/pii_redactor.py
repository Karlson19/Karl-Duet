"""Local PII & operational secret redactor before any cloud LLM call."""

from __future__ import annotations

import re
from dataclasses import dataclass

# Secrets / API keys / tokens
SECRET_RE = re.compile(
    r"\b(?:sk-[A-Za-z0-9_-]{16,}|gsk_[A-Za-z0-9_-]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b"
)
BEARER_RE = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._-]{16,}\b")

# IPv4 addresses (server IPs like 198.51.100.42)
IPV4_RE = re.compile(
    r"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"
)

# Bank cards: 13 to 19 digits, plain or in groups
CARD_RE = re.compile(r"(?<![\w+])(?:\d[ -]?){12,18}\d(?!\w)")
# "Your code is 482 913", "OTP: 482913"
ONE_TIME_CODE_RE = re.compile(r"(?i)\b(code|otp|pin|passcode)\b(\D{0,12})\d(?:[ -]?\d){3,7}\b")

# Phone numbers (e.g., 233200000001, +233 20 000 0000, +1-555-123-4567)
PHONE_RE = re.compile(
    r"(?<!\w)(?:\+\d{1,3}[\s.-]?(?:\(?\d{2,4}\)?[\s.-]?){2,4}\d{2,4}|233\d{9}|\b0[235]\d{8}\b)(?!\w)"
)

# Case / Decision / Account IDs (e.g., Case #205841, Decision #410146)
CASE_ID_RE = re.compile(r"(?i)\b(case|decision|ticket|account)\s*(?:#|no\.?|id:?)\s*(\d{4,})\b")


@dataclass
class RedactionResult:
    text: str
    redactions_count: int


def redact_screen_text(text: str) -> str:
    """What an app shows, without card numbers, one-time codes and keys. Names and prices stay: the task needs them."""
    out = SECRET_RE.sub("[secret]", text)
    out = CARD_RE.sub("[card number]", out)
    return ONE_TIME_CODE_RE.sub(lambda m: f"{m.group(1)}{m.group(2)}[code]", out)


def redact_for_cloud_llm(text: str) -> RedactionResult:
    """Mask phone numbers, IPv4 addresses, API secrets, and case/account IDs locally."""
    count = 0

    def _make_replacer(prefix: str):
        idx = 0

        def _repl(_match: re.Match[str]) -> str:
            nonlocal idx, count
            idx += 1
            count += 1
            return f"[{prefix}_{idx}]"

        return _repl

    out = SECRET_RE.sub(_make_replacer("SECRET"), text)
    out = BEARER_RE.sub(_make_replacer("TOKEN"), out)
    out = IPV4_RE.sub(_make_replacer("IP"), out)
    out = PHONE_RE.sub(_make_replacer("PHONE"), out)

    case_idx = 0

    def _case_repl(m: re.Match[str]) -> str:
        nonlocal case_idx, count
        case_idx += 1
        count += 1
        return f"{m.group(1)} [ID_{case_idx}]"

    out = CASE_ID_RE.sub(_case_repl, out)
    return RedactionResult(text=out, redactions_count=count)
