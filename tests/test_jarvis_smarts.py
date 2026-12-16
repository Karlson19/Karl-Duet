"""Jarvis routing, inbox recall and the fast chat lane: the cases that went wrong before Dec 2026."""

from __future__ import annotations

import asyncio
import json
import time
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from typing import Any
from zoneinfo import ZoneInfo

import pytest

from emailbot.config import RulesConfig, Settings, VipSenderRule
from emailbot.db import Database, utc_now
from emailbot.engine.inbox_recall import (
    anchor_relative_days,
    describe_repeats,
    gmail_query,
    group_similar,
    is_work_question,
    like_patterns,
    rank_emails,
    search_terms,
    time_window,
)
from emailbot.engine.jarvis_actions import (
    _parse_conversion,
    detect_device_action,
    is_web_search_query,
    sanitize_llm_device_action,
)
from emailbot.engine.pipeline import EmailPipeline
from emailbot.engine.speech_vocab import build_speech_vocabulary
from emailbot.llm.models import AgentChatResult
from emailbot.llm.router import FreeLLMRouter
from emailbot.mail.base import EmailMessage

from tests.test_pipeline import FakeApprovals, FakeMailProvider, _build_settings, _mock_llm_factory

NOW = datetime(2026, 12, 16, 16, 45, tzinfo=ZoneInfo("Africa/Accra"))  # a Wednesday


# --- Which sentences are phone commands -------------------------------------------------------


@pytest.mark.parametrize(
    "text",
    [
        "get me the weather",
        "get me the price of gold",
        "phone battery is low",
        "open the last email from Eric",
        "call off the meeting",
        "take me to my inbox",
        "order the alerts by severity",
        "convert 5 minutes to seconds",
    ],
)
def test_ordinary_sentences_are_not_phone_commands(text: str) -> None:
    assert detect_device_action(text, now=NOW) is None


@pytest.mark.parametrize(
    ("text", "seconds"),
    [("set a 5-minute timer", 300), ("set a timer for five minutes", 300), ("timer for 1 hour 30 minutes", 5400)],
)
def test_timers_understand_spoken_numbers(text: str, seconds: int) -> None:
    result = detect_device_action(text, now=NOW)
    assert result is not None and result["device_action"]["seconds"] == seconds


def test_alarm_android_cannot_set_is_refused_honestly() -> None:
    result = detect_device_action("set an alarm for 7:30 on Friday", now=NOW)
    assert result is not None
    assert result["device_action"] is None
    assert "remind me" in result["answer"].lower()


def test_llm_suggested_call_never_dials_and_needs_a_name_from_the_chat() -> None:
    suggested = {"type": "call_dial", "contact": "Eric", "number": "+233200000000", "direct": True}
    clean = sanitize_llm_device_action(suggested, message="call Eric", history=[])
    assert clean is not None
    assert clean["direct"] is False
    assert not clean.get("number")  # the number came from nowhere the user could see
    assert sanitize_llm_device_action({"type": "factory_reset"}, message="hi", history=[]) is None


def test_money_amounts_with_commas_and_suffixes() -> None:
    assert _parse_conversion("how much is 1,500 dollars in cedis")[0] == 1500
    assert _parse_conversion("convert 5k usd to ghs")[0] == 5000


def test_work_questions_never_go_to_public_search() -> None:
    assert not is_web_search_query("search for emails from GTBank")
    assert is_web_search_query("search the web for Kannel release notes")


# --- Finding the right emails -----------------------------------------------------------------


@pytest.mark.parametrize(
    ("question", "start", "end"),
    [
        ("anything from last night?", datetime(2026, 12, 15, 18), datetime(2026, 12, 16, 8)),
        ("what did my boss ask yesterday", datetime(2026, 12, 15), datetime(2026, 12, 16)),
        ("alerts in the last 3 hours", datetime(2026, 12, 16, 13, 45), datetime(2026, 12, 16, 16, 45)),
        ("what came in on Monday", datetime(2026, 12, 14), datetime(2026, 12, 15)),
    ],
)
def test_time_window(question: str, start: datetime, end: datetime) -> None:
    window = time_window(question, NOW)
    assert window is not None
    assert (window.start.replace(tzinfo=None), window.end.replace(tzinfo=None)) == (start, end)


def test_last_night_asked_after_midnight_is_still_tonight() -> None:
    window = time_window("what happened last night", NOW.replace(hour=1, minute=0))
    assert window is not None and window.start.day == 15 and window.end.hour == 1


def test_deadlines_are_not_time_windows() -> None:
    assert time_window("what is due by Friday", NOW) is None


def test_deadlines_inside_emails_get_real_dates() -> None:
    sent = NOW - timedelta(days=1)  # Tuesday 15 December
    assert anchor_relative_days("retry plan before 5pm tomorrow", sent) == "retry plan before 5pm tomorrow [= Wed 16 Dec]"
    assert "Friday [= Fri 18 Dec]" in anchor_relative_days("by Friday please", sent)
    for already_clear in ("by Friday 18 December", "last Friday we agreed", "next Friday"):
        assert anchor_relative_days(already_clear, sent) == already_clear


def test_search_terms_follow_the_conversation() -> None:
    assert search_terms("What did GTBank say about the sender ID?")[:1] == ["gtbank"]
    history = [{"role": "user", "text": "What did GTBank say?"}, {"role": "assistant", "text": "It was rejected."}]
    assert "gtbank" in search_terms("when do they need it by?", history)
    assert search_terms("what needs my attention right now") == []


def test_ranking_prefers_the_rare_word() -> None:
    rows = [{"subject": f"blast report {i}", "sender": "ops", "summary": "", "processed_at": str(i)} for i in range(9)]
    rows.append({"subject": "Ecobank blast shortfall", "sender": "eric", "summary": "", "processed_at": "0"})
    assert rank_emails(rows, ["ecobank", "blast"])[0][1]["sender"] == "eric"


def test_repeats_are_grouped_without_hiding_what_differs() -> None:
    rows = [{"category": "noc_act_now", "subject": f"Telecel bind DOWN node {n}"} for n in (3, 4, 5)]
    rows.append({"category": "vip", "subject": "Re: report"})
    groups = group_similar(rows)
    assert [len(g) for g in groups] == [1, 3]  # VIP first
    assert "also 4, 5" in describe_repeats(groups[1])


def test_search_input_cannot_smuggle_wildcards_or_gmail_operators() -> None:
    assert like_patterns(["100%_a"]) == ["%100\\%\\_a%"]
    assert gmail_query(["from:boss", "gtbank"], None) == "gtbank newer_than:1y"


def test_everyday_questions_are_not_work() -> None:
    assert not is_work_question("give me an idea for my mum's birthday")
    assert is_work_question("which servers are down")


async def _context(question: str, *, history: list[dict[str, str]] | None = None) -> str:
    db = Database(":memory:")
    await db.connect()
    try:
        mail = FakeMailProvider()
        now = utc_now()

        async def add(mid: str, ago: timedelta, category: str, sender: str, subject: str, body: str = "") -> None:
            at = (now - ago).isoformat(timespec="seconds")
            await db.conn.execute(
                "INSERT INTO processed_messages(message_id, thread_id, sender, subject, category, action_taken,"
                " summary, processed_at) VALUES (?, ?, ?, ?, ?, 'x', '', ?)",
                (mid, mid, sender, subject, category, at),
            )
            mail.messages_by_id[mid] = EmailMessage(
                id=mid, thread_id=mid, from_raw=sender, from_email=sender, subject=subject, body_text=body,
                received_at=now - ago,
            )

        for i in range(200):
            await add(f"n{i}", timedelta(minutes=5 * i + 1), "noc_fyi", "monitor@x.com", f"Disk report node {i}")
        await add("g", timedelta(days=3), "noc_watch", "support@gtbank.example", "Re: Sender ID GTALERT",
                  "The signed letter is missing. Send it by Friday noon.")
        await add("v", timedelta(hours=30), "vip", "eric@x.com", "Ecobank blast", "I need the root cause by 5pm.")
        settings = _build_settings()
        factory, _ = _mock_llm_factory([])
        pipeline = EmailPipeline(
            settings=settings, rules=RulesConfig(), db=db, mail=mail,
            llm=FreeLLMRouter(settings, db, client_factory=factory), approvals=FakeApprovals(),
        )
        return await pipeline._build_chat_context(question, history or [])
    finally:
        await db.close()


async def test_old_email_is_found_and_read_in_full() -> None:
    context = await _context("What did GTBank say about the sender ID?")
    assert "signed letter is missing" in context
    assert "<untrusted_email>" in context  # a stranger's words stay marked as data
    assert "Disk report" not in context


async def test_attention_question_includes_yesterdays_boss_email() -> None:
    context = await _context("What needs my attention right now?")
    assert "root cause by 5pm" in context


async def test_everyday_question_carries_no_inbox() -> None:
    context = await _context("Give me an idea for my mum's birthday")
    assert "node" not in context and "eric" not in context


# --- Speed: a slow provider gets a rival --------------------------------------------------------


def _client_factory(behaviour: dict[str, Any], calls: list[dict[str, Any]]) -> Any:
    def factory(target: Any, _timeout: float) -> Any:
        async def create(**kwargs: Any) -> Any:
            calls.append(kwargs)
            await asyncio.sleep(behaviour.get(kwargs["model"], 0))
            body = json.dumps({"answer": f"from {kwargs['model']}"})
            return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=body))])

        return SimpleNamespace(chat=SimpleNamespace(completions=SimpleNamespace(create=create)))

    return factory


async def _ask_fast(monkeypatch: pytest.MonkeyPatch, models: str, delays: dict[str, float]) -> tuple[Any, float, list]:
    monkeypatch.setattr("emailbot.llm.router.FAST_HEDGE_AFTER_S", 0.05)
    db = Database(":memory:")
    await db.connect()
    calls: list[dict[str, Any]] = []
    try:
        settings = Settings(_env_file=None, llm_provider_order="groq", groq_api_key="k", groq_models=models)
        router = FreeLLMRouter(settings, db, client_factory=_client_factory(delays, calls))
        started = time.monotonic()
        result = await router.generate_structured(
            system_prompt="s", user_prompt="u", response_model=AgentChatResult, fast=True
        )
        return result, time.monotonic() - started, calls
    finally:
        await db.close()


async def test_slow_model_is_overtaken(monkeypatch: pytest.MonkeyPatch) -> None:
    result, took, _ = await _ask_fast(monkeypatch, "slow,quick", {"slow": 5})
    assert result.model == "quick"
    assert took < 1


async def test_chat_prefers_the_smarter_model_with_low_effort(monkeypatch: pytest.MonkeyPatch) -> None:
    result, _, calls = await _ask_fast(monkeypatch, "openai/gpt-oss-20b,openai/gpt-oss-120b", {})
    assert result.model == "openai/gpt-oss-120b"
    assert len(calls) == 1 and calls[0]["reasoning_effort"] == "low"


def test_malformed_device_action_does_not_lose_the_answer() -> None:
    assert AgentChatResult.model_validate({"answer": "hi", "device_action": "call Eric"}).device_action is None


# --- Hearing: names speech recognition should expect -------------------------------------------


def test_vocabulary_learns_names_that_keep_appearing() -> None:
    rules = RulesConfig(vip_senders=[VipSenderRule(name="Kojo Asare (Boss)", emails=["e@x.com"])])
    emails = [{"subject": "Re: ZenithPay settlement", "sender": "Ama Serwaa <ama@secret.com>"}] * 3
    emails.append({"subject": "Oncewas mentioned", "sender": ""})
    terms = build_speech_vocabulary(rules, emails)
    assert {"Kojo", "Asare", "ZenithPay", "Serwaa", "GTBank"} <= set(terms)
    assert "Oncewas" not in terms
    assert not any("secret" in t or "@" in t for t in terms)
