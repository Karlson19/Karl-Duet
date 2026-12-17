"""Who said what to whom in an email conversation, and whose turn it is.

Plain rules, no AI: the same thread always gives the same answer. This is what stops Jarvis from
answering a colleague's own reply to a client, and what notices a client nobody has answered.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Literal

from emailbot.mail.base import EmailMessage
from emailbot.security.sanitizer import sanitize_email_content

Role = Literal["me", "team", "client", "machine"]
State = Literal["yours", "client_waiting", "waiting", "handled", "team"]

MAX_TURN_CHARS = 1600


@dataclass(frozen=True)
class Turn:
    """One message by a person (or a system) in the conversation."""

    id: str
    role: Role
    name: str
    email: str
    at: datetime
    text: str
    to_me: bool = False
    only_me: bool = False
    names_me: bool = False
    to_clients: bool = False
    attachments: list[dict[str, Any]] = field(default_factory=list)


@dataclass
class Conversation:
    thread_id: str
    subject: str
    turns: list[Turn]
    state: State = "team"
    # The message that still waits for an answer, and since when
    open_turn: Turn | None = None
    waiting_since: datetime | None = None
    # The colleague who is dealing with it
    owner: str = ""
    client: str = ""
    group: str = ""
    people: list[str] = field(default_factory=list)

    @property
    def last(self) -> Turn | None:
        return next((t for t in reversed(self.turns) if t.role != "machine"), None)

    def turn(self, message_id: str) -> Turn | None:
        return next((t for t in self.turns if t.id == message_id), None)


class Reader:
    """Turns raw messages into a [Conversation] from the user's point of view."""

    def __init__(
        self,
        *,
        user_email: str,
        aliases: list[str],
        team_domains: list[str] | None = None,
        is_machine: Callable[[EmailMessage], bool] = lambda _m: False,
    ) -> None:
        self.me = user_email.strip().lower()
        own = self.me.split("@", 1)[1] if "@" in self.me else ""
        self.team_domains = {d.strip().lower().lstrip("@") for d in [own, *(team_domains or [])] if d.strip()}
        names = sorted({a.strip() for a in aliases if len(a.strip()) >= 3 and "@" not in a}, key=len, reverse=True)
        self._names = re.compile(rf"(?i)(?<![\w@.])@?(?:{'|'.join(map(re.escape, names))})\b(?!@|\.\w)") if names else None
        self._is_machine = is_machine

    def role_of(self, email: str) -> Role:
        email = email.strip().lower()
        if email == self.me:
            return "me"
        return "team" if email.rsplit("@", 1)[-1] in self.team_domains else "client"

    def read(self, messages: list[EmailMessage]) -> Conversation:
        seen: set[str] = set()
        real = []
        for m in sorted(messages, key=lambda m: m.received_at):
            # A mail to a group you are in comes back as a second copy
            key = m.rfc_message_id or m.id
            if key in seen or m.has_label("DRAFT") or m.has_label("SPAM") or m.has_label("TRASH"):
                continue
            seen.add(key)
            real.append(m)
        turns = [self._turn(m) for m in real]
        first = real[0] if real else None
        conv = Conversation(
            thread_id=first.thread_id if first else "", subject=clean_subject(first.subject) if first else "", turns=turns
        )
        conv.group = next((m.via_group for m in reversed(real) if m.via_group), "")
        conv.client = next((t.name for t in turns if t.role == "client"), "")
        conv.people = list(dict.fromkeys(t.name for t in turns if t.role in ("team", "client")))
        self._whose_turn(conv)
        return conv

    def _turn(self, m: EmailMessage) -> Turn:
        email = m.written_by
        role = "me" if m.has_label("SENT") else self.role_of(email)
        if role != "me" and self._is_machine(m):
            role = "machine"
        text = sanitize_email_content(m.body_text, m.body_html, m.snippet, max_chars=MAX_TURN_CHARS).text or m.snippet
        groups = {m.via_group, m.from_email if m.author_email else ""}
        to = [e for e in m.to_emails if e not in groups]
        everyone = [*to, *m.cc_emails]
        return Turn(
            id=m.id,
            role=role,
            name="You" if role == "me" else m.writer_name,
            email=email,
            at=m.received_at,
            text=text,
            to_me=self.me in to,
            only_me=to == [self.me],
            names_me=bool(role != "me" and self._names and self._names.search(without_signature(text))),
            to_clients=any(self.role_of(e) == "client" for e in everyone if e not in groups),
            attachments=list(m.attachments or []),
        )

    def is_for_me(self, conv: Conversation, turn: Turn) -> bool:
        """Was this written to the user, rather than past them?"""
        if turn.role in ("me", "machine"):
            return False
        if turn.names_me:
            return True
        before = [t for t in conv.turns[: conv.turns.index(turn)] if t.role != "machine"]
        if before and before[-1].role == "me":
            return True  # the reply to what the user wrote
        if turn.role == "team":
            # "Reply all" to a client also lists the user; that mail is for the client
            return turn.to_me and not turn.to_clients
        someone_has_it = any(t.role == "team" for t in before) and not any(t.role == "me" for t in before)
        return turn.to_me and not someone_has_it

    def answered_by(self, conv: Conversation, turn: Turn) -> Turn | None:
        """The later message that settled [turn] for the user, if there is one."""
        for later in conv.turns[conv.turns.index(turn) + 1 :]:
            if later.role == "me":
                return later
            if later.role == "team" and later.email != turn.email and not (turn.names_me or turn.only_me):
                return later
        return None

    def _whose_turn(self, conv: Conversation) -> None:
        people = [t for t in conv.turns if t.role != "machine"]
        if not people:
            return
        conv.owner = next((t.name for t in reversed(people) if t.role == "team"), "")
        mine = [t for t in people if self.is_for_me(conv, t) and self.answered_by(conv, t) is None]
        if mine:
            # Two mails in a row from the same person are one request: answer the newest, count from the first
            conv.state, conv.open_turn, conv.waiting_since = "yours", mine[-1], mine[0].at
            return
        last = people[-1]
        if last.role == "me":
            conv.state, conv.open_turn, conv.waiting_since = "waiting", last, last.at
        elif last.role == "client":
            since = last
            for t in reversed(people):
                if t.role != "client":
                    break
                since = t
            conv.state, conv.open_turn, conv.waiting_since = "client_waiting", last, since.at
        elif any(t.role == "client" for t in people) or last.to_clients:
            conv.state, conv.owner = "handled", last.name
        else:
            conv.state = "team"


def why_no_draft(reader: Reader, conv: Conversation, message_id: str) -> str:
    """Why this message must not get a reply written for it, in words for the log; '' when it may."""
    turn = conv.turn(message_id)
    if turn is None:
        return ""
    if turn.role in ("me", "machine"):
        return "not written by a person to you"
    if not reader.is_for_me(conv, turn):
        if turn.role == "team":
            return f"{turn.name} wrote this to {'a client' if turn.to_clients else 'the team'}, not to you"
        return "sent to the group, not to you"
    answer = reader.answered_by(conv, turn)
    if answer is not None:
        return f"{'you' if answer.role == 'me' else answer.name} already answered"
    return ""


_SIGNATURE_RE = re.compile(
    r"(?im)^(?:--\s*$|(?:best |kind |warm )?regards\b|sincerely\b|many thanks[,.]?\s*$|thanks(?: and regards)?[,.]?\s*$|cheers[,.]?\s*$|sent from my )"
)


def without_signature(text: str) -> str:
    """The text above "Regards,": names under it are who wrote it, not who it is for."""
    m = _SIGNATURE_RE.search(text)
    return text[: m.start()] if m and m.start() > 0 else text


def clean_subject(subject: str) -> str:
    return re.sub(r"(?i)^\s*(?:(?:re|fw|fwd)\s*:\s*|\[external\]\s*)+", "", subject or "").strip()


_ASKS_RE = re.compile(
    r"\?|\b(?:please|kindly|can you|could you|let me know|waiting (?:for|on)|advise|confirm|get back to)\b", re.I
)


def asks_something(text: str) -> bool:
    return bool(_ASKS_RE.search(without_signature(text)))


def transcript(conv: Conversation, *, limit: int = 8, chars: int = 900) -> str:
    """The conversation as the AI reads it: who is who, oldest first, newest in full."""
    who = {"me": "YOU (the user)", "team": "colleague", "client": "client or outside contact", "machine": "automatic message"}
    people = [t for t in conv.turns if t.role != "machine"] or conv.turns
    lines = []
    for i, t in enumerate(people[-limit:]):
        newest = i == len(people[-limit:]) - 1
        to = "to the user" if t.to_me else ("to a client" if t.role == "team" and t.to_clients else "to the group")
        text = t.text if newest else t.text[:chars]
        lines.append(f"[{t.at:%a %d %b %H:%M}] {t.name} ({who[t.role]}), {to}:\n{text.strip()}")
    return "\n\n".join(lines)


def how_long(minutes: float) -> str:
    m = max(0, int(minutes))
    if m < 60:
        return f"{m} min"
    if m < 60 * 24:
        h, rest = divmod(m, 60)
        return f"{h} h {rest} min" if rest and h < 6 else f"{h} h"
    days = round(m / 1440)
    return "1 day" if days == 1 else f"{days} days"
