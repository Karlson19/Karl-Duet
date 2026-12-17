"""Mail provider protocol and normalized EmailMessage model."""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Protocol, runtime_checkable

from pydantic import BaseModel, Field


class MailAuthError(Exception):
    """Raised when mail OAuth refresh or authentication fails permanently."""


class EmailMessage(BaseModel):
    """Normalized incoming email message independent of mail provider."""

    id: str
    thread_id: str
    rfc_message_id: str = ""
    references: str = ""
    from_raw: str = ""
    from_email: str = ""
    from_name: str = ""
    reply_to_email: str = ""
    # A Google Group can put its own address in From ("Jane via Support <support@...>"). These say who
    # really wrote it, and through which group. `from_email` stays what the header says: rules match on it.
    via_group: str = ""
    author_email: str = ""
    author_name: str = ""
    to_emails: list[str] = Field(default_factory=list)
    cc_emails: list[str] = Field(default_factory=list)
    subject: str = ""
    snippet: str = ""
    body_text: str = ""
    body_html: str = ""
    headers: dict[str, str] = Field(default_factory=dict)
    labels: list[str] = Field(default_factory=list)
    attachments: list[dict[str, Any]] = Field(default_factory=list)
    received_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))

    def header(self, name: str) -> str:
        return self.headers.get(name.lower(), "")

    @property
    def written_by(self) -> str:
        return (self.author_email or self.from_email).strip().lower()

    @property
    def writer_name(self) -> str:
        return (self.author_name or self.from_name or self.written_by.split("@")[0]).strip()

    def has_label(self, label: str) -> bool:
        target = label.upper()
        return any(lbl.upper() == target for lbl in self.labels)


@runtime_checkable
class MailProvider(Protocol):
    """Pluggable mail backend interface (Gmail now; IMAP / Outlook Graph later)."""

    async def get_profile_email(self) -> str: ...

    async def bootstrap_cursor(self) -> str: ...

    async def fetch_new_messages(
        self, cursor: str | None, lookback_minutes: int
    ) -> tuple[list[EmailMessage], str]: ...

    async def get_message(self, message_id: str) -> EmailMessage | None: ...

    async def apply_labels(
        self,
        message_id: str,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
    ) -> None: ...

    async def mark_query_as_read(self, query: str, max_messages: int = 2000) -> int: ...

    async def has_user_replied_after(
        self, thread_id: str, target_message_id: str, user_email: str
    ) -> bool: ...

    async def create_reply_draft(
        self,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str: ...

    async def update_reply_draft(
        self,
        draft_id: str,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str: ...

    async def send_draft(self, draft_id: str) -> str: ...

    async def delete_draft(self, draft_id: str) -> None: ...

    async def get_draft_text(self, draft_id: str) -> str | None: ...

    async def send_reply(
        self,
        original: EmailMessage,
        body_text: str,
        to_email: str,
        cc_emails: list[str] | None = None,
    ) -> str: ...

    async def search_messages(
        self,
        query: str,
        max_results: int = 25,
    ) -> list[EmailMessage]: ...

    async def forward_message(
        self,
        original: EmailMessage,
        to_email: str,
        note: str = "",
    ) -> str: ...

    async def get_thread_messages(self, thread_id: str) -> list[EmailMessage]: ...

    async def get_attachment_bytes(
        self, message_id: str, attachment_id: str
    ) -> bytes: ...

    async def fetch_sent_messages(
        self, max_results: int = 35
    ) -> list[EmailMessage]: ...
