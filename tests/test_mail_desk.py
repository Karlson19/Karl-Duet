"""Whose turn is it, and what may Jarvis do about it? All names and companies here are made up."""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import pytest

from emailbot.config import load_rules
from emailbot.db import Database
from emailbot.engine.conversations import Reader, asks_something, how_long, transcript, why_no_draft
from emailbot.engine.desk import ON_REQUEST
from emailbot.engine.pipeline import EmailPipeline
from emailbot.llm.router import AllLLMProvidersExhaustedError, FreeLLMRouter
from emailbot.mail.base import EmailMessage
from emailbot.mail.gmail import parse_gmail_message
from tests.test_pipeline import FakeApprovals, FakeMailProvider, _build_settings, _mock_llm_factory

ME = "alex@company.example.com"
GROUP = "support@company.example.com"
T0 = datetime(2026, 12, 14, 9, 0, tzinfo=timezone.utc)


def mail(
    id: str,
    sender: str,
    *,
    to: list[str] | None = None,
    cc: list[str] | None = None,
    body: str = "Please can you check the delivery of our messages?",
    minutes: int = 0,
    group: bool = False,
    labels: list[str] | None = None,
    thread: str = "t1",
) -> EmailMessage:
    name = sender.split("@")[0].title()
    return EmailMessage(
        id=id,
        thread_id=thread,
        from_name=f"'{name}' via Support" if group else name,
        from_email=GROUP if group else sender,
        author_email=sender if group else "",
        author_name=name if group else "",
        via_group=GROUP if group else "",
        to_emails=[GROUP] if to is None else to,
        cc_emails=cc or [],
        subject="Re: Delivery",
        body_text=body,
        received_at=T0 + timedelta(minutes=minutes),
        labels=labels or ["INBOX"],
    )


def reader() -> Reader:
    return Reader(user_email=ME, aliases=["Alex", "Lex", "alex"])


def verdict(*thread: EmailMessage) -> str:
    """Why the newest message gets no draft; '' when it gets one."""
    r = reader()
    return why_no_draft(r, r.read(list(thread)), thread[-1].id)


CLIENT = "ama@bank.example"
KOFI = "kofi@company.example.com"


# --- Who wrote it ---------------------------------------------------------------------------------------


def _raw(headers: dict[str, str]) -> dict[str, Any]:
    return {"id": "m", "threadId": "t", "payload": {"headers": [{"name": k, "value": v} for k, v in headers.items()]}}


def test_the_real_writer_behind_a_google_group_is_found() -> None:
    m = parse_gmail_message(
        _raw(
            {
                "From": "'Ama Mensah' via Support <support@company.example.com>",
                "To": GROUP,
                "X-Original-Sender": CLIENT,
                "X-Google-Group-Id": "123",
                "List-ID": "<support.company.example.com>",
                "List-Post": "<https://groups.google.com/x>, <mailto:support@company.example.com>",
            }
        )
    )
    assert (m.written_by, m.writer_name, m.via_group) == (CLIENT, "Ama Mensah", GROUP)
    assert m.from_email == GROUP  # the rules still see what the header says


def test_a_forged_original_sender_is_ignored() -> None:
    plain = parse_gmail_message(_raw({"From": "x@evil.example", "X-Original-Sender": "boss@company.example.com"}))
    assert plain.written_by == "x@evil.example"
    listed = parse_gmail_message(
        _raw(
            {
                "From": "x@evil.example",
                "X-Original-Sender": "boss@company.example.com",
                "X-Google-Group-Id": "1",
                "List-ID": "<support.company.example.com>",
            }
        )
    )
    assert listed.written_by == "x@evil.example"


# --- Whose turn it is ---------------------------------------------------------------------------------


def test_a_colleagues_reply_to_a_client_is_never_drafted_for() -> None:
    thread = [mail("c", CLIENT, group=True), mail("k", KOFI, to=[CLIENT], cc=[GROUP], minutes=10, body="Hi Ama, it is fixed. Can you confirm?")]
    assert "Kofi wrote this to a client" in verdict(*thread)
    conv = reader().read(thread)
    assert (conv.state, conv.owner, conv.client) == ("handled", "Kofi", "Ama")


def test_a_colleagues_reply_all_with_me_on_it_is_still_for_the_client() -> None:
    assert "to a client" in verdict(mail("c", CLIENT, to=[ME, GROUP]), mail("k", KOFI, to=[CLIENT, ME], cc=[GROUP], minutes=5))


def test_client_mail_to_the_group_is_watched_not_drafted() -> None:
    thread = [mail("c", CLIENT, group=True)]
    assert "sent to the group" in verdict(*thread)
    assert reader().read(thread).state == "client_waiting"


@pytest.mark.parametrize(
    "thread",
    [
        [mail("a", KOFI, to=[ME], body="Can you send me the logs?")],
        [mail("a", CLIENT, to=[ME])],
        [mail("a", KOFI, body="@Alex please check the binds")],
        [mail("a", CLIENT, group=True), mail("b", KOFI, body="Lex, can you look at this one?", minutes=3)],
        [mail("a", ME, to=[CLIENT], labels=["SENT"]), mail("b", CLIENT, group=True, minutes=9)],
    ],
    ids=["colleague to me", "client to me", "named in the group", "colleague asks me", "answer to my own mail"],
)
def test_mail_written_to_me_gets_a_draft(thread: list[EmailMessage]) -> None:
    assert verdict(*thread) == ""
    assert reader().read(thread).state == "yours"


def test_my_name_in_a_signature_or_address_is_not_a_request() -> None:
    assert verdict(mail("a", KOFI, body="The report is out.\n\nRegards,\nKarl Owusu")) != ""
    assert verdict(mail("a", KOFI, body="Write to alex@company.example.com or lex.o@x.example next time")) != ""


def test_answered_means_answered() -> None:
    ask = mail("a", CLIENT, to=[ME, GROUP])
    r = reader()
    mine = r.read([ask, mail("b", ME, to=[CLIENT], labels=["SENT"], minutes=5)])
    assert why_no_draft(r, mine, "a") == "you already answered"
    assert mine.state == "waiting"
    theirs = r.read([ask, mail("b", KOFI, to=[CLIENT], minutes=5)])
    assert why_no_draft(r, theirs, "a") == "Kofi already answered"
    # Asked by name: a colleague's "me too" does not answer for me
    named = r.read([mail("a", CLIENT, body="Alex, what happened?"), mail("b", KOFI, to=[CLIENT], minutes=5)])
    assert why_no_draft(r, named, "a") == ""


def test_the_second_copy_through_the_group_is_not_a_second_message() -> None:
    a, b = mail("a", ME, to=[GROUP], labels=["SENT"]), mail("b", ME, group=True, minutes=0)
    a.rfc_message_id = b.rfc_message_id = "<same@x>"
    assert len(reader().read([a, b]).turns) == 1


def test_small_words() -> None:
    assert asks_something("Can you check?") and asks_something("Kindly confirm receipt")
    assert not asks_something("Well noted, thank you.\n\nRegards,\nPlease consider the environment")
    assert [how_long(m) for m in (5, 60, 135, 600, 1500, 4000)] == ["5 min", "1 h", "2 h 15 min", "10 h", "1 day", "3 days"]
    text = transcript(reader().read([mail("a", CLIENT, group=True), mail("b", KOFI, to=[CLIENT], minutes=5)]))
    assert "Ama (client or outside contact), to the group" in text and "Kofi (colleague), to a client" in text


# --- What the pipeline does with it -------------------------------------------------------------------


def reading(**over: Any) -> str:
    return json.dumps(
        {
            "needs_answer": True,
            "should_respond": True,
            "title": "Check Ama's delayed messages",
            "summary": "Ama says messages are delayed.",
            "suggestion": "Reply with the delivery status.",
            "urgency": "watch",
            "matched_rule": None,
            "key_points": ["delivery status"],
        }
        | over
    )


REPLY = json.dumps({"reply_text": "Hi Ama, I am checking this now.", "missing": "The cause of the delay", "confidence": 0.8})


class Desk:
    def __init__(self, answers: list[str]) -> None:
        self.settings = _build_settings()
        self.db = Database(":memory:")
        self.mail = FakeMailProvider()
        self.approvals = FakeApprovals()
        factory, self.calls = _mock_llm_factory(answers)
        self.pipeline = EmailPipeline(
            settings=self.settings,
            rules=load_rules(Path("config/rules.example.yaml")),
            db=self.db,
            mail=self.mail,
            llm=FreeLLMRouter(self.settings, self.db, client_factory=factory),
            approvals=self.approvals,
        )

    async def __aenter__(self) -> Desk:
        await self.db.connect()
        return self

    async def __aexit__(self, *_: Any) -> None:
        await self.db.close()

    async def arrives(self, m: EmailMessage) -> str:
        self.mail.messages_by_id[m.id] = m
        return await self.pipeline.process_message(m)


@pytest.mark.asyncio
async def test_a_whole_client_conversation_handled_by_a_colleague() -> None:
    async with Desk([reading(), reading(needs_answer=False)]) as d:
        assert await d.arrives(mail("c", CLIENT, group=True)) == "human_triaged_no_reply"
        row = await d.db.get_conversation("t1")
        assert (row["state"], row["needs_answer"], row["title"]) == ("client_waiting", True, "Check Ama's delayed messages")
        assert await d.arrives(mail("k", KOFI, to=[CLIENT], cc=[GROUP], minutes=10)) == "human_triaged_no_reply"
        row = await d.db.get_conversation("t1")
        assert (row["state"], row["owner"], row["needs_answer"]) == ("handled", "Kofi", False)
        assert d.mail.drafts == {} and d.approvals.approval_cards == []
        assert await d.db.list_open_commitments() == []


@pytest.mark.asyncio
async def test_mail_to_me_is_drafted_to_the_person_and_says_what_is_missing() -> None:
    async with Desk([reading(), REPLY]) as d:
        m = mail("a", CLIENT, group=True, body="Alex, why are our messages delayed?", cc=["yaw@bank.example"])
        assert await d.arrives(m) == "human_draft_created"
        action, _, notes = d.approvals.approval_cards[0]
        assert action.recipient == CLIENT and action.cc == f"{GROUP}, yaw@bank.example"
        assert notes == "Only you know: The cause of the delay"
        assert d.mail.sent_drafts == []


@pytest.mark.asyncio
async def test_a_draft_is_taken_back_when_a_colleague_answers_but_never_the_users_own_words() -> None:
    for edited in (False, True):
        async with Desk([reading(), REPLY, reading(needs_answer=False)]) as d:
            assert await d.arrives(mail("a", CLIENT, to=[ME, GROUP])) == "human_draft_created"
            action = d.approvals.approval_cards[0][0]
            if edited:
                d.mail.drafts[action.draft_id]["body"] = "My own text"
            await d.arrives(mail("k", KOFI, to=[CLIENT], cc=[GROUP], minutes=8))
            assert (await d.db.get_pending_action(action.id)).status == "cleaned_answered"
            assert d.approvals.updated_cards[-1][1] == "🧹 Kofi answered, so I took the draft back."
            assert (action.draft_id in d.mail.deleted_drafts) is not edited


@pytest.mark.asyncio
async def test_my_own_answer_settles_the_conversation() -> None:
    async with Desk([reading(), REPLY]) as d:
        await d.arrives(mail("a", KOFI, to=[ME], body="Alex please send the numbers today?"))
        assert len(await d.db.list_open_commitments()) == 1
        await d.arrives(mail("b", ME, to=[KOFI], labels=["SENT"], minutes=4, body="Here they are."))
        row = await d.db.get_conversation("t1")
        assert (row["state"], row["needs_answer"]) == ("waiting", False)
        assert await d.db.list_open_pending_actions() == [] and await d.db.list_open_commitments() == []


@pytest.mark.asyncio
async def test_a_client_left_waiting_is_said_once_and_only_when_nobody_answered() -> None:
    async with Desk([reading(), reading(needs_answer=False)]) as d:
        await d.arrives(mail("c", CLIENT, group=True))
        desk = d.pipeline.desk
        assert await desk.check_waiting_clients(now=T0 + timedelta(minutes=30)) == 0
        assert await desk.check_waiting_clients(now=T0 + timedelta(minutes=75)) == 1
        assert "Waiting 1 h 15 min" in d.approvals.noc_alerts[-1]["snippet"]
        assert await desk.check_waiting_clients(now=T0 + timedelta(minutes=90)) == 0

    async with Desk([reading()]) as d:
        await d.arrives(mail("c", CLIENT, group=True))
        # Answered in the mailbox a moment ago, not processed yet
        d.mail.messages_by_id["k"] = mail("k", KOFI, to=[CLIENT], minutes=70)
        assert await d.pipeline.desk.check_waiting_clients(now=T0 + timedelta(minutes=75)) == 0
        assert d.approvals.noc_alerts == []


@pytest.mark.asyncio
async def test_start_writes_a_reply_for_group_mail_on_request() -> None:
    async with Desk([reading(), REPLY]) as d:
        await d.arrives(mail("c", CLIENT, group=True))
        action, missing = await d.pipeline.desk.draft_for("t1")
        assert (action.recipient, action.cc, action.rule_name) == (CLIENT, GROUP, ON_REQUEST)
        assert missing == "The cause of the delay" and d.mail.sent_drafts == []
        again, _ = await d.pipeline.desk.draft_for("t1")
        assert again.id == action.id  # pressing twice does not write twice
        # It was asked for, so it stays although the mail went to the group
        await d.pipeline.desk.refresh("t1")
        assert (await d.db.get_pending_action(action.id)).status == "pending"


@pytest.mark.asyncio
async def test_without_any_ai_the_conversation_still_shows() -> None:
    async with Desk([]) as d:
        async def nobody(**_: Any) -> Any:
            raise AllLLMProvidersExhaustedError("all down")

        d.pipeline.llm.generate_structured = nobody  # type: ignore[method-assign]
        assert await d.arrives(mail("c", CLIENT, group=True)) == "human_llm_failed"
        row = await d.db.get_conversation("t1")
        assert (row["state"], row["needs_answer"]) == ("client_waiting", True)


@pytest.mark.asyncio
async def test_the_mail_screen_sorts_and_hides() -> None:
    async with Desk([reading(), reading(summary="Kofi wants the logs."), REPLY]) as d:
        await d.arrives(mail("c", CLIENT, group=True, thread="t1"))
        await d.arrives(mail("k", KOFI, to=[ME], thread="t2"))
        desk = d.pipeline.desk
        now = datetime.now(timezone.utc)
        for t in ("t1", "t2"):
            await d.db.save_conversation(t, last_at=now.isoformat(), waiting_since=now.isoformat())
        assert (await desk.listing("yours"))["counts"] == {"yours": 1, "clients": 1, "waiting": 0}
        assert [r["thread_id"] for r in (await desk.listing("clients"))["items"]] == ["t1"]
        await d.db.save_conversation("t1", done_message_id="c")
        assert (await desk.listing("clients"))["items"] == []
        assert [r["thread_id"] for r in (await desk.listing("all", search="ama"))["items"]] == ["t1"]
        seen = await desk.detail("t1")
        assert seen["messages"][0]["name"] == "Ama" and seen["reply"] == {"message_id": "c", "to": CLIENT, "cc": [GROUP]}
        assert "No mail is waiting" not in "\n".join(await desk.for_chat("who is handling the bank?"))
        # Mail to me that needs no answer once broke every question to Jarvis
        await d.db.save_conversation("t2", needs_answer=False)
        assert "Kofi" in "\n".join(await desk.for_chat("open the chat with Ama"))


@pytest.mark.asyncio
async def test_direct_replies_keep_everybody_on_the_mail() -> None:
    async with Desk([]) as d:
        d.mail.messages_by_id["c"] = mail("c", CLIENT, group=True, cc=["yaw@bank.example"])
        out = await d.pipeline.send_or_draft_direct_reply("c", body_text="Done", mode="draft")
        assert (out["to"], out["cc"]) == (CLIENT, [GROUP, "yaw@bank.example"])
        only = await d.pipeline.send_or_draft_direct_reply("c", body_text="Done", mode="draft", cc=[])
        assert only["cc"] == []


@pytest.mark.asyncio
async def test_catch_up_runs_once() -> None:
    async with Desk([reading()]) as d:
        now = datetime.now(timezone.utc)
        m = mail("c", CLIENT, group=True)
        m.received_at = now - timedelta(hours=3)
        d.mail.messages_by_id["c"] = m
        await d.db.mark_processed("c", "t1", GROUP, "Delivery", "human", "", "human_triaged_no_reply")
        assert await d.pipeline.desk.catch_up() == 1
        assert (await d.db.get_conversation("t1"))["title"] == "Check Ama's delayed messages"
        assert await d.pipeline.desk.catch_up() == 0


# --- Today --------------------------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_today_puts_the_users_own_things_first_and_words_one_sentence() -> None:
    line = json.dumps({"line": "Kofi needs the logs before the bank can be answered."})
    async with Desk([reading(), reading(title="Send Kofi the logs", summary="Kofi wants the logs."), REPLY, line]) as d:
        now = datetime.now(timezone.utc)
        await d.arrives(mail("c", CLIENT, group=True, thread="t1"))
        await d.arrives(mail("k", KOFI, to=[ME], thread="t2"))
        stamp = (now - timedelta(minutes=125)).isoformat()
        for t in ("t1", "t2"):
            await d.db.save_conversation(t, last_at=stamp, waiting_since=stamp)
        await d.pipeline.add_personal_task("Call the supplier", remind_at=(now - timedelta(minutes=5)).isoformat())
        today = d.pipeline.today
        d.pipeline.rules.persona.display_name = "Alex"
        brief = await today.brief()
        assert [(i["kind"], i["title"], i["action"]) for i in brief["items"]] == [
            ("reply", "Send Kofi the logs", "review"),
            ("task", "Call the supplier", "done"),
            ("client", "Check Ama's delayed messages", "draft"),
        ]
        assert brief["line"] == "Kofi needs the logs before the bank can be answered."
        assert brief["items"][0]["meta"] == "Kofi, waiting 2 h 5 min"
        assert brief["greeting"].endswith(", Alex") and "isn't connected" in brief["notes"][0]
        assert (await today.brief())["line"] == brief["line"]  # worded once

        for item in brief["items"]:
            await today.done(item["id"])
        empty = await today.brief()
        assert (empty["items"], empty["line"]) == ([], "Nothing needs you right now.")
        await today.done("mail:t2", undo=True)
        await today.snooze("mail:t1", 3)
        await today.done("mail:t1", undo=True)
        assert [i["id"] for i in (await today.brief(words=False))["items"]] == ["mail:t2"]
        assert (await today.brief(words=False))["line"] == "1 email needs your answer."


@pytest.mark.asyncio
async def test_a_hidden_conversation_comes_back_when_somebody_writes() -> None:
    async with Desk([reading(), reading(), reading()]) as d:
        now = datetime.now(timezone.utc)
        first, second = mail("c", CLIENT, group=True), mail("c2", CLIENT, group=True)
        first.received_at, second.received_at = now - timedelta(hours=2), now - timedelta(minutes=2)
        await d.arrives(first)
        await d.pipeline.today.done("mail:t1")
        await d.pipeline.today.snooze("mail:t1", 24)
        assert (await d.pipeline.today.brief(words=False))["items"] == []
        await d.arrives(second)
        assert [i["id"] for i in (await d.pipeline.today.brief(words=False))["items"]] == ["mail:t1"]


@pytest.mark.asyncio
async def test_server_alerts_are_one_item() -> None:
    async with Desk([]) as d:
        for host in ("gw-1", "gw-2"):
            await d.db.mark_processed(
                f"m{host}", "x", "noc@x", f"[CRITICAL] {host} - ServiceMonitor Alert", "noc_act_now", "", "noc", summary="CPU"
            )
        item = (await d.pipeline.today.brief(words=False))["items"][0]
        assert item["title"] == "Check 2 server alerts" and item["urgent"] is True
        await d.pipeline.today.done(item["id"])
        assert (await d.pipeline.today.brief(words=False))["items"] == []


@pytest.mark.asyncio
async def test_talk_between_people_in_the_room_is_left_alone() -> None:
    talk = [{"role": "user", "content": "What failed last night?"}, {"role": "assistant", "content": "Two binds dropped."}]
    async with Desk(['{"for_me": false}']) as d:
        got = await d.pipeline.chat_with_agent("did you lock the car", history=talk, overheard=True)
        assert (got["answer"], got["for_me"]) == ("", False)
        assert len(d.calls) == 1  # nothing was looked up or answered

        # With no AI to ask it stays quiet too: better to be called again than to butt in
        async def nobody(**_: Any) -> Any:
            raise AllLLMProvidersExhaustedError("all busy")

        d.pipeline.llm.generate_structured = nobody
        got = await d.pipeline.chat_with_agent("did you lock the car", history=talk, overheard=True)
        assert (got["answer"], got["for_me"]) == ("", False)
