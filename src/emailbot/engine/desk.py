"""The mail desk: keeps every conversation understood, so only real work reaches the user.

For each email by a person it reads the whole thread, decides by rule whose turn it is
(`conversations.py`), and asks the AI only for what rules cannot know: does this need an answer at all,
and what does it come down to. It writes replies with the full thread in view, takes a draft back when
somebody has answered, and speaks up when a client has been left waiting.
"""

from __future__ import annotations

import asyncio
import re
import uuid
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING, Any

from emailbot.db import PendingAction, utc_now
from emailbot.engine.conversations import (
    Conversation,
    Reader,
    Turn,
    asks_something,
    how_long,
    transcript,
    why_no_draft,
)
from emailbot.engine.prompts import build_conversation_prompts, build_conversation_reply_prompts
from emailbot.llm.models import DraftReplyResult, HumanTriageResult
from emailbot.llm.router import AllLLMProvidersExhaustedError
from emailbot.logging_setup import get_logger
from emailbot.mail.base import EmailMessage
from emailbot.mail.noc_classifier import _is_automated_sender, match_vip_sender
from emailbot.security.pii_redactor import redact_for_cloud_llm
from emailbot.security.prompt_guard import clean_generated_reply, resolve_safe_reply_recipient

if TYPE_CHECKING:
    from emailbot.engine.pipeline import EmailPipeline

log = get_logger(__name__)

KV_CAUGHT_UP = "conversations_caught_up"
ON_REQUEST = "on_request"  # rule_name of a draft the user asked for
MAX_CC = 12


def parse_iso(value: str) -> datetime | None:
    try:
        at = datetime.fromisoformat(value) if value else None
    except ValueError:
        return None
    return at.replace(tzinfo=timezone.utc) if at and at.tzinfo is None else at


def is_hidden(row: dict[str, Any], now: datetime) -> bool:
    """Marked done (until somebody writes again) or snoozed."""
    until = parse_iso(str(row.get("snoozed_until") or ""))
    return (bool(row["done_message_id"]) and row["done_message_id"] == row["last_message_id"]) or bool(until and until > now)


class MailDesk:
    def __init__(self, pipeline: EmailPipeline) -> None:
        self.p = pipeline

    def reader(self) -> Reader:
        s = self.p.settings
        domain = s.user_email.split("@", 1)[1].lower() if "@" in s.user_email else ""
        return Reader(
            user_email=s.user_email,
            aliases=s.alias_list(),
            team_domains=s.team_domains.split(","),
            is_machine=lambda m: match_vip_sender(m, self.p.rules) is None
            and _is_automated_sender(m, self.p.rules, domain)[0],
        )

    # --- Understanding ---------------------------------------------------------------------------------

    async def look(self, msg: EmailMessage, *, must_know: bool = False) -> Conversation:
        """The conversation [msg] belongs to. Without Gmail it is the one message, unless the caller [must_know]."""
        thread: list[EmailMessage] = []
        if msg.thread_id and not msg.id.startswith("sim_"):
            try:
                thread = await self.p.mail.get_thread_messages(msg.thread_id)
            except Exception as exc:
                if must_know:
                    raise
                log.warning("thread_fetch_failed", message_id=msg.id, error=type(exc).__name__)
        if all(m.id != msg.id for m in thread):
            thread = [*thread, msg]
        return self.reader().read(thread)

    def why_no_draft(self, conv: Conversation, message_id: str) -> str:
        return why_no_draft(self.reader(), conv, message_id)

    def _situation(self, conv: Conversation) -> str:
        """The facts the rules already settled, in words for the AI."""
        me = self.p.rules.persona.display_name
        last = conv.last
        if last is None:
            return "- Only automatic messages so far."
        facts = []
        kind = {"me": "the user", "team": "a colleague", "client": "a client or outside contact"}.get(last.role, "a system")
        facts.append(f"- The last message is from {last.name}, {kind}.")
        if last.role != "me":
            if self.reader().is_for_me(conv, last):
                facts.append(f"- It is written to {me} personally.")
            else:
                facts.append(f"- It is NOT written to {me} personally; {me} only sees it as a member of the group.")
        if conv.state == "client_waiting":
            facts.append(
                f"- {conv.owner} (colleague) has been answering this client." if conv.owner else "- Nobody on the team has answered yet."
            )
        elif conv.state == "handled":
            facts.append(f"- {conv.owner} (colleague) has already answered. It is being handled.")
        elif conv.state == "waiting":
            facts.append(f"- {me} wrote last and waits for the others.")
        return "\n".join(facts)

    async def understand(self, conv: Conversation, *, attachments: str = "") -> HumanTriageResult:
        """What the conversation comes down to. Raises AllLLMProvidersExhaustedError when no AI answers."""
        s, rules = self.p.settings, self.p.rules
        sys_p, usr_p = build_conversation_prompts(
            persona=rules.persona,
            human_rules=rules.human_rules,
            user_aliases=s.alias_list(),
            situation=self._situation(conv),
            conversation=redact_for_cloud_llm(transcript(conv)).text,
            subject=conv.subject,
            attachments=redact_for_cloud_llm(attachments).text if attachments else "",
        )
        res = await self.p.llm.generate_structured(
            system_prompt=sys_p, user_prompt=usr_p, response_model=HumanTriageResult, temperature=0.1
        )
        return res.data

    async def record(
        self, conv: Conversation, reading: HumanTriageResult | None = None, *, is_vip: bool | None = None
    ) -> dict[str, Any]:
        """Saves what is known. Without a [reading] the words of the last one stay, unless somebody wrote since."""
        last = conv.last
        if last is None or not conv.thread_id:
            return {}
        old = await self.p.db.get_conversation(conv.thread_id)
        moved = old is None or old["last_message_id"] != last.id
        asked = conv.open_turn or last
        if conv.state in ("handled",):
            needs = False
        elif conv.state == "waiting":
            needs = asks_something(last.text)
        elif reading is not None:
            needs = reading.needs_answer
        elif old is not None and not moved:
            needs = old["needs_answer"]
        else:
            needs = conv.state in ("yours", "client_waiting") and asks_something(asked.text)
        fields: dict[str, Any] = {
            "subject": conv.subject[:300],
            "state": conv.state,
            "needs_answer": int(needs),
            "owner": conv.owner,
            "client": conv.client,
            "via_group": conv.group,
            "people": conv.people[:12],
            "last_name": last.name,
            "last_role": last.role,
            "last_text": " ".join(last.text.split())[:400],
            "last_message_id": last.id,
            "last_at": last.at.astimezone(timezone.utc).isoformat(timespec="seconds"),
            "open_message_id": conv.open_turn.id if conv.open_turn else "",
            "waiting_since": conv.waiting_since.astimezone(timezone.utc).isoformat(timespec="seconds")
            if conv.waiting_since
            else "",
            "message_count": len(conv.turns),
        }
        if is_vip is not None:
            fields["is_vip"] = int(is_vip)
        if reading is not None:
            fields |= {
                "title": reading.title.strip().rstrip("."),
                "summary": reading.summary.strip(),
                "suggestion": reading.suggestion.strip(),
                "urgency": reading.urgency,
            }
        elif moved:
            fields |= {"title": "", "summary": "", "suggestion": "", "urgency": "watch" if needs else "fyi"}
        if moved and last.role != "me":
            fields["snoozed_until"] = ""  # somebody wrote again: it comes back
        await self.p.db.save_conversation(conv.thread_id, **fields)
        self.p.events.publish("conversation_changed", {"thread_id": conv.thread_id, "state": conv.state})
        return await self.p.db.get_conversation(conv.thread_id) or {}

    async def refresh(self, thread_id: str) -> None:
        """Reads a conversation again after something happened in it. Never raises."""
        if not thread_id or thread_id.startswith("sim_") or self.p.settings.dry_run:
            return
        try:
            thread = await self.p.mail.get_thread_messages(thread_id)
            if thread:
                conv = self.reader().read(thread)
                await self.record(conv)
                await self.settle(conv)
        except Exception as exc:
            log.warning("conversation_refresh_failed", thread_id=thread_id, error=type(exc).__name__)

    async def answered_meanwhile(self, action: PendingAction) -> str:
        """Who answered since [action] was written, or ''. Raises when Gmail cannot be asked."""
        if action.message_id.startswith("sim_"):
            return ""
        msg = await self.p.mail.get_message(action.message_id)
        if msg is None:
            return ""
        conv = await self.look(msg, must_know=True)
        turn = conv.turn(msg.id)
        answer = self.reader().answered_by(conv, turn) if turn else None
        return answer.name if answer else ""

    async def own_message(self, msg: EmailMessage) -> None:
        """The user wrote something themselves: the conversation moved on, and its drafts may be obsolete."""
        conv = await self.look(msg)
        if any(t.role in ("team", "client") for t in conv.turns) or any(
            e != self.p.settings.user_email.lower() for e in msg.to_emails
        ):
            await self.record(conv)
            await self.settle(conv)

    # --- Drafts ----------------------------------------------------------------------------------------

    async def drop_draft(self, action: PendingAction) -> None:
        """Deletes the Gmail draft, unless the user has changed it there: that is their writing now."""
        if not action.draft_id or self.p.settings.dry_run:
            return
        words = lambda t: re.sub(r"\s+", " ", t).strip()  # noqa: E731
        now = await self.p.mail.get_draft_text(action.draft_id)
        if now is not None and words(now) == words(action.draft_body):
            await self.p.mail.delete_draft(action.draft_id)

    async def settle(self, conv: Conversation) -> list[str]:
        """Takes back open drafts and promises in this conversation that nobody needs any more."""
        reader = self.reader()
        for owed in await self.p.db.list_open_commitments(limit=200):
            turn = conv.turn(str(owed["message_id"])) if owed["thread_id"] == conv.thread_id else None
            if turn and why_no_draft(reader, conv, turn.id):
                await self.p.db.resolve_commitment(str(owed["id"]), status="auto_replied")
        gone: list[str] = []
        for action in await self.p.db.list_open_pending_actions():
            if action.thread_id != conv.thread_id or action.status != "pending" or action.message_id.startswith("sim_"):
                continue
            turn = conv.turn(action.message_id)
            if turn is None:
                continue
            answer = reader.answered_by(conv, turn)
            if answer is None and (action.rule_name == ON_REQUEST or reader.is_for_me(conv, turn)):
                continue
            if not await self.p.db.transition_pending_action(
                action.id, from_statuses={"pending"}, to_status="cleaned_answered"
            ):
                continue
            try:
                await self.drop_draft(action)
            except Exception as exc:  # the queue is what matters; a leftover draft does no harm
                log.warning("draft_delete_failed", action_id=action.id, error=type(exc).__name__)
            who = "You" if answer and answer.role == "me" else (answer.name if answer else "")
            note = f"🧹 {who} answered, so I took the draft back." if who else "🧹 This was not for you to answer, so I took the draft back."
            await self.p.approvals.update_action_card(action, note)
            await self.p.db.record_audit("draft_taken_back", action.message_id, action.thread_id, {"id": action.id, "by": who})
            self.p.events.publish("action_updated", {"action_id": action.id, "status": "cleaned_answered"})
            gone.append(action.id)
        return gone

    def reply_targets(self, msg: EmailMessage) -> tuple[str, list[str]]:
        """Who a reply goes to, and who else sees it (the group and everybody already on the mail)."""
        me = self.p.settings.user_email.strip().lower()
        to = resolve_safe_reply_recipient(msg)
        if to == me:  # adding to the user's own last mail
            to = next((e for e in msg.to_emails if e != me), "")
        behind = msg.from_email if msg.author_email else ""  # the group's own address
        everyone = [msg.via_group or behind, *msg.to_emails, *msg.cc_emails]
        cc = [e for e in dict.fromkeys(x.strip().lower() for x in everyone if x) if e not in (me, to)]
        return to, cc[:MAX_CC]

    async def _facts(self, conv: Conversation, reading: HumanTriageResult | None) -> str:
        """What the user's own mailbox already knows about this question, outside this conversation."""
        question = " ".join([reading.title, *reading.key_points] if reading else [conv.subject])[:300]
        if not question.strip():
            return ""
        try:
            local_now = utc_now().astimezone(self.p.local_zone())
            lines, found = await asyncio.wait_for(self.p._recall_emails(question, [], local_now), timeout=8.0)
        except Exception as exc:
            log.debug("draft_facts_failed", error=type(exc).__name__)
            return ""
        return redact_for_cloud_llm("\n".join(lines)).text[:2600] if found else ""

    async def write(
        self,
        conv: Conversation,
        turn: Turn,
        *,
        reading: HumanTriageResult | None = None,
        notes: str = "",
        attachments: str = "",
        rule_instructions: str = "",
        tone: str = "",
    ) -> DraftReplyResult:
        audience = self.p._audience_for_email(turn.email)
        sys_p, usr_p = build_conversation_reply_prompts(
            persona=self.p.rules.persona,
            conversation=redact_for_cloud_llm(transcript(conv)).text,
            subject=conv.subject,
            reply_to=turn.name,
            audience={"boss": "their boss", "teammate": "a colleague"}.get(audience, "a client"),
            key_points=reading.key_points if reading else [],
            notes=notes,
            facts=await self._facts(conv, reading),
            rule_instructions=rule_instructions,
            tone=tone,
            writing_dna_prompt=await self.p.get_writing_dna_prompt(audience=audience),
            attachments=redact_for_cloud_llm(attachments).text if attachments else "",
        )
        res = await self.p.llm.generate_structured(
            system_prompt=sys_p, user_prompt=usr_p, response_model=DraftReplyResult, temperature=0.3
        )
        res.data.reply_text = clean_generated_reply(res.data.reply_text, self.p.rules.persona.forbidden_phrases)
        return res.data

    async def draft_for(self, thread_id: str, *, notes: str = "") -> tuple[PendingAction, str]:
        """"Start": writes the next reply in a conversation and puts it up for approval. Never sends."""
        row = await self.p.db.get_conversation(thread_id)
        if row is None:
            raise LookupError("I don't know this conversation.")
        msg = await self.p.mail.get_message(row["open_message_id"] or row["last_message_id"])
        if msg is None:
            raise LookupError("That email is no longer in your mailbox.")
        conv = await self.look(msg)
        turn = conv.open_turn or conv.last
        if turn is None:
            raise LookupError("There is nobody to answer here.")
        if turn.id != msg.id:
            msg = await self.p.mail.get_message(turn.id) or msg
        for open_one in await self.p.db.list_open_pending_actions():
            if open_one.thread_id == thread_id and open_one.message_id == msg.id and not notes:
                return open_one, ""
        attachments = await self.p._build_attachment_context(msg, conv, about=notes)
        reading = HumanTriageResult(
            title=row["title"], summary=row["summary"], key_points=[row["suggestion"]] if row["suggestion"] else []
        )
        written = await self.write(conv, turn, reading=reading, notes=notes, attachments=attachments)
        to, cc = self.reply_targets(msg)
        action = await self.p.create_draft_action(
            msg, body=written.reply_text, to_email=to, cc_emails=cc, rule_name=ON_REQUEST, summary=row["summary"] or msg.snippet
        )
        return action, written.missing

    # --- Clients nobody has answered --------------------------------------------------------------------

    async def check_waiting_clients(self, now: datetime | None = None) -> int:
        limit = self.p.settings.client_wait_alert_minutes
        ts = now or utc_now()
        if not limit or await self.p.is_watch_quiet(now=ts) or await self.p.is_paused(now=ts):
            return 0
        told = 0
        since = (ts - timedelta(hours=24)).isoformat(timespec="seconds")
        for row in await self.p.db.list_conversations(states=("client_waiting",), since=since):
            start = parse_iso(row["waiting_since"])
            if (
                not row["needs_answer"]
                or start is None
                or not timedelta(minutes=limit) <= ts - start <= timedelta(hours=12)
                or row["alerted_message_id"] == row["open_message_id"]
                or is_hidden(row, ts)
            ):
                continue
            # Somebody may have answered a second ago
            msg = await self.p.mail.get_message(row["open_message_id"])
            if msg is None:
                continue
            conv = await self.look(msg)
            row = await self.record(conv) or row
            if row["state"] != "client_waiting" or not row["needs_answer"]:
                continue
            await self.p.db.save_conversation(row["thread_id"], alerted_message_id=row["open_message_id"])
            waited = how_long((ts - start).total_seconds() / 60)
            await self.p.approvals.notify_noc_alert(
                tier="act_now" if row["urgency"] == "act_now" else "watch",
                rule_name="client_waiting",
                sender=row["last_name"],
                subject=row["subject"],
                snippet=f"Waiting {waited}. Nobody on the team has answered. {row['summary']}".strip(),
            )
            self.p.events.publish(
                "client_waiting", {"thread_id": row["thread_id"], "subject": row["subject"], "name": row["last_name"], "waited": waited}
            )
            told += 1
        return told

    # --- First start ------------------------------------------------------------------------------------

    async def catch_up(self, *, days: int = 10, limit: int = 60) -> int:
        """Reads the conversations from before this feature existed, once."""
        if await self.p.db.get_kv(KV_CAUGHT_UP):
            return 0
        since = (utc_now() - timedelta(days=days)).isoformat(timespec="seconds")
        rows = await self.p.db.search_processed(start=utc_now() - timedelta(days=days), categories=("human", "vip"), limit=400)
        newest: dict[str, str] = {}
        for r in rows:
            if r.get("thread_id") and not str(r["message_id"]).startswith("sim_"):
                newest.setdefault(str(r["thread_id"]), str(r["message_id"]))
        try:
            for m in await self.p.mail.search_messages(f"in:sent newer_than:{days}d", 40):
                newest.setdefault(m.thread_id, m.id)
        except Exception as exc:
            log.warning("catch_up_sent_failed", error=type(exc).__name__)
        done = 0
        for mid in list(newest.values())[:limit]:
            try:
                msg = await self.p.mail.get_message(mid)
                if msg is None:
                    continue
                conv = await self.look(msg)
                if conv.last is None or conv.last.at.isoformat() < since:
                    continue
                reading = None
                if conv.state in ("yours", "client_waiting"):
                    try:
                        reading = await self.understand(conv)
                    except AllLLMProvidersExhaustedError:
                        pass
                vip = any(match_vip_sender(m, self.p.rules) for m in [msg])
                await self.record(conv, reading, is_vip=vip)
                await self.settle(conv)
                done += 1
            except Exception as exc:
                log.warning("catch_up_failed", error=type(exc).__name__)
        await self.p.db.set_kv(KV_CAUGHT_UP, utc_now().isoformat(timespec="seconds"))
        log.info("conversations_caught_up", count=done)
        return done

    # --- For the assistant ------------------------------------------------------------------------------

    async def for_chat(self, question: str) -> list[str]:
        """Who is dealing with what, as context lines for a question."""
        now = utc_now()
        since = (now - timedelta(days=7)).isoformat(timespec="seconds")
        rows = await self._sorted_rows(now, since=since, limit=200)
        groups = {k: [r for r in rows if r["section"] == k] for k in ("yours", "clients", "waiting")}

        def line(r: dict[str, Any]) -> str:
            since_then = parse_iso(r["waiting_since"])
            waited = f", waiting {how_long((now - since_then).total_seconds() / 60)}" if since_then else ""
            owner = f", {r['owner']} (colleague) is on it" if r["owner"] and r["state"] in ("handled", "client_waiting") else ""
            about = r["summary"] or r["last_text"][:160]
            return f"  - \"{r['subject'][:70]}\" from {r['client'] or r['last_name']}{waited}{owner}: {about}"

        out = []
        for key, title in (
            ("yours", "Mail written to the user that still needs their answer"),
            ("clients", "Clients nobody on the team has answered yet (sent to the group, not to the user personally)"),
            ("waiting", "The user asked and waits for an answer"),
        ):
            if groups[key]:
                out.append(f"{title} ({len(groups[key])}):")
                out += [line(r) for r in groups[key][:6]]
        if not groups["yours"]:
            out.append("No mail is waiting for the user's own answer.")
        words = {w for w in re.findall(r"[a-z0-9]{4,}", question.lower())} - {"mail", "email", "client", "handling", "reply"}
        handled = [
            r
            for r in rows
            if r["state"] == "handled" and any(w in f"{r['subject']} {' '.join(r['people'])} {r['summary']}".lower() for w in words)
        ]
        if handled:
            out.append("Conversations a colleague is handling that may fit the question:")
            out += [line(r) for r in handled[:4]]
        return out

    # --- For the app ------------------------------------------------------------------------------------

    async def listing(self, view: str, *, search: str = "", limit: int = 60) -> dict[str, Any]:
        """Conversations for one tab of the Mail screen, with counts for all of them."""
        now = utc_now()
        since = (now - timedelta(days=14)).isoformat(timespec="seconds")
        rows = await self._sorted_rows(now, since="" if search else since, search=search, limit=400)
        counts = {k: sum(1 for r in rows if r["section"] == k) for k in ("yours", "clients", "waiting")}
        if not search and view != "all":
            rows = [r for r in rows if r["section"] == view]
            if view in ("yours", "clients"):
                rows.sort(key=lambda r: ({"act_now": 0, "watch": 1}.get(r["urgency"], 2), r["waiting_since"]))
        return {"items": rows[:limit], "counts": counts}

    async def _sorted_rows(self, now: datetime, **which: Any) -> list[dict[str, Any]]:
        """Conversations with their open draft and the list each belongs to."""
        rows = await self.p.db.list_conversations(**which)
        drafts = {a.thread_id: a.id for a in await self.p.db.list_open_pending_actions()}
        for r in rows:
            r["draft_id"] = drafts.get(r["thread_id"], "")
            r["section"] = self._section(r, now)
        return rows

    @staticmethod
    def _section(row: dict[str, Any], now: datetime) -> str:
        if is_hidden(row, now):
            return "done"
        if row["state"] == "yours" and (row["needs_answer"] or row["draft_id"]):
            return "yours"
        if row["state"] == "client_waiting" and row["needs_answer"]:
            return "clients"
        if row["state"] == "waiting" and row["needs_answer"]:
            return "waiting"
        return "done"

    async def detail(self, thread_id: str) -> dict[str, Any]:
        """One conversation to read: every message, who wrote it to whom, and the open draft."""
        raw = await self.p.mail.get_thread_messages(thread_id)
        if not raw:
            raise LookupError("This conversation is no longer in your mailbox.")
        conv = self.reader().read(raw)
        row = await self.record(conv)
        by_id = {m.id: m for m in raw}
        draft = next((a for a in await self.p.db.list_open_pending_actions() if a.thread_id == thread_id), None)
        target = by_id.get((conv.open_turn or conv.last).id) if conv.last else None
        to, cc = self.reply_targets(target) if target else ("", [])
        return {
            "conversation": row | {"draft_id": draft.id if draft else ""},
            "messages": [
                {
                    "id": t.id,
                    "name": t.name,
                    "email": t.email,
                    "role": t.role,
                    "at": t.at.isoformat(timespec="seconds"),
                    "text": t.text,
                    "to_me": t.to_me or t.names_me,
                    "to_clients": t.to_clients,
                    "attachments": [a.get("filename") or "attachment" for a in by_id[t.id].attachments],
                }
                for t in conv.turns
            ],
            "reply": {"message_id": target.id if target else "", "to": to, "cc": cc},
        }
