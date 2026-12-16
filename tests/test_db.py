"""Unit tests for SQLite persistence (idempotency, alert dedup, cooldowns, pending actions)."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest

from emailbot.db import Database, PendingAction, utc_now_iso


@pytest.mark.asyncio
async def test_db_idempotency_and_thread_ack_locks() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        assert not await db.is_processed("msg_1")
        await db.mark_processed("msg_1", "thr_1", "a@b.com", "Test", "human", "1 NOC Act now", "drafted")
        assert await db.is_processed("msg_1")

        assert await db.get_thread_ack_count("thr_1", "Boss@Company.com") == 0
        assert await db.increment_thread_ack("thr_1", "boss@company.com") == 1
        assert await db.get_thread_ack_count("thr_1", "BOSS@COMPANY.COM") == 1
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_db_alert_dedup_window() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        t0 = datetime(2026, 12, 14, 10, 0, 0, tzinfo=timezone.utc)
        send1, sup1 = await db.check_and_record_alert_dedup("sms:fidelity", 30, now=t0)
        assert (send1, sup1) == (True, 0)

        send2, sup2 = await db.check_and_record_alert_dedup(
            "sms:fidelity", 30, now=t0 + timedelta(minutes=10)
        )
        assert (send2, sup2) == (False, 1)

        send3, sup3 = await db.check_and_record_alert_dedup(
            "sms:fidelity", 30, now=t0 + timedelta(minutes=20)
        )
        assert (send3, sup3) == (False, 2)

        # After 30m window passes, alert fires and reports 2 suppressed
        send4, sup4 = await db.check_and_record_alert_dedup(
            "sms:fidelity", 30, now=t0 + timedelta(minutes=31)
        )
        assert (send4, sup4) == (True, 2)
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_db_provider_cooldown_and_pending_actions() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        t0 = datetime(2026, 12, 14, 12, 0, 0, tzinfo=timezone.utc)
        await db.set_provider_cooldown("groq:gpt-oss-20b", 120, "429 TPM", now=t0)
        assert await db.get_provider_cooldown("groq:gpt-oss-20b", now=t0 + timedelta(seconds=60)) is not None
        assert await db.get_provider_cooldown("groq:gpt-oss-20b", now=t0 + timedelta(seconds=121)) is None

        now_iso = utc_now_iso()
        action = PendingAction(
            id="act_1",
            kind="vip_delayed_ack",
            message_id="m1",
            thread_id="t1",
            recipient="boss@company.com",
            cc="",
            subject="Daily SMSC Report",
            draft_id="d1",
            draft_body="Acknowledged, checking now.",
            original_summary="Check SMSC counts",
            rule_name="Boss",
            status="pending",
            send_after=(t0 + timedelta(seconds=120)).isoformat(timespec="seconds"),
            expires_at=(t0 + timedelta(hours=24)).isoformat(timespec="seconds"),
            telegram_chat_id=12345,
            telegram_message_id=99,
            rfc_message_id="<abc@mail>",
            references="",
            vip_email="boss@company.com",
            created_at=now_iso,
            updated_at=now_iso,
        )
        await db.create_pending_action(action)
        assert len(await db.list_due_delayed_acks(now=t0 + timedelta(seconds=60))) == 0
        due = await db.list_due_delayed_acks(now=t0 + timedelta(seconds=125))
        assert len(due) == 1 and due[0].id == "act_1"

        expired = await db.expire_stale_pending_actions(now=t0 + timedelta(hours=25))
        assert len(expired) == 1 and expired[0].id == "act_1"
        fetched = await db.get_pending_action("act_1")
        assert fetched is not None and fetched.status == "expired"
    finally:
        await db.close()
