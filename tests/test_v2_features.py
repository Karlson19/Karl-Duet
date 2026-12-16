"""Tests for Karl Duet v2.0 backend features: Incidents, Handover, Analytics, Runbooks, Magic Reply, Shift Mode, Search, Voice."""

from __future__ import annotations

import base64
from unittest.mock import patch
from datetime import datetime, timedelta, timezone

import httpx
import pytest
import respx
from fastapi.testclient import TestClient

from emailbot.api import create_api_app
from emailbot.db import Database
from emailbot.engine.incidents import build_analytics, build_live_incidents, build_shift_handover
from emailbot.engine.pipeline import EmailPipeline
from emailbot.llm.models import DraftReplyResult, LLMCallResult
from emailbot.mail.base import EmailMessage
from emailbot.mail.noc_entities import extract_entities
from pathlib import Path
from emailbot.config import Settings, load_rules
from tests.test_pipeline import FakeApprovals, FakeMailProvider


def test_entity_extractor_pulls_nalo_servers_ips_clients_msisdns_and_cases() -> None:
    ents = extract_entities(
        subject="PENDING DELIVERY OF SMS (SENDER: FirstBankGH) (NUMBER: 233200000001)",
        body=(
            "Server bulksms-01 (ID: 198.51.100.42) and Gekpenya-s13 reported issues. "
            "Case #205841 Decision #410146 on Load Balancer (ID: 1736620)."
        ),
    )
    by_type = {(e["type"], e["value"]) for e in ents}
    assert ("sender_id", "FirstBankGH") in by_type
    assert ("msisdn", "233200000001") in by_type
    assert ("server", "bulksms-01") in by_type
    assert ("server", "Gekpenya-s13") in by_type
    assert ("ip", "198.51.100.42") in by_type
    assert ("case_id", "#205841") in by_type


def test_live_incident_stitching_auto_recovers_and_detects_flapping() -> None:
    t0 = datetime(2026, 12, 15, 8, 0, tzinfo=timezone.utc)
    rows = [
        {
            "message_id": "m1",
            "sender": "noc@nalovas.com",
            "subject": "LOAD BALANCER ALERT - Server REMOVED",
            "summary": "Server bulksms-01 (ID: 198.51.100.42) REMOVED from Load Balancer",
            "category": "noc_act_now",
            "processed_at": t0.isoformat(timespec="seconds"),
        },
        {
            "message_id": "m2",
            "sender": "noc@nalovas.com",
            "subject": "LOAD BALANCER ALERT - Server ADDED",
            "summary": "Server bulksms-01 (ID: 198.51.100.42) ADDED back to Load Balancer after load normalized.",
            "category": "noc_fyi",
            "processed_at": (t0 + timedelta(minutes=12)).isoformat(timespec="seconds"),
        },
        {
            "message_id": "m3",
            "sender": "servicemonitor@nalosolutions.com",
            "subject": "[CRITICAL] Gekpenya-s13 — Critical",
            "summary": "Latest kannel log timestamp is missing",
            "category": "noc_act_now",
            "processed_at": (t0 + timedelta(minutes=20)).isoformat(timespec="seconds"),
        },
        {
            "message_id": "m4",
            "sender": "nalo-noc@nalovas.com",
            "subject": "LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
            "summary": "FIDELITY hourly submit low",
            "category": "noc_watch",
            "processed_at": (t0 + timedelta(minutes=25)).isoformat(timespec="seconds"),
        },
    ]

    incidents = build_live_incidents(rows)
    by_key = {i["key"]: i for i in incidents}

    # bulksms-01 REMOVED -> ADDED should stitch and mark auto-recovered in 12m!
    lb = by_key["server:bulksms-01"]
    assert lb["status"] == "recovered"
    assert lb["recovery_minutes"] == 12
    assert lb["occurrence_count"] == 2

    # Gekpenya-s13 remains active critical at the top
    assert incidents[0]["key"] == "server:gekpenya-s13"
    assert incidents[0]["status"] == "active"

    # Shift handover summarizes all three clearly
    handover = build_shift_handover(
        incidents=incidents, followups=[], pending=[], messages=rows, hours=12
    )
    assert handover["active_count"] == 1
    assert handover["recovered_count"] == 1
    assert "Gekpenya-s13" in handover["report_text"]
    assert "RECOVERED in 12m" in handover["report_text"]


def test_analytics_computes_heatmap_noise_crushed_and_vip_sla() -> None:
    t0 = datetime(2026, 12, 15, 7, 15, tzinfo=timezone.utc)
    messages = [
        {"subject": "Daily SMSC Report", "summary": "", "category": "noc_fyi", "processed_at": t0.isoformat()},
        {"subject": "Hourly Longcode SMS Report", "summary": "", "category": "noc_fyi", "processed_at": t0.isoformat()},
        {"subject": "[CRITICAL] Gekpenya-s13", "summary": "down", "category": "noc_act_now", "processed_at": t0.isoformat()},
    ]
    pending = [
        {
            "vip_email": "lead@company.example.com",
            "status": "sent",
            "created_at": t0.isoformat(),
            "updated_at": (t0 + timedelta(seconds=110)).isoformat(),
        }
    ]
    stats = build_analytics(messages=messages, followups=[], pending_rows=pending, days=7)
    assert stats["total_processed"] == 3
    assert stats["noise_crushed"] == 2
    assert stats["minutes_saved"] > 0
    assert len(stats["hourly_heatmap"]) == 24
    assert stats["hourly_heatmap"][7] == 3
    assert stats["vip_sla"]["avg_ack_seconds"] == 110
    assert stats["vip_sla"]["sla_under_4m_pct"] == 100


@pytest.mark.asyncio
async def test_v2_api_endpoints_incidents_runbooks_magic_reply_search_shift_and_voice(tmp_path) -> None:
    db = Database(tmp_path / "v2.db")
    await db.connect()
    mail = FakeMailProvider()
    approvals = FakeApprovals()

    sample_msg = EmailMessage(
        id="msg_fb_1",
        thread_id="thr_fb_1",
        from_raw="Client Support <support@firstbank.com>",
        from_email="support@firstbank.com",
        from_name="Client Support",
        subject="PENDING DELIVERY OF SMS (SENDER: FirstBankGH) (NUMBER: 233200000001)",
        snippet="Please update us on FirstBankGH",
        body_text="Hello team, pending delivery for SENDER: FirstBankGH to 233200000001 on Gekpenya-s13.",
    )
    mail.messages_by_id[sample_msg.id] = sample_msg

    class FakeLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False

        async def build_targets(self):
            return []

        async def generate_structured(self, *, system_prompt, user_prompt, response_model, temperature=0.2):
            return LLMCallResult(
                data=DraftReplyResult(
                    reply_text="Hello Team, MTN SMPP bind briefly dropped and has been reconnected; the FirstBankGH backlog is now clearing.",
                    notes="Concise NOC update",
                ),
                provider="groq",
                model="openai/gpt-oss-20b",
                latency_ms=45,
            )

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "v2.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        api_enabled=True,
        api_auth_token="v2-secret-token",
        groq_api_key="gsk_test_fake",
        groq_prompt_guard_enabled=False,
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=FakeLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    # Seed one processed critical alert
    await db.mark_processed(
        "msg_crit_1", "thr_c1", "servicemonitor@nalosolutions.com",
        "[CRITICAL] Gekpenya-s13 — Critical", "noc_act_now", "1 NOC Act now", "noc_act_now_notified",
        summary="Latest kannel log timestamp is missing",
    )

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer v2-secret-token"}

    with TestClient(app) as client:
        # 1. Runbook CRUD + auto-recall inside /api/messages/{id}
        rb_res = client.post(
            "/api/runbook",
            headers=hdrs,
            json={
                "keyword": "Gekpenya-s13,FirstBankGH",
                "title": "Kannel bearerbox restart",
                "steps": "Check kannel bearerbox status and restart SMPP bind.",
                "reply_template": "Bind reconnected; backlog clearing now.",
            },
        )
        assert rb_res.status_code == 200
        rb_id = rb_res.json()["note"]["id"]

        detail = client.get(f"/api/messages/{sample_msg.id}", headers=hdrs)
        assert detail.status_code == 200
        djson = detail.json()
        assert any(e["value"] == "FirstBankGH" for e in djson["entities"])
        assert len(djson["runbooks"]) == 1
        assert len(djson["similar_history"]) == 1

        # 2. 5-Word Magic Reply + Direct Reply + Forward
        magic = client.post(
            f"/api/messages/{sample_msg.id}/magic-reply",
            headers=hdrs,
            json={"notes": "mtn bind dropped reconnected backlog clearing", "tone": "professional"},
        )
        assert magic.status_code == 200
        assert "FirstBankGH" in magic.json()["reply_text"]

        rep = client.post(
            f"/api/messages/{sample_msg.id}/reply",
            headers=hdrs,
            json={"body_text": magic.json()["reply_text"], "mode": "send"},
        )
        assert rep.status_code == 200
        assert rep.json()["status"] == "sent"
        assert len(mail.sent_replies) == 1

        fwd = client.post(
            f"/api/messages/{sample_msg.id}/forward",
            headers=hdrs,
            json={"to_email": "noc@company.example.com", "note": "FYI please monitor"},
        )
        assert fwd.status_code == 200
        assert len(mail.forwarded) == 1

        # 3. Swipe Mark-Read & Snooze
        mr = client.post(f"/api/messages/{sample_msg.id}/mark-read", headers=hdrs, json={"archive": True})
        assert mr.status_code == 200 and mr.json()["archived"] is True

        snz = client.post(f"/api/messages/{sample_msg.id}/snooze", headers=hdrs, json={"minutes": 45})
        assert snz.status_code == 200
        assert snz.json()["followup"]["status"] == "open"

        # 4. Full Gmail Search
        srch = client.get("/api/gmail/search?q=FirstBankGH", headers=hdrs)
        assert srch.status_code == 200
        assert srch.json()["count"] == 1

        # 5. Live Incidents, Resolve, Handover, Analytics
        inc = client.get("/api/incidents", headers=hdrs)
        assert inc.status_code == 200
        assert inc.json()["active_count"] == 1
        inc_key = inc.json()["items"][0]["key"]

        res_inc = client.post(f"/api/incidents/{inc_key}/resolve", headers=hdrs)
        assert res_inc.status_code == 200
        assert client.get("/api/incidents", headers=hdrs).json()["active_count"] == 0

        ho = client.get("/api/handover", headers=hdrs)
        assert ho.status_code == 200
        assert "NOC SHIFT HANDOVER" in ho.json()["report_text"]

        an = client.get("/api/analytics", headers=hdrs)
        assert an.status_code == 200
        assert an.json()["total_processed"] == 1

        # 6. Shift Mode + Catch-up
        sh = client.post("/api/control/shift", headers=hdrs, json={"mode": "off_shift"})
        assert sh.status_code == 200
        assert sh.json()["shift_mode"] == "off_shift"
        assert client.get("/api/status", headers=hdrs).json()["shift_mode"] == "off_shift"
        assert client.get("/api/catchup", headers=hdrs).status_code == 200

        # 7. Delete Runbook Note
        assert client.delete(f"/api/runbook/{rb_id}", headers=hdrs).status_code == 200

        # 8. Local faster-whisper Voice Transcription endpoint (local model mocked; no cloud call)
        async def _fake_local(audio_bytes: bytes, *, filename: str = "voice.m4a", model_size=None, vocabulary=None):
            assert audio_bytes == b"fake-audio-bytes" and filename == "clip.m4a" and "GTBank" in vocabulary
            return {"text": "Did Eric email me today?", "provider": "faster-whisper:base.en+silero-vad"}

        with patch("emailbot.llm.voice.transcribe_audio_local", _fake_local):
            vr = client.post(
                "/api/voice/transcribe",
                headers=hdrs,
                json={"audio_b64": base64.b64encode(b"fake-audio-bytes").decode("ascii"), "filename": "clip.m4a"},
            )
            assert vr.status_code == 200
            assert vr.json()["text"] == "Did Eric email me today?"

        # 9. WhatsApp endpoint
        wa = client.get(f"/api/messages/{sample_msg.id}/whatsapp", headers=hdrs)
        assert wa.status_code == 200
        assert "FirstBankGH" in wa.json()["whatsapp_text"]

    await db.close()


def test_whatsapp_report_formatter_handles_blast_low_submit_and_bounced_tables() -> None:
    from emailbot.mail.report_formatter import format_structured_report

    blast_html = """
    <div>jobid =&gt; bulk.0318487.20261215.0000190</div>
    <div>@ 2026-12-15 11:25</div>
    <table>
      <tr><th>STATUS</th><th>COUNT</th><th>PERCENTAGE</th></tr>
      <tr><td>TOTAL -</td><td>23873</td><td></td></tr>
      <tr><td>Delivered:</td><td>18312</td><td>76.71%</td></tr>
      <tr><td>Acknowledged:</td><td>5294</td><td>22.18%</td></tr>
      <tr><td>Undelivered:</td><td>133</td><td>0.56%</td></tr>
      <tr><td>Expired:</td><td>134</td><td>0.56%</td></tr>
    </table>
    """
    res = format_structured_report(
        subject="BLAST UPDATE for odibetsghana",
        body_text=blast_html,
        body_html=blast_html,
        clean_body="jobid => bulk.0318487.20261215.0000190\n@ 2026-12-15 11:25",
    )
    assert res["is_structured_report"] is True
    assert len(res["stat_cards"]) == 5
    assert res["stat_cards"][0]["value"] == "23,873"
    assert "*BLAST UPDATE — odibetsghana*" in res["whatsapp_text"]
    assert "• *Delivered:* 18,312 (76.71%)" in res["whatsapp_text"]

    low_sub_html = """
    <table>
      <tr><th>STATUS</th><th>No. OF CONTACTS</th><th>PERCENTAGE</th></tr>
      <tr><th>STATUS</th><th>No. OF CONTACTS</th><th>PERCENTAGE</th></tr>
      <tr><td>ACK/</td><td>599</td><td>11%</td></tr>
      <tr><td>DELIVRD</td><td>4663</td><td>87%</td></tr>
      <tr><td>UNDELIV</td><td>39</td><td>1%</td></tr>
    </table>
    """
    res2 = format_structured_report(
        subject="HIGH SUBMIT!!! - SMS DELIVERY REPORT - GTBANK",
        body_text="",
        body_html=low_sub_html,
        clean_body="",
    )
    assert res2["is_structured_report"] is True
    assert "*HIGH SUBMIT — GTBANK*" in res2["whatsapp_text"]
    assert "• *DELIVRD:* 4,663 (87%)" in res2["whatsapp_text"]
    assert "• *TOTAL:* 5,301" in res2["whatsapp_text"]


@pytest.mark.asyncio
async def test_v21_blast_stall_detector_rule_builder_escalations_and_weekly_digest(tmp_path) -> None:
    from emailbot.engine.blasts import should_fire_weekly_digest
    from emailbot.engine.rule_builder import ProposedNocRulePayload, RuleProposalLLM

    db = Database(tmp_path / "v21.db")
    await db.connect()
    await db.ensure_default_escalation_routes()
    mail = FakeMailProvider()
    approvals = FakeApprovals()

    class FakeRuleLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False

        async def build_targets(self):
            return []

        async def generate_structured(self, *, system_prompt, user_prompt, response_model, temperature=0.2):
            return LLMCallResult(
                data=RuleProposalLLM(
                    rule_kind="noc_rule",
                    explanation="Promote any alert mentioning FirstBankGH directly to Act Now.",
                    noc_rule=ProposedNocRulePayload(
                        name="firstbank_urgent",
                        tier="act_now",
                        subject_patterns=["FirstBankGH"],
                        notify_telegram=True,
                        dedup_minutes=10,
                    ),
                ),
                provider="groq",
                model="openai/gpt-oss-20b",
                latency_ms=40,
            )

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "v21.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        api_enabled=True,
        api_auth_token="v21-token",
        groq_prompt_guard_enabled=False,
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=FakeRuleLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    # 1. Test Live Blast Velocity & Stall Detection across 2 consecutive BLAST UPDATE emails
    t0 = datetime(2026, 12, 15, 10, 0, tzinfo=timezone.utc)
    blast_html_1 = """
    <div>jobid =&gt; bulk.999.20261215.01</div>
    <table>
      <tr><th>STATUS</th><th>COUNT</th><th>PERCENTAGE</th></tr>
      <tr><td>TOTAL -</td><td>150000</td><td></td></tr>
      <tr><td>Delivered:</td><td>45000</td><td>30.00%</td></tr>
      <tr><td>Acknowledged:</td><td>15000</td><td>10.00%</td></tr>
      <tr><td>Undelivered:</td><td>500</td><td>0.33%</td></tr>
    </table>
    """
    blast_html_2 = """
    <div>jobid =&gt; bulk.999.20261215.01</div>
    <table>
      <tr><th>STATUS</th><th>COUNT</th><th>PERCENTAGE</th></tr>
      <tr><td>TOTAL -</td><td>150000</td><td></td></tr>
      <tr><td>Delivered:</td><td>45300</td><td>30.20%</td></tr>
      <tr><td>Acknowledged:</td><td>15000</td><td>10.00%</td></tr>
      <tr><td>Undelivered:</td><td>500</td><td>0.33%</td></tr>
    </table>
    """
    m1 = EmailMessage(
        id="bl_1",
        thread_id="tb1",
        from_raw="NALO NOC <nalo-noc@nalovas.com>",
        from_email="nalo-noc@nalovas.com",
        from_name="NALO NOC",
        subject="BLAST UPDATE for ecobankccentre",
        body_html=blast_html_1,
        body_text=blast_html_1,
    )
    m2 = EmailMessage(
        id="bl_2",
        thread_id="tb2",
        from_raw="NALO NOC <nalo-noc@nalovas.com>",
        from_email="nalo-noc@nalovas.com",
        from_name="NALO NOC",
        subject="BLAST UPDATE for ecobankccentre",
        body_html=blast_html_2,
        body_text=blast_html_2,
    )
    await pipeline.process_message(m1, now=t0)
    act2 = await pipeline.process_message(m2, now=t0 + timedelta(minutes=15))
    # Only +0.2% progress in 15m on 150k blast -> MUST escalate to act_now stall alert!
    assert "noc_act_now" in act2

    # Seed one FirstBankGH watch email for rule dry-run simulation
    await db.mark_processed(
        "fb_hist_1",
        "tfb1",
        "nalo-noc@nalovas.com",
        "LOW SUBMIT!!! - SMS DELIVERY REPORT - FirstBankGH",
        "noc_watch",
        "2 NOC Watch",
        "noc_watch_notified",
        summary="FirstBankGH low submit",
    )

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer v21-token"}
    with TestClient(app) as client:
        # 2. Live Blasts API reports stalled campaign with 2-point sparkline
        bl_res = client.get("/api/blasts?hours=48", headers=hdrs)
        assert bl_res.status_code == 200
        assert bl_res.json()["stalled_count"] == 1
        assert bl_res.json()["items"][0]["status"] == "stalled"
        assert len(bl_res.json()["items"][0]["sparkline"]) == 2

        # 3. Plain-English Rule Builder + Live 100-Email Dry-Run + Hot Apply
        prop = client.post(
            "/api/rules/propose",
            headers=hdrs,
            json={"instruction": "Promote any FirstBankGH alert to Act Now"},
        )
        assert prop.status_code == 200
        pjson = prop.json()
        assert pjson["simulation"]["matched_count"] == 1
        assert pjson["simulation"]["changed_count"] == 1

        ap = client.post("/api/rules/apply", headers=hdrs, json={"proposal": pjson["proposal"]})
        assert ap.status_code == 200
        assert any(r.name == "firstbank_urgent" for r in pipeline.rules.noc_rules)

        # 4. Smart Escalation Directory CRUD + auto-match inside message detail
        escs = client.get("/api/escalations", headers=hdrs)
        assert escs.status_code == 200
        assert escs.json()["count"] >= 4

        sim_detail = client.get("/api/messages/sim_1", headers=hdrs)
        assert sim_detail.status_code == 200
        assert sim_detail.json()["suggested_escalation"] is not None

        # 5. Weekly Proof-of-Work Digest
        wk = client.get("/api/weekly-digest", headers=hdrs)
        assert wk.status_code == 200
        assert "WEEKLY NOC IMPACT REPORT" in wk.json()["report_text"]
        assert wk.json()["blasts_stalled"] == 1

    # Friday 17:05 Africa/Accra triggers weekly digest once
    fri = datetime(2026, 12, 18, 17, 5, tzinfo=timezone.utc)
    assert should_fire_weekly_digest(last_sent_iso_week=None, tz_name="Africa/Accra", now=fri) is not None
    assert await pipeline.maybe_send_scheduled_weekly_digest(now=fri) is True
    assert await pipeline.maybe_send_scheduled_weekly_digest(now=fri) is False  # idempotent!

    await db.close()


@pytest.mark.asyncio
async def test_v30_thread_teammate_replied_predictions_commitments_and_monitors(tmp_path) -> None:
    from emailbot.engine.predictions import detect_predictive_warnings

    # 1. Predictive Slow-Bleed + Acceleration Spike
    now = datetime(2026, 12, 15, 15, 0, tzinfo=timezone.utc)
    hist = [
        {
            "message_id": "f1",
            "subject": "LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
            "summary": "LOW SUBMIT FIDELITY: 400 msgs | Deliv 98% | Ack 1% | Fail 1%",
            "category": "noc_watch",
            "processed_at": (now - timedelta(hours=3)).isoformat(),
        },
        {
            "message_id": "f2",
            "subject": "LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
            "summary": "LOW SUBMIT FIDELITY: 410 msgs | Deliv 86% | Ack 4% | Fail 10%",
            "category": "noc_watch",
            "processed_at": (now - timedelta(hours=2)).isoformat(),
        },
        {
            "message_id": "f3",
            "subject": "LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
            "summary": "LOW SUBMIT FIDELITY: 420 msgs | Deliv 71% | Ack 5% | Fail 24%",
            "category": "noc_act_now",
            "processed_at": (now - timedelta(hours=1)).isoformat(),
        },
    ]
    # Add 4 rapid alerts on Gekpenya-s13 in last 30m
    for idx in range(4):
        hist.append(
            {
                "message_id": f"g{idx}",
                "subject": "[CRITICAL] Gekpenya-s13 — Critical",
                "summary": "Load average spike",
                "category": "noc_act_now",
                "processed_at": (now - timedelta(minutes=25 - idx * 5)).isoformat(),
            }
        )
    warns = detect_predictive_warnings(hist, now=now)
    kinds = {w["kind"] for w in warns}
    assert "slow_bleed" in kinds
    assert "rate_spike" in kinds

    # 2. Thread Timeline + Teammate Replied + Owed Commitments + HTTP Endpoint Monitor
    db = Database(tmp_path / "v30.db")
    await db.connect()
    mail = FakeMailProvider()
    approvals = FakeApprovals()

    t_client = EmailMessage(
        id="thr_m1",
        thread_id="thr_grp_1",
        from_raw="Prerana <prerana@client.com>",
        from_email="prerana@client.com",
        from_name="Prerana",
        subject="PENDING DELIVERY OF SMS (SENDER: FirstBankGH)",
        body_text="@Alex please check this SMS delivery ASAP.",
        received_at=now - timedelta(minutes=15),
    )
    t_mate = EmailMessage(
        id="thr_m2",
        thread_id="thr_grp_1",
        from_raw="Maya Kofi <maya@company.example.com>",
        from_email="maya@company.example.com",
        from_name="Maya Kofi",
        subject="Re: PENDING DELIVERY OF SMS (SENDER: FirstBankGH)",
        body_text="Hi Prerana, I have pushed the queue and it is now delivered.",
        received_at=now - timedelta(minutes=4),
    )
    mail.messages_by_id[t_client.id] = t_client
    mail.messages_by_id[t_mate.id] = t_mate

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "v30.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        user_aliases="Alex,AlexM",
        api_enabled=True,
        api_auth_token="v30-token",
        groq_prompt_guard_enabled=False,
    )
    class NoopLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False
        async def build_targets(self):
            return []

    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=NoopLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    # Record commitment from @Alex ask
    await pipeline._maybe_record_commitment(t_client, is_vip=False)
    open_cmts = await db.list_open_commitments()
    assert len(open_cmts) == 1
    assert open_cmts[0]["kind"] == "mention"

    # Reconcile auto-closes when Alex replies in thread
    mail.user_replied_threads.add("thr_grp_1")
    assert await pipeline.reconcile_open_commitments() == 1
    assert len(await db.list_open_commitments()) == 0

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer v30-token"}
    with TestClient(app) as client:
        # Thread Timeline detects teammate Courage replied after thr_m1!
        th = client.get("/api/messages/thr_m1/thread", headers=hdrs)
        assert th.status_code == 200
        tjson = th.json()
        assert tjson["message_count"] == 2
        assert tjson["teammate_replied"]["replied"] is True
        assert tjson["teammate_replied"]["by"] == "Maya Kofi"

        # HTTP Endpoint Health Monitor: 200 -> 503 x2 (fires Outage Storm) -> 200 (recovers!)
        with respx.mock:
            route = respx.get("https://status.example.test/health").mock(
                side_effect=[
                    httpx.Response(200),
                    httpx.Response(503),
                    httpx.Response(503),
                    httpx.Response(200),
                ]
            )
            created = client.post(
                "/api/monitors",
                headers=hdrs,
                json={"name": "Portal API", "url": "https://status.example.test/health"},
            )
            assert created.status_code == 200
            assert created.json()["endpoint"]["last_status"] == "up"

            # Two failures trigger Outage Storm alert on 2nd failure
            client.post("/api/monitors/check", headers=hdrs)
            client.post("/api/monitors/check", headers=hdrs)
            assert any("ENDPOINT DOWN" in a for a in approvals.system_alerts)

            # Recovery fires ENDPOINT RECOVERED
            client.post("/api/monitors/check", headers=hdrs)
            assert any("ENDPOINT RECOVERED" in a for a in approvals.system_alerts)
            assert route.call_count == 4

    await db.close()


@pytest.mark.asyncio
async def test_v40_playbook_missions_correlator_dna_attachments_shield_and_ghosts(tmp_path: Path) -> None:
    """End-to-end verification of all 7 Karl Duet v4.0 superpowers."""
    db = Database(tmp_path / "v40.db")
    await db.connect()

    mail = FakeMailProvider()
    approvals = FakeApprovals()

    # Fake LLM that raises AllLLMProvidersExhaustedError to verify rock-solid deterministic fallbacks too
    class OfflineFallbackLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False

        async def generate_structured(self, **kwargs):
            from emailbot.llm.router import AllLLMProvidersExhaustedError

            raise AllLLMProvidersExhaustedError("offline_for_deterministic_test")

        async def build_targets(self):
            return []

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "v40.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        api_enabled=True,
        api_auth_token="v40-token",
        groq_prompt_guard_enabled=False,
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=OfflineFallbackLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    now = datetime.now(timezone.utc)

    # Seed Eric's Daily SMSC Report mention email (with a CSV attachment!)
    boss_msg = EmailMessage(
        id="boss_smsc_1",
        thread_id="thr_smsc_1",
        from_raw="Team Lead <lead@company.example.com>",
        from_email="lead@company.example.com",
        from_name="Team Lead",
        to_emails=["alex@company.example.com"],
        subject="Daily SMSC Report",
        body_text=(
            "Expected counts for deadend1 and 2, and smsboc_kannel1 and 2, should be more than 1.4 million. "
            "The SMSes were sent from the testbed server. @Alex please find out why the counts are lower."
        ),
        attachments=[
            {
                "attachment_id": "att_csv_1",
                "filename": "smsc_counts.csv",
                "mime_type": "text/csv",
                "size": 120,
            }
        ],
        received_at=now - timedelta(minutes=15),
    )
    mail.messages_by_id["boss_smsc_1"] = boss_msg
    mail.attachment_blobs = {
        "boss_smsc_1:att_csv_1": b"smsc,count,status\ndeadend1,11400,ERROR_LOW\nsmsboc_kannel1,230000,OK\n"
    }
    mail.sent_messages = [
        EmailMessage(
            id="sent_1",
            thread_id="t_s1",
            from_email="alex@company.example.com",
            to_emails=["lead@company.example.com"],
            subject="Re: Daily SMSC Report",
            body_text="Well noted Sir, checking the deadend1 logs now and will revert shortly.\n\nBest regards,\nKarl",
        ),
        EmailMessage(
            id="sent_2",
            thread_id="t_s2",
            from_email="alex@company.example.com",
            to_emails=["teammate@company.example.com"],
            subject="Re: Kannel bind",
            body_text="Hi Bash, please confirm if the testbed script finished running.\nThanks",
        ),
    ]

    # Seed correlated cascading alerts for Root-Cause Correlator (Gekpenya-s13 -> GTBank + Fidelity)
    await db.mark_processed(
        "cor_1", "tc1", "monitor@nalosolutions.com", "[CRITICAL] Gekpenya-s13 — Load average 25.65",
        "noc_act_now", "1 NOC Act now", "noc_act_now_notified", summary="High load on Gekpenya-s13",
    )
    await db.mark_processed(
        "cor_2", "tc2", "nalo-noc@nalovas.com", "LOW SUBMIT!!! - SMS DELIVERY REPORT - GTBANK",
        "noc_act_now", "1 NOC Act now", "noc_act_now_notified", summary="GTBank delivery dropped to 62%",
    )
    await db.mark_processed(
        "cor_3", "tc3", "nalo-noc@nalovas.com", "LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
        "noc_watch", "2 NOC Watch", "noc_watch_notified", summary="Fidelity delivery 70%",
    )

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer v40-token"}
    with TestClient(app) as client:
        # 1. 'What Do I Do Next?' Action Playbook + step check + Findings-to-Boss draft
        pb_res = client.get("/api/messages/boss_smsc_1/playbook", headers=hdrs)
        assert pb_res.status_code == 200
        pb = pb_res.json()
        assert "kannel" in pb["plain_english_goal"].lower() or "smsc" in pb["plain_english_goal"].lower()
        assert len(pb["steps"]) >= 3
        assert len(pb["safe_commands"]) >= 1

        step_id = pb["steps"][0]["id"]
        tog = client.post(
            "/api/messages/boss_smsc_1/playbook/step",
            headers=hdrs,
            json={"step_id": step_id, "done": True},
        )
        assert tog.status_code == 200
        assert tog.json()["steps"][0]["done"] is True

        upd = client.post(
            "/api/messages/boss_smsc_1/playbook/draft-update",
            headers=hdrs,
            json={"findings": "deadend1 bearerbox restarted at 2am and paused testbed feed"},
        )
        assert upd.status_code == 200
        assert "deadend1" in upd.json()["reply_text"].lower()

        # 2. Autonomous Watch Mission: Watch GTBank < 80% twice -> triggers on 2nd email
        m_res = client.post(
            "/api/missions",
            headers=hdrs,
            json={"instruction": "Watch GTBank for 4 hours; if delivery drops below 80% twice, fire Outage Storm"},
        )
        assert m_res.status_code == 200
        msn = m_res.json()["mission"]
        assert msn["trigger_type"] == "metric_threshold"
        assert msn["min_hits"] == 2

        gt1 = EmailMessage(
            id="gt_hit_1", thread_id="tgt1", from_email="nalo-noc@nalovas.com",
            subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - GTBANK",
            body_text="GTBank SMS delivery rate is 72.5% delivered.",
        )
        gt2 = EmailMessage(
            id="gt_hit_2", thread_id="tgt2", from_email="nalo-noc@nalovas.com",
            subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - GTBANK",
            body_text="GTBank SMS delivery rate is 68.0% delivered.",
        )
        await pipeline.process_message(gt1, now=now)
        await pipeline.process_message(gt2, now=now + timedelta(minutes=2))
        assert any("WATCH MISSION TRIGGERED" in a for a in approvals.system_alerts)

        # 3. Root-Cause Blast-Radius Correlator + 1-Tap RCA Post-Mortem
        cor_res = client.get("/api/correlations?hours=24", headers=hdrs)
        assert cor_res.status_code == 200
        clusters = cor_res.json()["items"]
        assert len(clusters) >= 1
        rca_res = client.get(f"/api/correlations/{clusters[0]['id']}/rca", headers=hdrs)
        assert rca_res.status_code == 200
        assert "INCIDENT RCA" in rca_res.json()["whatsapp_text"]

        # 4. Karl's Writing DNA Clone from Sent Mail
        dna_res = client.post("/api/writing-dna/learn", headers=hdrs)
        assert dna_res.status_code == 200
        assert dna_res.json()["sample_count"] == 2

        # 5. Attachment Brain (CSV parsed with error highlights)
        att_res = client.post("/api/messages/boss_smsc_1/attachments/analyze", headers=hdrs)
        assert att_res.status_code == 200
        att_items = att_res.json()["items"]
        assert len(att_items) == 1
        assert "ERROR_LOW" in att_items[0]["analysis"]["extracted_text"]

        # 6. Maintenance Shield suppresses alerts during an active window
        sh_res = client.post(
            "/api/ops-events",
            headers=hdrs,
            json={
                "kind": "maintenance",
                "title": "MTN Core Upgrade",
                "entity": "MTN",
                "starts_at": (now - timedelta(minutes=30)).isoformat(timespec="seconds"),
                "ends_at": (now + timedelta(hours=2)).isoformat(timespec="seconds"),
                "silence_alerts": True,
            },
        )
        assert sh_res.status_code == 200
        prev_alerts = len(approvals.noc_alerts)
        mtn_alert = EmailMessage(
            id="mtn_maint_1", thread_id="tm1", from_email="nalo-noc@nalovas.com",
            from_raw="ServiceMonitor <nalo-noc@nalovas.com>",
            subject="[CRITICAL] MTN SMPP Server Alert",
            body_text="MTN route experiencing planned switch reboot.",
        )
        await pipeline.process_message(mtn_alert, now=now)
        # Alert was logged but loud notification was suppressed by Maintenance Shield!
        assert len(approvals.noc_alerts) == prev_alerts

        # 7. Pre-Warmed 3-Option Ghost Drafts + 06:45 Pre-Shift 'Beat the Boss' Brief
        gh_res = client.get("/api/messages/boss_smsc_1/ghost-drafts", headers=hdrs)
        assert gh_res.status_code == 200
        assert len(gh_res.json()["options"]) == 3

        ps_res = client.get("/api/preshift-brief", headers=hdrs)
        assert ps_res.status_code == 200
        assert "Good morning Sir" in ps_res.json()["proactive_boss_update"]

    await db.close()


@pytest.mark.asyncio
async def test_auto_attachment_reading_fed_into_human_draft_prompts(tmp_path: Path) -> None:
    """Verify attached files (CSV/DOCX) are read automatically before AI drafts replies, while signature icons are skipped."""
    from emailbot.llm.models import DraftReplyResult, HumanTriageResult, LLMCallResult

    db = Database(tmp_path / "att_draft.db")
    await db.connect()

    mail = FakeMailProvider()
    approvals = FakeApprovals()
    captured_prompts: list[str] = []

    class CapturingLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False

        async def generate_structured(self, *, system_prompt: str, user_prompt: str, response_model, temperature: float = 0.2):
            captured_prompts.append(user_prompt)
            if response_model is HumanTriageResult:
                return LLMCallResult(
                    data=HumanTriageResult(
                        should_respond=True,
                        urgency="act_now",
                        matched_rule=None,
                        summary="Client reported HTTP 502 error in attached CSV.",
                        injection_detected=False,
                        key_points=["Check HTTP 502 on merchant WINBIG"],
                    ),
                    provider="groq",
                    model="test",
                    latency_ms=10,
                )
            return LLMCallResult(
                data=DraftReplyResult(
                    reply_text="Hi Team, checking the HTTP 502 failures for merchant WINBIG from your attached file now.",
                    confidence=0.95,
                    needs_human_review=True,
                    notes="Used attached CSV details directly",
                ),
                provider="groq",
                model="test",
                latency_ms=10,
            )

        async def build_targets(self):
            return []

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "att_draft.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        groq_prompt_guard_enabled=False,
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=CapturingLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    # Client email with empty-ish body ("see attached") + real CSV + tiny LinkedIn footer logo!
    client_msg = EmailMessage(
        id="client_att_1",
        thread_id="thr_ca_1",
        from_raw="Client Support <ops@firstbank.test>",
        from_email="ops@firstbank.test",
        from_name="Client Support",
        to_emails=["alex@company.example.com"],
        subject="Failed transactions — please see attached",
        body_text="Hi Team, please find attached the failed cases for your review.",
        attachments=[
            {
                "attachment_id": "sig_logo",
                "filename": "linkedin_logo.png",
                "mime_type": "image/png",
                "size": 1400,  # Tiny footer icon -> MUST be skipped!
            },
            {
                "attachment_id": "att_csv_real",
                "filename": "failed_cases.csv",
                "mime_type": "text/csv",
                "size": 240,
            },
        ],
    )
    mail.messages_by_id["client_att_1"] = client_msg
    mail.attachment_blobs = {
        "client_att_1:att_csv_real": b"merchant,http_code,status\nWINBIG,502,ERROR_GATEWAY\n",
    }

    outcome = await pipeline.process_message(client_msg)
    assert outcome == "human_draft_created"
    # Both triage AND draft prompts MUST contain the extracted CSV details and NOT the tiny signature logo!
    assert len(captured_prompts) == 2
    for p in captured_prompts:
        assert "[ATTACHED FILES CONTENT]" in p
        assert "WINBIG" in p
        assert "502" in p
        assert "linkedin_logo.png" not in p

    # Cached analysis is immediately available when opening the email in the Flutter reader!
    enriched = await pipeline.get_message_attachments("client_att_1", raw_attachments=client_msg.attachments)
    csv_item = next(x for x in enriched if x["filename"] == "failed_cases.csv")
    assert csv_item["analysis"] is not None
    assert "WINBIG" in csv_item["analysis"]["extracted_text"]

    await db.close()


@pytest.mark.asyncio
async def test_v50_memory_tribal_sla_reminders_eod_and_triage_deck(tmp_path: Path) -> None:
    """End-to-end verification of all 6 Karl Duet v5.0 Personal Jarvis superpowers."""
    db = Database(tmp_path / "v50.db")
    await db.connect()

    mail = FakeMailProvider()
    approvals = FakeApprovals()

    class FallbackLLM:
        async def check_prompt_guard(self, text: str) -> bool:
            return False

        async def generate_structured(self, **kwargs):
            from emailbot.llm.router import AllLLMProvidersExhaustedError

            raise AllLLMProvidersExhaustedError("offline_deterministic")

        async def build_targets(self):
            return []

    settings = Settings(
        _env_file=None,
        db_path=tmp_path / "v50.db",
        rules_path=tmp_path / "rules.yaml",
        user_email="alex@company.example.com",
        api_enabled=True,
        api_auth_token="v50-token",
        groq_prompt_guard_enabled=False,
    )
    pipeline = EmailPipeline(
        settings=settings,
        rules=load_rules(Path("config/rules.example.yaml")),
        db=db,
        mail=mail,
        llm=FallbackLLM(),  # type: ignore[arg-type]
        approvals=approvals,
    )

    now = datetime.now(timezone.utc)

    # Seed historical messages (>4h old) for Tribal Knowledge & Deja Vu detection
    old_iso = (now - timedelta(days=5)).isoformat(timespec="seconds")
    await db.conn.execute(
        """
        INSERT INTO processed_messages (message_id, thread_id, sender, subject, category, label_applied, action_taken, summary, processed_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            "old_bash_1", "thr_old_1", "Bash Adelaide <teammate@company.example.com>",
            "Re: Daily SMSC Report — deadend1 count drop", "human", "1 NOC Act now",
            "human_triaged", "Bash restarted testbed job for deadend1", old_iso,
        ),
    )
    await db.conn.commit()

    # Seed an overdue boss follow-up (65m silence!) for Boss SLA & Silence Radar
    from emailbot.db import FollowUpItem

    await db.create_followup(
        FollowUpItem(
            id="fu_boss_65m",
            thread_id="thr_boss_1",
            ack_message_id="ack_1",
            original_message_id="orig_boss_1",
            recipient="lead@company.example.com",
            subject="Daily SMSC Report — deadend1 count low",
            summary="Acknowledged 65m ago, waiting on findings.",
            acked_at=(now - timedelta(minutes=65)).isoformat(timespec="seconds"),
            remind_at=(now - timedelta(minutes=5)).isoformat(timespec="seconds"),
            status="open",
            reminded_count=0,
            updated_at=now.isoformat(timespec="seconds"),
        )
    )

    # Seed a current email for Deja Vu check
    mail.messages_by_id["cur_smsc_1"] = EmailMessage(
        id="cur_smsc_1",
        thread_id="thr_cur_1",
        from_raw="Team Lead <lead@company.example.com>",
        from_email="lead@company.example.com",
        from_name="Team Lead",
        subject="Daily SMSC Report — deadend1 counts",
        body_text="Please check deadend1 and testbed counts.",
        received_at=now,
    )

    app = create_api_app(settings, pipeline)
    hdrs = {"Authorization": "Bearer v50-token"}
    with TestClient(app) as client:
        # 1. Jarvis Memory Vault via Chat ('Remember that ...') AND REST CRUD
        chat_mem = client.post(
            "/api/chat",
            headers=hdrs,
            json={"message": "Remember that Bash owns the testbed server"},
        )
        assert chat_mem.status_code == 200
        assert "Memory Vault" in chat_mem.json()["answer"]

        mems = client.get("/api/memories", headers=hdrs).json()["items"]
        assert len(mems) == 1
        assert mems[0]["subject_key"] == "Bash"

        # 2. Personal Brain Dump & Timed Reminders via Chat ('Remind me ...') + due ping trigger
        chat_task = client.post(
            "/api/chat",
            headers=hdrs,
            json={"message": "Remind me in 30 minutes to check server logs"},
        )
        assert chat_task.status_code == 200
        assert "Personal Tasks" in chat_task.json()["answer"]

        # Create an immediately-due reminder and verify background ticker fires it
        past_due = (now - timedelta(minutes=2)).isoformat(timespec="seconds")
        t_res = client.post(
            "/api/tasks",
            headers=hdrs,
            json={"text": "Buy fiber data bundle", "remind_at": past_due},
        )
        assert t_res.status_code == 200
        fired = await pipeline.check_due_personal_tasks(now=now)
        assert fired == 1
        assert any("JARVIS REMINDER" in a for a in approvals.system_alerts)

        # 3. Auto-Mined NALO Tribal Knowledge & Deja Vu Incident Detector
        mined = client.post("/api/tribal/mine?days=30", headers=hdrs)
        assert mined.status_code == 200
        assert mined.json()["mined_topics"] >= 1

        dv = client.get("/api/messages/cur_smsc_1/deja-vu", headers=hdrs)
        assert dv.status_code == 200
        dv_json = dv.json()
        assert dv_json["has_deja_vu"] is True
        assert dv_json["past_count"] >= 1
        assert any("Bash" in o["owner_name"] for o in dv_json["likely_owners"])

        # 4. 'Don't Get Called Out' Boss SLA & Silence Radar + 1-Tap Interim Update
        sla_res = client.get("/api/sla-radar", headers=hdrs)
        assert sla_res.status_code == 200
        sla_json = sla_res.json()
        assert sla_json["overall_status"] == "red"
        assert sla_json["critical_count"] == 1

        esc_count = await pipeline.check_sla_silence_escalations(now=now)
        assert esc_count == 1
        assert any("BOSS SLA SILENCE WARNING" in a for a in approvals.system_alerts)

        interim = client.post("/api/sla-radar/fu_boss_65m/interim-draft", headers=hdrs)
        assert interim.status_code == 200
        assert "interim update" in interim.json()["reply_text"].lower()

        # 5. End-of-Day Wrap-Up
        eod = client.get("/api/eod-wrapup", headers=hdrs)
        assert eod.status_code == 200
        assert "END-OF-DAY WRAP-UP" in eod.json()["whatsapp_text"]

        # 6. One-Thumb Speed Triage Swipe Deck
        await db.mark_processed(
            "deck_vip_1", "td1", "lead@company.example.com", "Urgent SMSC Check",
            "vip", "1 NOC Act now", "vip_delayed_ack_queued", summary="Check deadend1 now",
        )
        deck = client.get("/api/triage-deck", headers=hdrs)
        assert deck.status_code == 200
        assert deck.json()["count"] >= 1
        assert deck.json()["items"][0]["message_id"] == "deck_vip_1"

    await db.close()


@pytest.mark.asyncio
async def test_local_stt_filler_scrubber_and_live_jarvis_world_tools(tmp_path: Path) -> None:
    """Verify disfluency scrubber ('errrrm', 'hmmmmm', stutters) + live time, Ghana weather, news, schedule planner."""
    from emailbot.engine.jarvis_tools import (
        answer_ghana_news,
        answer_live_time,
        answer_live_weather,
        is_news_query,
        is_schedule_plan_query,
        is_time_query,
        is_weather_query,
    )
    from emailbot.llm.voice import clean_spoken_transcript

    # 1. Filler word & stutter scrubber (ignores pauses, errrrm, hmmmmm, uh, um, stutters)
    assert clean_spoken_transcript("errrrrm... hmmmmm... what's the uh time?") == "What's the time?"
    assert clean_spoken_transcript("umm check check the deadend1 logs, errm please") == "Check the deadend1 logs, please"
    assert clean_spoken_transcript("Thank you.") == ""

    # 2. Intent detectors & Live Time
    assert is_time_query("what's the time right now")
    assert is_weather_query("is it gonna rain in Accra today?")
    assert is_news_query("tell me the trending news in ghana right now")
    assert is_schedule_plan_query("plan my schedule for tomorrow")
    # Ensure NOC outage storms don't falsely trigger weather!
    assert not is_weather_query("we have an outage storm on GTBank blast")

    t_ans = answer_live_time("what's the time in Accra")
    assert "Accra" in t_ans["answer"]

    # 3. Mocked Open-Meteo Ghana Rain/Weather & Ghana RSS News
    with respx.mock:
        respx.get(url__startswith="https://api.open-meteo.com/v1/forecast").mock(
            return_value=httpx.Response(
                200,
                json={
                    "current": {
                        "temperature_2m": 28.4,
                        "apparent_temperature": 31.0,
                        "relative_humidity_2m": 78,
                        "weather_code": 2,
                        "wind_speed_10m": 12.0,
                        "precipitation": 0.0,
                    },
                    "hourly": {
                        "time": ["2026-12-15T21:00", "2026-12-15T22:00", "2026-12-15T23:00"],
                        "precipitation_probability": [20, 65, 70],
                        "precipitation": [0.0, 1.2, 2.0],
                    },
                },
            )
        )
        w_ans = await answer_live_weather("is it going to rain in Accra?")
        assert "70%" in w_ans["answer"]
        assert "Accra" in w_ans["answer"]

        rss_xml = """<?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <item><title>Ghana Digital Infrastructure Expands in Accra - JoyOnline</title></item>
          <item><title>Black Stars Prepare for Upcoming Qualifier - CitiSports</title></item>
        </channel></rss>"""
        respx.get(url__startswith="https://news.google.com/rss").mock(
            return_value=httpx.Response(200, text=rss_xml)
        )
        n_ans = await answer_ghana_news("what is the trending news in ghana right now")
        assert "Ghana Digital Infrastructure" in n_ans["answer"]
        assert len(n_ans["highlights"]) == 2







