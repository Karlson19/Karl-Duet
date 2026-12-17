"""Gmail API provider with history.list delta sync, label management, and threaded replies."""

from __future__ import annotations

import asyncio
import base64
import re
from datetime import datetime, timezone
from email.message import EmailMessage as StdEmailMessage
from email.mime.text import MIMEText
from email.utils import getaddresses, parseaddr
from pathlib import Path
from typing import Any

from google.auth.exceptions import RefreshError
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError

from emailbot.logging_setup import get_logger
from emailbot.mail.base import EmailMessage, MailAuthError

log = get_logger(__name__)

GMAIL_SCOPES = ["https://www.googleapis.com/auth/gmail.modify"]


def _b64url_decode(data: str) -> str:
    if not data:
        return ""
    padded = data + "=" * (-len(data) % 4)
    return base64.urlsafe_b64decode(padded.encode("ascii")).decode("utf-8", errors="replace")


def _extract_bodies(payload: dict[str, Any]) -> tuple[str, str]:
    """Recursively extract (plain_text, html_text) from a Gmail MIME payload."""
    mime_type = (payload.get("mimeType") or "").lower()
    body_data = (payload.get("body") or {}).get("data") or ""

    if mime_type == "text/plain" and body_data:
        return _b64url_decode(body_data), ""
    if mime_type == "text/html" and body_data:
        return "", _b64url_decode(body_data)

    plain_parts: list[str] = []
    html_parts: list[str] = []
    for part in payload.get("parts") or []:
        p_txt, p_html = _extract_bodies(part)
        if p_txt:
            plain_parts.append(p_txt)
        if p_html:
            html_parts.append(p_html)

    return "\n".join(plain_parts).strip(), "\n".join(html_parts).strip()


def _extract_attachments(payload: dict[str, Any]) -> list[dict[str, Any]]:
    """Recursively collect attachment metadata (including inline images) from MIME parts."""
    found: list[dict[str, Any]] = []

    def _walk(part: dict[str, Any]) -> None:
        filename = (part.get("filename") or "").strip()
        mime_type = (part.get("mimeType") or "").lower()
        body = part.get("body") or {}
        att_id = (body.get("attachmentId") or "").strip()
        size = int(body.get("size") or 0)
        if att_id and (filename or mime_type.startswith("image/") or mime_type == "application/pdf"):
            found.append(
                {
                    "attachment_id": att_id,
                    "filename": filename or f"inline.{mime_type.split('/')[-1] or 'bin'}",
                    "mime_type": mime_type or "application/octet-stream",
                    "size": size,
                }
            )
        for child in part.get("parts") or []:
            _walk(child)

    _walk(payload)
    return found


def _parse_address_list(header_val: str) -> list[str]:
    if not header_val:
        return []
    return [addr.strip().lower() for _, addr in getaddresses([header_val]) if addr.strip()]


_VIA_RE = re.compile(r"^(?P<name>.*?)\s+via\s+.+$", re.I)


def _real_author(headers: dict[str, str], from_name: str, from_email: str) -> tuple[str, str, str]:
    """(group address, writer's address, writer's name) behind a Google Group.

    X-Original-Sender is only believed when the group itself is the visible sender or the two agree:
    anybody can write that header into a mail they send directly.
    """
    list_id = re.search(r"<([^<>]+)>", headers.get("list-id", "") or "")
    if not list_id or not headers.get("x-google-group-id"):
        return "", "", ""
    posted = re.search(r"mailto:([^>?\s]+@[^>?\s]+)", headers.get("list-post", "") or "", re.I)
    group = (posted.group(1) if posted else "").strip().lower()
    as_list = from_email.replace("@", ".", 1)
    if not group and as_list == list_id.group(1).strip().lower():
        group = from_email
    if not group and "." in list_id.group(1):
        name, _, domain = list_id.group(1).strip().lower().partition(".")
        group = f"{name}@{domain}"
    # The group may post under another of its own addresses, so "Jane via Support" counts as well
    via = _VIA_RE.match(from_name)
    same_house = from_email.rsplit("@", 1)[-1] == group.rsplit("@", 1)[-1]
    if from_email != group and not (via and same_house):
        return group, "", ""  # the group passed it on unchanged
    _, writer = parseaddr(headers.get("x-original-sender", ""))
    writer = writer.strip().lower()
    if not writer or writer in (group, from_email):
        return group, "", ""
    name = (via.group("name") if via else "").strip(" '\"")
    return group, writer, name or writer.split("@")[0]


def parse_gmail_message(raw: dict[str, Any]) -> EmailMessage:
    """Convert a Gmail API message resource (format='full') to EmailMessage."""
    payload = raw.get("payload") or {}
    headers_list = payload.get("headers") or []
    headers: dict[str, str] = {}
    for h in headers_list:
        name = (h.get("name") or "").lower()
        val = h.get("value") or ""
        if name:
            headers[name] = val

    from_raw = headers.get("from", "")
    from_name, from_email = parseaddr(from_raw)
    _, reply_to_email = parseaddr(headers.get("reply-to", ""))
    via_group, author_email, author_name = _real_author(headers, from_name.strip(), from_email.strip().lower())

    body_text, body_html = _extract_bodies(payload)
    attachments = _extract_attachments(payload)

    internal_ms = raw.get("internalDate")
    if internal_ms:
        received_at = datetime.fromtimestamp(int(internal_ms) / 1000.0, tz=timezone.utc)
    else:
        received_at = datetime.now(timezone.utc)

    return EmailMessage(
        id=raw["id"],
        thread_id=raw.get("threadId", ""),
        rfc_message_id=headers.get("message-id", ""),
        references=headers.get("references", ""),
        from_raw=from_raw,
        from_email=from_email.strip().lower(),
        from_name=from_name.strip(),
        reply_to_email=reply_to_email.strip().lower(),
        via_group=via_group,
        author_email=author_email,
        author_name=author_name,
        to_emails=_parse_address_list(headers.get("to", "")),
        cc_emails=_parse_address_list(headers.get("cc", "")),
        subject=headers.get("subject", ""),
        snippet=raw.get("snippet", ""),
        body_text=body_text,
        body_html=body_html,
        headers=headers,
        labels=list(raw.get("labelIds") or []),
        attachments=attachments,
        received_at=received_at,
    )


def build_reply_mime_b64(
    original: EmailMessage,
    body_text: str,
    to_email: str,
    cc_emails: list[str] | None = None,
) -> str:
    """Build a properly threaded plain-text RFC 2822 reply encoded as base64url."""
    msg = StdEmailMessage()
    msg["To"] = to_email
    if cc_emails:
        deduped_cc = [e for e in dict.fromkeys(cc_emails) if e.lower() != to_email.lower()]
        if deduped_cc:
            msg["Cc"] = ", ".join(deduped_cc)

    subject = original.subject.strip()
    if subject.lower().startswith("re:"):
        msg["Subject"] = subject
    else:
        msg["Subject"] = f"Re: {subject}" if subject else "Re:"

    if original.rfc_message_id:
        msg["In-Reply-To"] = original.rfc_message_id
        refs = original.references.strip()
        if refs:
            if original.rfc_message_id not in refs:
                msg["References"] = f"{refs} {original.rfc_message_id}"
            else:
                msg["References"] = refs
        else:
            msg["References"] = original.rfc_message_id

    msg.set_content(body_text.strip() + "\n", subtype="plain", charset="utf-8")
    return base64.urlsafe_b64encode(msg.as_bytes()).decode("ascii")


class GmailProvider:
    """Async wrapper around the official Gmail REST API."""

    def __init__(self, token_path: Path, credentials_path: Path | None = None) -> None:
        self.token_path = Path(token_path)
        self.credentials_path = Path(credentials_path) if credentials_path else None
        self._creds: Credentials | None = None
        self._creds_mtime: int | None = None
        self._label_cache: dict[str, str] = {}  # lower(name) -> label_id

    def _load_credentials(self) -> Credentials:
        if not self.token_path.exists():
            raise MailAuthError(
                f"Gmail token file not found at {self.token_path}. "
                "Run `python scripts/auth_gmail.py` first."
            )
        mtime = self.token_path.stat().st_mtime_ns
        if self._creds is None or mtime != self._creds_mtime:
            # Reload on change: connecting Calendar rewrites token.json with more scopes, and a
            # stale in-memory copy must never be saved back over it on the next refresh.
            # No scopes argument: keep every scope the file grants (Gmail + Calendar + ...).
            self._creds = Credentials.from_authorized_user_file(str(self.token_path))
            self._creds_mtime = mtime

        if not self._creds.valid:
            if self._creds.expired and self._creds.refresh_token:
                try:
                    self._creds.refresh(Request())
                    self._save_credentials(self._creds)
                except RefreshError as exc:
                    raise MailAuthError(
                        f"Gmail OAuth refresh failed ({exc}). "
                        "Re-run scripts/auth_gmail.py and ensure OAuth app is Internal or In Production."
                    ) from exc
            else:
                raise MailAuthError(
                    "Gmail credentials are invalid and have no refresh token. Re-run scripts/auth_gmail.py."
                )
        return self._creds

    def _save_credentials(self, creds: Credentials) -> None:
        from emailbot.connections.google import write_token_atomic

        write_token_atomic(self.token_path, creds.to_json())
        self._creds_mtime = self.token_path.stat().st_mtime_ns

    def _service(self) -> Any:
        creds = self._load_credentials()
        return build("gmail", "v1", credentials=creds, cache_discovery=False)

    async def get_profile_email(self) -> str:
        def _run() -> str:
            profile = self._service().users().getProfile(userId="me").execute()
            return str(profile.get("emailAddress", "")).lower()

        return await asyncio.to_thread(_run)

    async def bootstrap_cursor(self) -> str:
        def _run() -> str:
            profile = self._service().users().getProfile(userId="me").execute()
            return str(profile["historyId"])

        return await asyncio.to_thread(_run)

    async def get_message(self, message_id: str) -> EmailMessage | None:
        """Fetch a single Gmail message by ID for Flutter message reader."""

        def _run() -> EmailMessage | None:
            svc = self._service()
            try:
                raw = (
                    svc.users()
                    .messages()
                    .get(userId="me", id=message_id, format="full")
                    .execute()
                )
                return parse_gmail_message(raw)
            except HttpError as exc:
                if exc.resp.status == 404:
                    return None
                raise

        return await asyncio.to_thread(_run)

    async def fetch_new_messages(
        self, cursor: str | None, lookback_minutes: int
    ) -> tuple[list[EmailMessage], str]:
        """Fetch newly arrived messages via history.list, falling back to recent inbox search."""

        def _run() -> tuple[list[EmailMessage], str]:
            svc = self._service()
            profile = svc.users().getProfile(userId="me").execute()
            latest_history_id = str(profile["historyId"])

            message_ids: list[str] = []
            use_fallback_query = cursor is None

            if cursor is not None:
                try:
                    page_token: str | None = None
                    while True:
                        req_kwargs: dict[str, Any] = {
                            "userId": "me",
                            "startHistoryId": cursor,
                            "historyTypes": ["messageAdded"],
                            "maxResults": 100,
                        }
                        if page_token:
                            req_kwargs["pageToken"] = page_token
                        resp = svc.users().history().list(**req_kwargs).execute()
                        if resp.get("historyId"):
                            latest_history_id = str(resp["historyId"])
                        for h in resp.get("history") or []:
                            for added in h.get("messagesAdded") or []:
                                msg_obj = added.get("message") or {}
                                mid = msg_obj.get("id")
                                if mid:
                                    message_ids.append(mid)
                        page_token = resp.get("nextPageToken")
                        if not page_token:
                            break
                except HttpError as exc:
                    if exc.resp.status == 404:
                        log.warning(
                            "gmail_history_cursor_expired",
                            cursor=cursor,
                            fallback_minutes=lookback_minutes,
                        )
                        use_fallback_query = True
                    else:
                        raise

            if use_fallback_query:
                epoch_cutoff = int(datetime.now(timezone.utc).timestamp()) - (lookback_minutes * 60)
                query = f"in:inbox after:{epoch_cutoff}"
                resp = (
                    svc.users()
                    .messages()
                    .list(userId="me", q=query, maxResults=50)
                    .execute()
                )
                for item in resp.get("messages") or []:
                    message_ids.append(item["id"])

            # Deduplicate while preserving chronological fetch order
            unique_ids = list(dict.fromkeys(message_ids))
            messages: list[EmailMessage] = []
            for mid in unique_ids:
                try:
                    raw = (
                        svc.users()
                        .messages()
                        .get(userId="me", id=mid, format="full")
                        .execute()
                    )
                    messages.append(parse_gmail_message(raw))
                except HttpError as exc:
                    if exc.resp.status == 404:
                        continue
                    raise

            messages.sort(key=lambda m: m.received_at)
            return messages, latest_history_id

        return await asyncio.to_thread(_run)

    def _refresh_label_cache_sync(self, svc: Any) -> None:
        resp = svc.users().labels().list(userId="me").execute()
        self._label_cache = {
            str(lbl["name"]).lower(): str(lbl["id"]) for lbl in (resp.get("labels") or [])
        }

    def _resolve_label_id_sync(self, svc: Any, name: str, create_if_missing: bool = True) -> str:
        # System labels (INBOX, UNREAD, STARRED, etc.) use their uppercase ID directly
        if name.upper() in {"INBOX", "UNREAD", "STARRED", "IMPORTANT", "TRASH", "SPAM"}:
            return name.upper()

        key = name.strip().lower()
        if not self._label_cache:
            self._refresh_label_cache_sync(svc)
        if key in self._label_cache:
            return self._label_cache[key]

        # Refresh once before creating to avoid duplicate race
        self._refresh_label_cache_sync(svc)
        if key in self._label_cache:
            return self._label_cache[key]

        if not create_if_missing:
            return ""

        created = (
            svc.users()
            .labels()
            .create(
                userId="me",
                body={
                    "name": name.strip(),
                    "labelListVisibility": "labelShow",
                    "messageListVisibility": "show",
                },
            )
            .execute()
        )
        label_id = str(created["id"])
        self._label_cache[key] = label_id
        log.info("gmail_label_created", name=name, label_id=label_id)
        return label_id

    async def apply_labels(
        self,
        message_id: str,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
    ) -> None:
        def _run() -> None:
            svc = self._service()
            add_ids = [
                self._resolve_label_id_sync(svc, name, create_if_missing=True)
                for name in (add_labels or [])
                if name.strip()
            ]
            rem_ids = [
                self._resolve_label_id_sync(svc, name, create_if_missing=False)
                for name in (remove_labels or [])
                if name.strip()
            ]
            add_ids = [x for x in add_ids if x]
            rem_ids = [x for x in rem_ids if x]
            if not add_ids and not rem_ids:
                return
            svc.users().messages().modify(
                userId="me",
                id=message_id,
                body={"addLabelIds": add_ids, "removeLabelIds": rem_ids},
            ).execute()

        await asyncio.to_thread(_run)

    async def mark_query_as_read(self, query: str, max_messages: int = 2000) -> int:
        """Batch-remove UNREAD from all Gmail messages matching query (up to 1000/call)."""

        def _run() -> int:
            svc = self._service()
            ids: list[str] = []
            page_token: str | None = None
            while len(ids) < max_messages:
                remaining = max_messages - len(ids)
                req_kwargs: dict[str, Any] = {
                    "userId": "me",
                    "q": query,
                    "maxResults": min(500, remaining),
                }
                if page_token:
                    req_kwargs["pageToken"] = page_token
                resp = svc.users().messages().list(**req_kwargs).execute()
                batch = [str(m["id"]) for m in (resp.get("messages") or []) if m.get("id")]
                if not batch:
                    break
                ids.extend(batch)
                page_token = resp.get("nextPageToken")
                if not page_token:
                    break

            unique_ids = list(dict.fromkeys(ids))
            if not unique_ids:
                return 0

            # Gmail batchModify supports up to 1,000 IDs per request
            for i in range(0, len(unique_ids), 1000):
                chunk = unique_ids[i : i + 1000]
                svc.users().messages().batchModify(
                    userId="me",
                    body={"ids": chunk, "removeLabelIds": ["UNREAD"]},
                ).execute()
            return len(unique_ids)

        return await asyncio.to_thread(_run)

    async def has_user_replied_after(
        self, thread_id: str, target_message_id: str, user_email: str
    ) -> bool:
        """Check whether the user already replied in the thread after target_message_id."""

        def _run() -> bool:
            svc = self._service()
            thread = (
                svc.users()
                .threads()
                .get(userId="me", id=thread_id, format="metadata", metadataHeaders=["From"])
                .execute()
            )
            msgs = thread.get("messages") or []
            seen_target = False
            user_lower = user_email.lower().strip()
            for m in msgs:
                mid = m.get("id")
                if mid == target_message_id:
                    seen_target = True
                    continue
                if not seen_target:
                    continue
                labels = {lbl.upper() for lbl in (m.get("labelIds") or [])}
                if "DRAFT" in labels:
                    continue
                if "SENT" in labels:
                    return True
                hdrs = (m.get("payload") or {}).get("headers") or []
                for h in hdrs:
                    if (h.get("name") or "").lower() == "from":
                        _, addr = parseaddr(h.get("value") or "")
                        if user_lower and addr.strip().lower() == user_lower:
                            return True
            return False

        return await asyncio.to_thread(_run)

    async def create_reply_draft(
        self,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str:
        raw_b64 = build_reply_mime_b64(original, body_text, to_email, cc_emails)

        def _run() -> str:
            svc = self._service()
            draft = (
                svc.users()
                .drafts()
                .create(
                    userId="me",
                    body={"message": {"raw": raw_b64, "threadId": original.thread_id}},
                )
                .execute()
            )
            return str(draft["id"])

        return await asyncio.to_thread(_run)

    async def update_reply_draft(
        self,
        draft_id: str,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str:
        raw_b64 = build_reply_mime_b64(original, body_text, to_email, cc_emails)

        def _run() -> str:
            svc = self._service()
            draft = (
                svc.users()
                .drafts()
                .update(
                    userId="me",
                    id=draft_id,
                    body={"message": {"raw": raw_b64, "threadId": original.thread_id}},
                )
                .execute()
            )
            return str(draft["id"])

        return await asyncio.to_thread(_run)

    async def send_draft(self, draft_id: str) -> str:
        def _run() -> str:
            svc = self._service()
            sent = svc.users().drafts().send(userId="me", body={"id": draft_id}).execute()
            return str(sent.get("id", ""))

        return await asyncio.to_thread(_run)

    async def delete_draft(self, draft_id: str) -> None:
        def _run() -> None:
            svc = self._service()
            try:
                svc.users().drafts().delete(userId="me", id=draft_id).execute()
            except HttpError as exc:
                if exc.resp.status != 404:
                    raise

        await asyncio.to_thread(_run)

    async def get_draft_text(self, draft_id: str) -> str | None:
        """The text of a draft as it is now, or None when it is gone."""

        def _run() -> str | None:
            try:
                raw = self._service().users().drafts().get(userId="me", id=draft_id, format="full").execute()
            except HttpError as exc:
                if exc.resp.status == 404:
                    return None
                raise
            return parse_gmail_message(raw["message"]).body_text

        return await asyncio.to_thread(_run)

    async def send_reply(
        self,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str:
        raw_b64 = build_reply_mime_b64(original, body_text, to_email, cc_emails)

        def _run() -> str:
            svc = self._service()
            sent = (
                svc.users()
                .messages()
                .send(
                    userId="me",
                    body={"raw": raw_b64, "threadId": original.thread_id},
                )
                .execute()
            )
            return str(sent.get("id", ""))

        return await asyncio.to_thread(_run)

    async def search_messages(
        self,
        query: str,
        max_results: int = 25,
    ) -> list[EmailMessage]:
        """Search entire Gmail mailbox using standard Gmail query syntax."""

        def _run() -> list[EmailMessage]:
            svc = self._service()
            resp = (
                svc.users()
                .messages()
                .list(userId="me", q=query.strip(), maxResults=max(1, min(max_results, 50)))
                .execute()
            )
            ids = [str(m["id"]) for m in (resp.get("messages") or []) if m.get("id")]
            out: list[EmailMessage] = []
            for mid in ids:
                try:
                    raw = (
                        svc.users()
                        .messages()
                        .get(
                            userId="me",
                            id=mid,
                            format="metadata",
                            metadataHeaders=["From", "To", "Subject", "Date"],
                        )
                        .execute()
                    )
                    out.append(parse_gmail_message(raw))
                except HttpError as exc:
                    if exc.resp.status == 404:
                        continue
                    raise
            return out

        return await asyncio.to_thread(_run)

    async def forward_message(
        self,
        original: EmailMessage,
        to_email: str,
        note: str = "",
    ) -> str:
        """Forward a message to a colleague with an optional top note."""
        fwd_subject = (
            original.subject
            if original.subject.lower().startswith("fwd:")
            else f"Fwd: {original.subject or '(no subject)'}"
        )
        orig_body = (original.body_text or original.snippet or "").strip()
        prefix = f"{note.strip()}\n\n" if note.strip() else ""
        full_body = (
            f"{prefix}"
            f"---------- Forwarded message ---------\n"
            f"From: {original.from_raw or original.from_email}\n"
            f"Date: {original.received_at.strftime('%Y-%m-%d %H:%M UTC')}\n"
            f"Subject: {original.subject}\n\n"
            f"{orig_body}"
        )

        msg = MIMEText(full_body, _subtype="plain", _charset="utf-8")
        msg["To"] = to_email.strip()
        msg["Subject"] = fwd_subject
        raw_b64 = base64.urlsafe_b64encode(msg.as_bytes()).decode("ascii")

        def _run() -> str:
            svc = self._service()
            sent = svc.users().messages().send(userId="me", body={"raw": raw_b64}).execute()
            return str(sent.get("id", ""))

        return await asyncio.to_thread(_run)

    async def get_thread_messages(self, thread_id: str) -> list[EmailMessage]:
        """Fetch all messages in a Gmail thread in chronological order."""

        def _run() -> list[EmailMessage]:
            svc = self._service()
            try:
                thread = svc.users().threads().get(userId="me", id=thread_id, format="full").execute()
            except HttpError as exc:
                if exc.resp.status == 404:
                    return []
                raise
            msgs = [parse_gmail_message(raw) for raw in (thread.get("messages") or [])]
            msgs.sort(key=lambda m: m.received_at)
            return msgs

        return await asyncio.to_thread(_run)

    async def get_attachment_bytes(self, message_id: str, attachment_id: str) -> bytes:
        """Download raw decoded bytes of a Gmail message attachment."""

        def _run() -> bytes:
            svc = self._service()
            try:
                resp = (
                    svc.users()
                    .messages()
                    .attachments()
                    .get(userId="me", messageId=message_id, id=attachment_id)
                    .execute()
                )
            except HttpError as exc:
                if exc.resp.status == 404:
                    return b""
                raise
            data = resp.get("data") or ""
            if not data:
                return b""
            padded = data + "=" * (-len(data) % 4)
            return base64.urlsafe_b64decode(padded.encode("ascii"))

        return await asyncio.to_thread(_run)

    async def fetch_sent_messages(self, max_results: int = 35) -> list[EmailMessage]:
        """Fetch recent Sent messages (full body) for Writing DNA voice learning."""
        limit = max(1, min(int(max_results), 50))

        def _run() -> list[EmailMessage]:
            svc = self._service()
            resp = (
                svc.users()
                .messages()
                .list(userId="me", q="in:sent -in:chats", maxResults=limit)
                .execute()
            )
            refs = resp.get("messages") or []
            out: list[EmailMessage] = []
            for ref in refs:
                mid = ref.get("id")
                if not mid:
                    continue
                try:
                    raw = svc.users().messages().get(userId="me", id=mid, format="full").execute()
                    out.append(parse_gmail_message(raw))
                except HttpError as exc:
                    if exc.resp.status == 404:
                        continue
                    raise
            return out

        return await asyncio.to_thread(_run)
