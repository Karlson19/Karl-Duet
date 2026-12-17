"""Unit & integration tests for Follow-Up Nudges, Morning Brief, Draft Cleanup, Uptime Check, ntfy, and Style Learner."""

from __future__ import annotations

import importlib.util
from datetime import datetime, timedelta, timezone
from pathlib import Path

import httpx
import pytest
import respx

from emailbot.approvals.ntfy import NtfyNotificationChannel
from emailbot.config import Settings, load_rules
from emailbot.db import Database, PendingAction
from emailbot.engine.brief import build_morning_brief, should_fire_morning_brief
from emailbot.engine.pipeline import EmailPipeline, compute_followup_remind_at
from emailbot.llm.openrouter_catalog import evaluate_endpoints_health
from emailbot.llm.router import FreeLLMRouter
from emailbot.mail.base import EmailMessage
from tests.test_pipeline import FakeApprovals, FakeMailProvider, _build_settings, _mock_llm_factory


def test_followup_remind_at_respects_local_min_hour() -> None:
    # Auto-acked at 06:10 Accra (UTC+0), +90m = 07:40 -> floored to 08:00
    t_early = datetime(2026, 12, 14, 6, 10, tzinfo=timezone.utc)
    r1 = compute_followup_remind_at(t_early, nudge_minutes=90, min_local_hour=8, tz_name="Africa/Accra")
    assert (r1.hour, r1.minute) == (8, 0)

    # Auto-acked at 07:18 Accra, +90m = 08:48 (>= 08:00) -> stays 08:48
    t_normal = datetime(2026, 12, 14, 7, 18, tzinfo=timezone.utc)
    r2 = compute_followup_remind_at(t_normal, nudge_minutes=90, min_local_hour=8, tz_name="Africa/Accra")
    assert (r2.hour, r2.minute) == (8, 48)


@pytest.mark.asyncio
async def test_vip_followup_nudge_and_auto_resolve_lifecycle() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = _build_settings(vip_enabled=True)
        settings.followup_enabled = True
        settings.followup_nudge_minutes = 60
        settings.followup_min_local_hour = 8
        rules = load_rules(Path("config/rules.example.yaml"))
        rules.vip_senders[0].emails = ["boss@nalosolutions.com"]

        mail = FakeMailProvider()
        approvals = FakeApprovals()
        vip_json = (
            '{"intent":"task_assignment","safe_to_auto_ack":true,"confidence":0.95,'
            '"injection_detected":false,"summary":"Check SMSC counts",'
            '"suggested_ack":"Acknowledged, checking the counts now.","reason":"task"}'
        )
        factory, _ = _mock_llm_factory([vip_json, vip_json])
        pipeline = EmailPipeline(
            settings=settings,
            rules=rules,
            db=db,
            mail=mail,
            llm=FreeLLMRouter(settings, db, client_factory=factory),
            approvals=approvals,
        )

        # Case 1: Boss email at 07:16 -> auto-ack at 07:18 -> nudge fires at 08:18 if user didn't reply!
        t0 = datetime(2026, 12, 14, 7, 16, tzinfo=timezone.utc)
        msg1 = EmailMessage(
            id="m_fu1",
            thread_id="t_fu1",
            from_email="boss@nalosolutions.com",
            to_emails=["alex@company.example.com"],
            subject="Daily SMSC Report",
            body_text="@Alex check counts please.",
        )
        assert await pipeline.process_message(msg1, now=t0) == "vip_delayed_ack_queued"
        t_sent = t0 + timedelta(seconds=125)
        assert await pipeline.execute_due_delayed_acks(now=t_sent) == [
            f"{approvals.delayed_cards[0][0].id}:sent"
        ]

        open_fus = await db.list_open_followups()
        assert len(open_fus) == 1
        fu = open_fus[0]

        # Before 60m -> not due yet
        assert await pipeline.check_due_followups(now=t_sent + timedelta(minutes=30)) == []
        # After 60m -> nudges user!
        assert await pipeline.check_due_followups(now=t_sent + timedelta(minutes=65)) == [
            f"{fu.id}:nudged"
        ]
        assert len(approvals.followup_nudges) == 1

        # Snooze -> becomes open again; then simulate user replying in Gmail -> auto-resolves!
        await pipeline.snooze_followup(fu.id, minutes=30, now=t_sent + timedelta(minutes=66))
        mail.user_replied_threads.add("t_fu1")
        assert await pipeline.check_due_followups(now=t_sent + timedelta(minutes=100)) == [
            f"{fu.id}:resolved"
        ]
        assert await db.list_open_followups() == []
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_morning_brief_schedule_and_aggregation() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = _build_settings()
        settings.morning_brief_enabled = True
        settings.morning_brief_time = "08:30"
        settings.morning_brief_days = "mon,tue,wed,thu,fri"

        mon_800 = datetime(2026, 12, 14, 8, 0, tzinfo=timezone.utc)
        mon_835 = datetime(2026, 12, 14, 8, 35, tzinfo=timezone.utc)
        sun_900 = datetime(2026, 12, 13, 9, 0, tzinfo=timezone.utc)

        assert should_fire_morning_brief(settings, None, now=mon_800)[0] is False
        assert should_fire_morning_brief(settings, None, now=sun_900)[0] is False
        fire, day = should_fire_morning_brief(settings, None, now=mon_835)
        assert fire is True and day == "2026-12-14"
        # Same day already sent -> never double-fire
        assert should_fire_morning_brief(settings, "2026-12-14", now=mon_835)[0] is False

        # Seed overnight processed emails
        await db.mark_processed("p1", "t1", "mon@nalo", "[CRITICAL] Gekpenya-s13", "noc_act_now", "1 NOC Act now", "notified")
        await db.mark_processed("p2", "t2", "noc@nalo", "LOW SUBMIT!!! - FIDELITY", "noc_watch", "2 NOC Watch", "notified")
        await db.mark_processed("p3", "t3", "noc@nalo", "LOW SUBMIT!!! - FIDELITY", "noc_watch", "2 NOC Watch", "deduped")
        await db.mark_processed("p4", "t4", "noc@nalo", "Hourly Email Usage report", "noc_fyi", "3 NOC FYI", "archived")

        brief = await build_morning_brief(settings, db, lookback_hours=24)
        assert brief.total_processed == 4
        assert brief.fyi_count == 1
        assert brief.act_now_groups[0]["count"] == 1
        assert brief.watch_groups[0]["count"] == 2
        assert "NOC Morning Brief" in brief.html_text
        assert "FIDELITY" in brief.html_text
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_stale_draft_cleanup_handles_manual_reply_and_age() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = _build_settings()
        settings.stale_draft_cleanup_days = 3
        rules = load_rules(Path("config/rules.example.yaml"))
        mail = FakeMailProvider()
        approvals = FakeApprovals()
        pipeline = EmailPipeline(
            settings=settings,
            rules=rules,
            db=db,
            mail=mail,
            llm=FreeLLMRouter(settings, db),
            approvals=approvals,
        )

        now = datetime(2026, 12, 14, 12, 0, tzinfo=timezone.utc)
        old_iso = (now - timedelta(days=4)).isoformat(timespec="seconds")
        fresh_iso = (now - timedelta(hours=2)).isoformat(timespec="seconds")

        for aid, tid, did, created in [
            ("a_replied", "t_replied", "d_replied", fresh_iso),
            ("a_stale", "t_stale", "d_stale", old_iso),
            ("a_fresh", "t_fresh", "d_fresh", fresh_iso),
        ]:
            mail.drafts[did] = {"thread_id": tid, "body": "Draft"}
            await db.create_pending_action(
                PendingAction(
                    id=aid,
                    kind="approval_draft",
                    message_id=f"m_{aid}",
                    thread_id=tid,
                    recipient="client@bank.com",
                    cc="",
                    subject="Test",
                    draft_id=did,
                    draft_body="Draft",
                    original_summary="Summary",
                    rule_name="rule",
                    status="kept_draft",
                    send_after=None,
                    expires_at=None,
                    telegram_chat_id=None,
                    telegram_message_id=None,
                    rfc_message_id="",
                    references="",
                    vip_email="",
                    created_at=created,
                    updated_at=created,
                )
            )

        mail.user_replied_threads.add("t_replied")
        cleaned = await pipeline.cleanup_stale_drafts(now=now)
        assert "a_replied:user_replied" in cleaned
        assert "a_stale:stale" in cleaned
        assert "a_fresh:stale" not in cleaned
        assert "d_replied" in mail.deleted_drafts
        assert "d_stale" in mail.deleted_drafts
        assert "d_fresh" not in mail.deleted_drafts
    finally:
        await db.close()


def test_openrouter_endpoint_uptime_and_privacy_filter() -> None:
    down_ep = {
        "data": {
            "endpoints": [
                {"pricing": {"prompt": "0", "completion": "0"}, "uptime_last_1d": 8.5, "data_policy": {"training": False}}
            ]
        }
    }
    ok, up = evaluate_endpoints_health(down_ep, privacy_mode="strict", min_uptime_1d=20.0)
    assert ok is False and up == 8.5

    training_ep = {
        "data": {
            "endpoints": [
                {"pricing": {"prompt": "0", "completion": "0"}, "uptime_last_1d": 99.0, "data_policy": {"training": True}}
            ]
        }
    }
    ok_t, _ = evaluate_endpoints_health(training_ep, privacy_mode="strict", min_uptime_1d=20.0)
    assert ok_t is False

    healthy_ep = {
        "data": {
            "endpoints": [
                {"pricing": {"prompt": "0", "completion": "0"}, "uptime_last_1d": 0.96, "data_policy": {"training": False, "retains_prompts": False}}
            ]
        }
    }
    ok_h, up_h = evaluate_endpoints_health(healthy_ep, privacy_mode="strict", min_uptime_1d=20.0)
    assert ok_h is True and up_h == pytest.approx(96.0)


@pytest.mark.asyncio
@respx.mock
async def test_ntfy_sends_urgent_act_now_and_skips_watch_when_configured() -> None:
    route = respx.post("https://ntfy.example.com/noc-secret").mock(
        return_value=httpx.Response(200, json={"id": "ok"})
    )
    settings = Settings(
        ntfy_url="https://ntfy.example.com/noc-secret",
        ntfy_token="tk_secret",
        ntfy_min_tier="act_now",
    )
    ch = NtfyNotificationChannel(settings)
    await ch.start()
    try:
        await ch.notify_noc_alert(
            tier="watch", rule_name="low_submit", sender="NALO", subject="LOW SUBMIT", snippet="..."
        )
        assert route.call_count == 0

        await ch.notify_noc_alert(
            tier="act_now", rule_name="sm_crit", sender="ServiceMonitor", subject="[CRITICAL] Server down", snippet="Load 25.6"
        )
        assert route.call_count == 1
        req = route.calls[0].request
        assert req.headers["Priority"] == "5"
        assert req.headers["Authorization"] == "Bearer tk_secret"
    finally:
        await ch.stop()


def test_learn_style_extracts_clean_short_reply_samples() -> None:
    spec = importlib.util.spec_from_file_location("learn_style", Path("scripts/learn_style.py"))
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)

    raw_sent = (
        "Acknowledged, Eric — checking the deadend1 and smsboc_kannel counts now and will update you shortly.\n\n"
        "Best Regards,\nAlex Mensah\nNALO Solutions\n\n"
        "On Mon, Dec 14, 2026 Eric wrote:\n> Daily SMSC Report..."
    )
    sample = mod.extract_short_reply_sample(raw_sent, "")
    assert sample == "Acknowledged, Eric — checking the deadend1 and smsboc_kannel counts now and will update you shortly."
    assert mod.extract_short_reply_sample("ok", "") is None
    assert mod.extract_short_reply_sample("Check https://internal.example.com/logs", "") is None
