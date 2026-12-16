"""Regression tests for the Dec 2026 review fixes: send races, duplicate polls, edit fallback,
reply/forward addressing, Telegram alert escaping, and failed-email retries."""

from __future__ import annotations

import asyncio
import base64
import email
import json
import uuid
from datetime import timedelta
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import AsyncMock

import pytest
from telegram.error import BadRequest

from emailbot.approvals.base import CompositeApprovalChannel
from emailbot.approvals.telegram import TelegramApprovalChannel, html_to_plain
from emailbot.config import RulesConfig, Settings, VipSenderRule
from emailbot.db import Database, PendingAction, utc_now
from emailbot.engine.pipeline import EmailPipeline, RevisionUnavailableError
from emailbot.llm.router import AllLLMProvidersExhaustedError, FreeLLMRouter
from emailbot.mail.base import EmailMessage
from emailbot.mail.gmail import GmailProvider
from emailbot.main import KV_RETRY_QUEUE, MAX_MESSAGE_ATTEMPTS, EmailBotRunner

from tests.test_pipeline import (
    FakeApprovals,
    FakeMailProvider,
    _build_settings,
    _mock_llm_factory,
)

BOSS = "boss@company.example.com"


class SlowMail(FakeMailProvider):
    """Gmail calls take real network time, so awaits yield to other tasks (exposes races)."""

    async def send_draft(self, draft_id: str) -> str:
        await asyncio.sleep(0.02)
        return await super().send_draft(draft_id)

    async def create_reply_draft(self, *args: Any, **kwargs: Any) -> str:
        await asyncio.sleep(0.02)
        return await super().create_reply_draft(*args, **kwargs)


class DownRouter(FreeLLMRouter):
    async def generate_structured(self, **kwargs: Any):
        raise AllLLMProvidersExhaustedError("all down")


def _pipeline(db: Database, mail: FakeMailProvider, *, llm: FreeLLMRouter | None = None,
              rules: RulesConfig | None = None) -> tuple[EmailPipeline, FakeApprovals]:
    settings = _build_settings(vip_enabled=True)
    approvals = FakeApprovals()
    if llm is None:
        factory, _ = _mock_llm_factory([])
        llm = FreeLLMRouter(settings, db, client_factory=factory)
    p = EmailPipeline(settings=settings, rules=rules or RulesConfig(), db=db, mail=mail,
                      llm=llm, approvals=approvals)
    return p, approvals


async def _due_vip_ack(db: Database, *, kind: str = "vip_delayed_ack") -> PendingAction:
    now = utc_now()
    action = PendingAction(
        id=uuid.uuid4().hex[:10], kind=kind, message_id="m1", thread_id="t1", recipient=BOSS, cc="",
        subject="Re: Daily SMSC Report", draft_id="draft_9", draft_body="Noted, checking now.",
        original_summary="check counts", rule_name="boss", status="pending",
        send_after=(now - timedelta(seconds=1)).isoformat(timespec="seconds"),
        expires_at=(now + timedelta(hours=2)).isoformat(timespec="seconds"),
        telegram_chat_id=None, telegram_message_id=None, rfc_message_id="<a@b>", references="",
        vip_email=BOSS, created_at=now.isoformat(timespec="seconds"),
        updated_at=now.isoformat(timespec="seconds"),
    )
    await db.create_pending_action(action)
    return action


@pytest.fixture
async def db():
    database = Database(":memory:")
    await database.connect()
    yield database
    await database.close()


# --- 1. Send races --------------------------------------------------------------------------


async def test_send_now_racing_the_delayed_ack_ticker_sends_exactly_once(db: Database) -> None:
    mail = SlowMail()
    p, approvals = _pipeline(db, mail)
    action = await _due_vip_ack(db)

    await asyncio.gather(p.execute_due_delayed_acks(), p.approve_and_send(action.id))

    assert mail.sent_drafts == ["draft_9"]
    final = await db.get_pending_action(action.id)
    assert final is not None and final.status == "sent"
    assert not any("failed" in banner for _, banner in approvals.updated_cards)
    assert len(await db.list_open_followups()) == 1


async def test_double_tap_send_sends_once(db: Database) -> None:
    mail = SlowMail()
    p, _ = _pipeline(db, mail)
    action = await _due_vip_ack(db, kind="approval_draft")

    notes = await asyncio.gather(p.approve_and_send(action.id), p.approve_and_send(action.id))

    assert mail.sent_drafts == ["draft_9"]
    assert sorted(notes)[0].startswith("Already") or "Already" in " ".join(notes)


async def test_cancel_racing_ticker_never_reports_cancelled_after_sending(db: Database) -> None:
    mail = SlowMail()
    p, _ = _pipeline(db, mail)
    action = await _due_vip_ack(db)

    await asyncio.gather(p.execute_due_delayed_acks(), p.cancel_or_keep_draft(action.id))

    final = await db.get_pending_action(action.id)
    assert final is not None
    # Whichever side won, the stored status must match what actually happened.
    assert (final.status == "sent") == (mail.sent_drafts == ["draft_9"])
    assert final.status in {"sent", "cancelled"}


async def test_send_interrupted_by_restart_is_flagged_on_startup(db: Database) -> None:
    p, approvals = _pipeline(db, FakeMailProvider())
    action = await _due_vip_ack(db)
    assert await db.transition_pending_action(action.id, from_statuses={"pending"}, to_status="sending")

    assert await p.recover_interrupted_sends() == 1

    final = await db.get_pending_action(action.id)
    assert final is not None and final.status == "failed"
    assert "restarted mid-send" in approvals.updated_cards[0][1]


async def test_failed_send_releases_claim_for_retry(db: Database) -> None:
    class BrokenMail(FakeMailProvider):
        async def send_draft(self, draft_id: str) -> str:
            raise RuntimeError("gmail 500")

    p, _ = _pipeline(db, BrokenMail())
    action = await _due_vip_ack(db, kind="approval_draft")
    with pytest.raises(RuntimeError):
        await p.approve_and_send(action.id)
    final = await db.get_pending_action(action.id)
    assert final is not None and final.status == "pending"


# --- 2. Overlapping polls ------------------------------------------------------------------


async def test_same_email_processed_concurrently_is_handled_once(db: Database) -> None:
    mail = SlowMail()
    ack = json.dumps({
        "intent": "task_assignment", "confidence": 0.95, "safe_to_auto_ack": True,
        "injection_detected": False, "summary": "check counts", "suggested_ack": "Noted, on it.",
    })
    settings = _build_settings(vip_enabled=True)
    factory, calls = _mock_llm_factory([ack, ack])
    rules = RulesConfig(vip_senders=[VipSenderRule(name="boss", emails=[BOSS])])
    p, approvals = _pipeline(db, mail, llm=FreeLLMRouter(settings, db, client_factory=factory), rules=rules)
    msg = EmailMessage(id="m2", thread_id="t2", rfc_message_id="<c@d>", from_email=BOSS,
                       from_raw=f"Boss <{BOSS}>", to_emails=[settings.user_email],
                       subject="Daily report", body_text="Alex please check the counts.")

    outcomes = await asyncio.gather(p.process_message(msg), p.process_message(msg))

    assert "already_processed" in outcomes
    assert len(mail.drafts) == 1
    assert len(await db.list_open_pending_actions()) == 1
    assert len(approvals.delayed_cards) == 1
    assert len(calls) == 1


# --- 3. Edit fallback, reply recipient, forward ----------------------------------------------


async def test_edit_instruction_is_never_used_as_draft_when_llm_down(db: Database) -> None:
    mail = FakeMailProvider()
    settings = _build_settings()
    p, _ = _pipeline(db, mail, llm=DownRouter(settings, db))
    action = await _due_vip_ack(db, kind="approval_draft")
    ok, _ = await p.begin_edit(action.id)
    assert ok

    with pytest.raises(RevisionUnavailableError):
        await p.apply_edit_instruction(action.id, "make it shorter and mention Friday")

    after = await db.get_pending_action(action.id)
    assert after is not None
    assert after.draft_body == "Noted, checking now."
    assert after.status == "editing"
    assert mail.drafts == {}

    # raw: still works with every LLM down
    updated = await p.apply_edit_instruction(action.id, "raw: On it, update by Friday.")
    assert updated is not None and updated.draft_body == "On it, update by Friday."


async def test_direct_reply_goes_to_full_sender_address(db: Database) -> None:
    mail = FakeMailProvider()
    p, _ = _pipeline(db, mail)
    mail.messages_by_id["m9"] = EmailMessage(
        id="m9", thread_id="t9", from_email="teammate@company.example.com", subject="Counts low",
    )
    res = await p.send_or_draft_direct_reply("m9", body_text="Checking now.", mode="draft")
    assert res["to"] == "teammate@company.example.com"
    assert next(iter(mail.drafts.values()))["to"] == "teammate@company.example.com"


async def test_gmail_forward_builds_valid_message(tmp_path: Path) -> None:
    captured: dict[str, Any] = {}

    def send(userId: str, body: dict[str, Any]) -> Any:
        captured.update(body)
        return SimpleNamespace(execute=lambda: {"id": "fwd_1"})

    service = SimpleNamespace(users=lambda: SimpleNamespace(messages=lambda: SimpleNamespace(send=send)))
    gmail = GmailProvider(tmp_path / "token.json")
    gmail._service = lambda: service  # type: ignore[method-assign]
    original = EmailMessage(id="m1", thread_id="t1", from_raw="Eric <eric@x.com>",
                            subject="SMSC down", body_text="Node 2 is down.")

    sent_id = await gmail.forward_message(original, to_email="teammate@x.com", note="FYI, can you look?")

    assert sent_id == "fwd_1"
    parsed = email.message_from_bytes(base64.urlsafe_b64decode(captured["raw"]))
    assert parsed["To"] == "teammate@x.com"
    assert parsed["Subject"] == "Fwd: SMSC down"
    body = parsed.get_payload(decode=True).decode()
    assert "FYI, can you look?" in body and "Node 2 is down." in body


# --- 4. Alert escaping & Telegram plain-text fallback ----------------------------------------


async def test_vip_outage_alert_escapes_email_text(db: Database) -> None:
    settings = _build_settings(vip_enabled=True)
    rules = RulesConfig(vip_senders=[VipSenderRule(name="boss", emails=[BOSS])])
    p, approvals = _pipeline(db, FakeMailProvider(), llm=DownRouter(settings, db), rules=rules)
    msg = EmailMessage(id="m3", thread_id="t3", from_name="Eric <Boss>", from_email=BOSS,
                       to_emails=[settings.user_email], subject="Re: <urgent> R&D counts",
                       snippet=f"On Mon, Eric <{BOSS}> wrote: check now")

    assert await p.process_message(msg) == "vip_llm_failed_alerted"

    alert = approvals.system_alerts[0]
    assert "&lt;urgent&gt; R&amp;D" in alert
    assert f"&lt;{BOSS}&gt;" in alert
    assert "<urgent>" not in alert


async def test_telegram_resends_as_plain_text_when_html_rejected(db: Database) -> None:
    settings = Settings(_env_file=None, telegram_bot_token="123:fake",  # type: ignore[call-arg]
                        telegram_allowed_chat_id=555000)
    tg = TelegramApprovalChannel(settings, db)
    send = AsyncMock(side_effect=[BadRequest("Can't parse entities: unsupported start tag"), None])
    tg._app = SimpleNamespace(bot=SimpleNamespace(send_message=send))  # type: ignore[assignment]

    await tg.notify_system_alert("🚨 <b>VIP</b> from Eric <eric@x.com> &amp; team")

    assert send.await_count == 2
    retry_kwargs = send.await_args_list[1].kwargs
    assert "parse_mode" not in retry_kwargs
    assert retry_kwargs["text"] == "🚨 VIP from Eric <eric@x.com> & team"


def test_html_to_plain_keeps_angle_bracket_addresses() -> None:
    assert html_to_plain("<b>From:</b> A &lt;a@b.com&gt; <code>x</code>") == "From: A <a@b.com> x"


# --- 5. Failed-email retries & channel isolation ---------------------------------------------


class QueueMail(FakeMailProvider):
    def __init__(self, batches: list[list[EmailMessage]]) -> None:
        super().__init__()
        self.batches = batches

    async def fetch_new_messages(self, cursor: str | None, lookback_minutes: int):
        batch = self.batches.pop(0) if self.batches else []
        for m in batch:
            self.messages_by_id[m.id] = m
        return batch, str(int(cursor or "100") + 1)


async def _runner(tmp_path: Path, mail: FakeMailProvider, **overrides: Any) -> EmailBotRunner:
    settings = _build_settings().model_copy(update={
        "db_path": Path(":memory:"),
        "rules_path": tmp_path / "rules.yaml",
        "health_file_path": tmp_path / "heartbeat",
        **overrides,
    })
    runner = EmailBotRunner(settings)
    await runner.db.connect()
    runner.mail = mail
    runner.pipeline.mail = mail
    runner.approvals = FakeApprovals()
    runner.pipeline.approvals = runner.approvals
    return runner


async def test_failed_email_is_retried_on_next_poll(tmp_path: Path) -> None:
    msg = EmailMessage(id="m_retry", thread_id="t", from_email="a@x.com", subject="hello")
    runner = await _runner(tmp_path, QueueMail([[msg]]))
    attempts: list[str] = []

    async def flaky(m: EmailMessage, **_: Any) -> str:
        attempts.append(m.id)
        if len(attempts) == 1:
            raise RuntimeError("gmail 503")
        return "human_draft_created"

    runner.pipeline.process_message = flaky  # type: ignore[method-assign]
    try:
        assert await runner.poll_once() == 0
        assert json.loads(await runner.db.get_kv(KV_RETRY_QUEUE) or "{}")["m_retry"]["attempts"] == 1
        assert await runner.poll_once() == 1
        assert attempts == ["m_retry", "m_retry"]
        assert await runner.db.get_kv(KV_RETRY_QUEUE) is None
        assert runner.approvals.system_alerts == []  # type: ignore[attr-defined]
    finally:
        await runner.db.close()


async def test_email_that_keeps_failing_alerts_the_user(tmp_path: Path) -> None:
    msg = EmailMessage(id="m_bad", thread_id="t", from_email="a@x.com", subject="Report <b>")
    runner = await _runner(tmp_path, QueueMail([[msg]]))

    async def always_fail(m: EmailMessage, **_: Any) -> str:
        raise RuntimeError("boom")

    runner.pipeline.process_message = always_fail  # type: ignore[method-assign]
    try:
        for _ in range(MAX_MESSAGE_ATTEMPTS):
            await runner.poll_once()
        alerts = runner.approvals.system_alerts  # type: ignore[attr-defined]
        assert len(alerts) == 1
        assert "Report &lt;b&gt;" in alerts[0] and "boom" in alerts[0]
        assert await runner.db.get_kv(KV_RETRY_QUEUE) is None
    finally:
        await runner.db.close()


async def test_overlapping_runner_polls_are_serialized(tmp_path: Path) -> None:
    runner = await _runner(tmp_path, QueueMail([]))
    active = 0
    peak = 0
    original = runner._poll_once_locked

    async def tracked() -> int:
        nonlocal active, peak
        active += 1
        peak = max(peak, active)
        await asyncio.sleep(0.02)
        try:
            return await original()
        finally:
            active -= 1

    runner._poll_once_locked = tracked  # type: ignore[method-assign]
    try:
        await asyncio.gather(runner.poll_once(), runner.poll_once())
        assert peak == 1
    finally:
        await runner.db.close()


async def test_single_telegram_channel_is_isolated_by_composite(tmp_path: Path) -> None:
    settings = _build_settings().model_copy(update={
        "db_path": Path(":memory:"),
        "rules_path": tmp_path / "rules.yaml",
        "telegram_bot_token": "123:fake",
        "telegram_allowed_chat_id": 555000,
    })
    runner = EmailBotRunner(settings)
    assert isinstance(runner.approvals, CompositeApprovalChannel)

    boom = SimpleNamespace(notify_system_alert=AsyncMock(side_effect=RuntimeError("telegram down")))
    runner.approvals.channels = [boom]  # type: ignore[attr-defined]
    await runner.approvals.notify_system_alert("x")  # must not raise


# --- Voice: local faster-whisper only (no Groq fallback) ---------------------------------


def _sine_wav_bytes(seconds: float = 1.0, rate: int = 44100, channels: int = 2) -> bytes:
    import io
    import math
    import wave

    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(rate)
        frame = (
            int(8000 * math.sin(2 * math.pi * 440 * i / rate)).to_bytes(2, "little", signed=True) * channels
            for i in range(int(rate * seconds))
        )
        w.writeframes(b"".join(frame))
    return buf.getvalue()


def test_voice_decoder_works_on_current_pyav() -> None:
    """faster_whisper.decode_audio passes metadata_errors=, which PyAV 15+ rejects; ours must not."""
    pytest.importorskip("av")
    from emailbot.llm.voice import WHISPER_SAMPLE_RATE, VoiceTranscriptionError, _decode_audio_16k_mono

    audio = _decode_audio_16k_mono(_sine_wav_bytes(1.0))
    assert audio.dtype.name == "float32"
    assert abs(audio.size - WHISPER_SAMPLE_RATE) < 400  # 1 s resampled to 16 kHz mono
    assert 0.1 < float(abs(audio).max()) <= 1.0

    with pytest.raises(VoiceTranscriptionError):
        _decode_audio_16k_mono(b"definitely not audio")


async def test_voice_transcription_never_falls_back_to_groq(monkeypatch) -> None:
    import respx

    from emailbot.llm import voice

    assert not hasattr(voice, "transcribe_audio_groq")

    async def _not_installed(*_a: Any, **_k: Any) -> dict[str, str]:
        raise ImportError("faster_whisper")

    monkeypatch.setattr(voice, "transcribe_audio_local", _not_installed)
    monkeypatch.setenv("GROQ_API_KEY", "gsk_test_should_not_be_used")
    with respx.mock(assert_all_called=False) as router:  # any outbound HTTP would be recorded here
        with pytest.raises(voice.VoiceTranscriptionError, match="not installed"):
            await voice.transcribe_audio(b"abc", filename="telegram_voice.ogg")
    assert not router.calls

    monkeypatch.setenv("LOCAL_WHISPER_ENABLED", "false")
    with pytest.raises(voice.VoiceTranscriptionError, match="turned off"):
        await voice.transcribe_audio(b"abc")


def test_filler_scrubber_handles_whisper_spellings_and_restarts() -> None:
    from emailbot.llm.voice import clean_spoken_transcript as clean

    assert (
        clean("H-M-M-M-M-M Um, um, Jarvis, um, did the boss, did the boss email me today? "
              "Ooh, check the GT Bank SMSC report. And um, draft a reply.")
        == "Jarvis, did the boss email me today? Check the GT Bank SMSC report. And draft a reply."
    )
    assert clean("HMMMMMMMMMMMM Jarvis Erm, what's on my plate?") == "Jarvis what's on my plate?"
    assert clean("Mm-hmm. Hmm? Remind me at six, uhh, at six PM.") == "Remind me at six PM."
    # real words that merely start like fillers survive
    assert clean("the error is in the hmac header") == "The error is in the hmac header"
    assert clean("check the mmap and ohm readings") == "Check the mmap and ohm readings"


# --- "What's the time?" must always get the instant clock answer ------------------------------

@pytest.mark.parametrize("question", [
    "What's the time?", "what’s the time", "whats the time", "What time is it?", "Time please",
    "Do you know the time?", "Current time", "Hey Jarvis, what time is it in London?", "what's the date",
    "what date is it today", "Can you check the time", "Quick one, what's the time?", "um what's the time",
])
async def test_time_questions_get_the_clock_not_the_llm(db: Database, question: str) -> None:
    from emailbot.llm.models import AgentChatResult  # noqa: F401  (LLM must not be called)

    pipeline, _ = _pipeline(db, FakeMailProvider())
    pipeline.llm.generate_structured = AsyncMock(side_effect=AssertionError("LLM called for a time question"))
    res = await pipeline.chat_with_agent(question)
    assert res["provider"] == "jarvis_clock"
    assert res["answer"].startswith("It's ")


@pytest.mark.parametrize("question", [
    "What time is the meeting?", "what time did the boss email me", "what's the timeline for the fix",
    "how much time do we have", "is it time to escalate",
])
def test_time_lookalikes_still_go_to_the_llm(question: str) -> None:
    from emailbot.engine.jarvis_tools import is_time_query

    assert not is_time_query(question)


def test_world_zone_matches_whole_words_only() -> None:
    from emailbot.engine.jarvis_tools import answer_live_time

    assert "London" in answer_live_time("what time is it in london")["answer"]
    # 'uk' / 'usa' inside other words must not switch the zone
    assert "Accra" in answer_live_time("what's the time, Jarvis? my usage report is late")["answer"]


async def test_llm_chat_context_includes_current_local_time(db: Database) -> None:
    from emailbot.llm.models import AgentChatResult, LLMCallResult

    pipeline, _ = _pipeline(db, FakeMailProvider())
    seen: dict[str, str] = {}

    async def _fake_generate(*, system_prompt: str, user_prompt: str, **_k: Any) -> LLMCallResult:
        seen["prompt"] = system_prompt + user_prompt
        return LLMCallResult(data=AgentChatResult(answer="About 3 hours."), provider="fake", model="m", latency_ms=1)

    pipeline.llm.generate_structured = _fake_generate  # type: ignore[method-assign]
    res = await pipeline.chat_with_agent("how long until 6pm?")
    assert res["answer"] == "About 3 hours."
    assert "Current local time:" in seen["prompt"]
