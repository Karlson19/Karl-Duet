"""Email content sanitizer — strips hidden HTML/CSS, zero-width/bidi chars, and quoted reply chains.

Adapted from inbox-zero's content-sanitizer.ts defense-in-depth patterns.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from bs4 import BeautifulSoup, Comment, Tag

INVISIBLE_CHARS_RE = re.compile(r"[\u200B-\u200D\u2060\uFEFF\u202A-\u202E\u2066-\u2069]")
QUOTED_HEADER_RE = re.compile(
    r"(?im)^(?:on .{10,120} wrote:|-{2,}\s*original message\s*-{2,}|from:\s+.+\nsent:\s+.+|begin forwarded message:)"
)
CONFIDENTIALITY_FOOTER_RE = re.compile(
    r"(?is)\n+(?:the content of this email is confidential|this email and any attachments are confidential|confidentiality notice:).*"
)
WHITESPACE_RUN_RE = re.compile(r"\n{3,}")
HTML_SNIFF_RE = re.compile(
    r"(?i)(?:<!doctype\s+html|<html\b|<head\b|<body\b|<table\b|<tbody\b|<tr\b|<td\b|<div\b|<p\b|<h[1-6]\b|<br\s*/?>)"
)


@dataclass
class SanitizedEmail:
    text: str
    hidden_elements_removed: int = 0
    invisible_chars_removed: int = 0
    truncated: bool = False


def strip_invisible_chars(text: str) -> tuple[str, int]:
    cleaned, count = INVISIBLE_CHARS_RE.subn("", text)
    return cleaned, count


def _parse_inline_style(style: str) -> dict[str, str]:
    props: dict[str, str] = {}
    for decl in style.split(";"):
        if ":" not in decl:
            continue
        k, v = decl.split(":", 1)
        props[k.strip().lower()] = v.strip().lower().replace("!important", "").strip()
    return props


def _is_hidden_style(style: str, *, has_child_tags: bool = False) -> bool:
    props = _parse_inline_style(style)
    if props.get("display") == "none":
        return True
    if props.get("visibility") in {"hidden", "collapse"}:
        return True
    opacity = props.get("opacity")
    if opacity is not None:
        try:
            if float(opacity) <= 0.05:
                return True
        except ValueError:
            pass
    # Only treat font-size:0 as hidden on leaf text elements (MJML/responsive email
    # wrappers often put font-size:0px on layout divs whose children reset font-size).
    font_size = props.get("font-size", "")
    if not has_child_tags and re.fullmatch(r"0+(?:\.0+)?(?:px|pt|em|rem|%)?", font_size):
        return True
    color = props.get("color", "")
    bg = props.get("background-color", props.get("background", ""))
    if not has_child_tags and color == "transparent":
        return True
    white_vals = {"white", "#fff", "#ffffff", "rgb(255,255,255)", "rgb(255, 255, 255)"}
    if not has_child_tags and color in white_vals and bg in white_vals:
        return True
    w = props.get("width", "")
    h = props.get("height", "")
    if (
        re.fullmatch(r"0+(?:px)?", w)
        and re.fullmatch(r"0+(?:px)?", h)
        and props.get("overflow") == "hidden"
    ):
        return True
    return False


def _extract_clean_html_text(html: str) -> tuple[str, int]:
    soup = BeautifulSoup(html, "html.parser")
    hidden_count = 0

    for comment in soup.find_all(string=lambda s: isinstance(s, Comment)):
        comment.extract()
        hidden_count += 1

    for tag in list(soup.find_all(["script", "style", "noscript", "template", "head"])):
        tag.decompose()

    # Remove Gmail/Outlook quoted reply containers so we focus on the newest message
    for quote in list(soup.find_all(["blockquote"])):
        quote.decompose()
    for tag in list(soup.find_all(True)):
        if not isinstance(tag, Tag) or tag.attrs is None:
            continue
        classes = " ".join(tag.get("class") or []).lower()
        tag_id = str(tag.get("id") or "").lower()
        if "gmail_quote" in classes or "gmail_extra" in classes or tag_id == "divrplyfwdmsg":
            tag.decompose()
            continue
        if tag.has_attr("hidden") or str(tag.get("aria-hidden", "")).lower() == "true":
            tag.decompose()
            hidden_count += 1
            continue
        style = str(tag.get("style") or "")
        if style and _is_hidden_style(style, has_child_tags=(tag.find(True) is not None)):
            tag.decompose()
            hidden_count += 1

    text = soup.get_text(separator="\n")
    # Collapse excessive per-line leading/trailing whitespace common in HTML table emails
    lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in text.splitlines()]
    compact_lines = [ln for ln in lines if ln]
    return "\n".join(compact_lines), hidden_count


def _strip_quoted_plain_text(text: str) -> str:
    # Cut at common reply separators ("On Mon, Dec 14... wrote:")
    match = QUOTED_HEADER_RE.search(text)
    if match and match.start() > 20:
        text = text[: match.start()]

    # Drop trailing '>' quoted lines while preserving top content
    lines = text.splitlines()
    kept: list[str] = []
    for line in lines:
        if line.lstrip().startswith(">"):
            continue
        kept.append(line.rstrip())
    text = "\n".join(kept)

    # Strip boilerplate confidentiality footers
    text = CONFIDENTIALITY_FOOTER_RE.sub("", text)
    text = WHITESPACE_RUN_RE.sub("\n\n", text)
    return text.strip()


def sanitize_email_content(
    body_text: str,
    body_html: str,
    snippet: str = "",
    max_chars: int = 3500,
) -> SanitizedEmail:
    """Produce clean, bounded plain text from an email while tracking hidden-content attacks."""
    hidden_removed = 0
    invisible_removed = 0

    # Always inspect HTML if present to catch hidden-CSS injection attempts even when plain text exists
    html_clean_text = ""
    if body_html:
        html_no_inv, inv_h = strip_invisible_chars(body_html)
        invisible_removed += inv_h
        html_clean_text, hidden_removed = _extract_clean_html_text(html_no_inv)

    if body_text:
        plain_no_inv, inv_p = strip_invisible_chars(body_text)
        invisible_removed += inv_p
        # Some automated mailers put raw HTML inside text/plain MIME parts!
        if HTML_SNIFF_RE.search(plain_no_inv):
            parsed_from_plain, hidden_p = _extract_clean_html_text(plain_no_inv)
            hidden_removed += hidden_p
            chosen = parsed_from_plain
        else:
            chosen = plain_no_inv
    elif html_clean_text:
        chosen = html_clean_text
    else:
        snip_no_inv, inv_s = strip_invisible_chars(snippet or "")
        invisible_removed += inv_s
        chosen = snip_no_inv

    cleaned = _strip_quoted_plain_text(chosen)
    if not cleaned and html_clean_text:
        cleaned = _strip_quoted_plain_text(html_clean_text)

    truncated = False
    if len(cleaned) > max_chars:
        cleaned = cleaned[:max_chars].rstrip() + "\n[...truncated]"
        truncated = True

    return SanitizedEmail(
        text=cleaned,
        hidden_elements_removed=hidden_removed,
        invisible_chars_removed=invisible_removed,
        truncated=truncated,
    )
