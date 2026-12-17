"""Tests for the Flutter-ready FastAPI REST & WebSocket API."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from emailbot.api import create_api_app
from emailbot.config import Settings, load_rules
from emailbot.db import Database, FollowUpItem, PendingAction, utc_now_iso
from emailbot.engine.pipeline import EmailPipeline
from emailbot.events import EventBus
from emailbot.llm.router import FreeLLMRouter
from tests.test_pipeline import FakeApprovals, FakeMailProvider, _mock_llm_factory


@pytest.mark.asyncio
async def test_api_fail_closed_auth_rest_endpoints_and_websocket(tmp_path: Path) -> None:
    db_file = tmp_path / "api_test.db"
    rules_file = tmp_path / "rules.yaml"
    rules = load_rules(Path("config/rules.example.yaml"))

    # 1. Fail-closed when API_AUTH_TOKEN is missing
    db = Database(db_file)
    await db.connect()
    try:
        no_tok_settings = Settings(
            db_path=db_file,
            rules_path=rules_file,
            api_enabled=True,
            api_auth_token="",
        )
        mail = FakeMailProvider()
        approvals = FakeApprovals()
        events = EventBus()
        pipeline = EmailPipeline(
            settings=no_tok_settings,
            rules=rules,
            db=db,
            mail=mail,
            llm=FreeLLMRouter(no_tok_settings, db),
            approvals=approvals,
            events=events,
        )
        app_unauth = create_api_app(no_tok_settings, pipeline)
        with TestClient(app_unauth) as client:
            assert client.get("/api/health").status_code == 200
            assert client.get("/api/status").status_code == 503

        # 2. Authenticated endpoints + rule hot-reload + WebSocket live events
        settings = Settings(
            user_email="alex@company.example.com",
            db_path=db_file,
            rules_path=rules_file,
            api_enabled=True,
            api_auth_token="super-secret-flutter-token",
            llm_provider_order="groq",
            groq_api_key="gsk_test",
            groq_models="openai/gpt-oss-20b",
        )
        pipeline.settings = settings
        pipeline.llm = FreeLLMRouter(settings, db)

        now_iso = utc_now_iso()
        await db.mark_processed("m1", "t1", "ServiceMonitor", "[CRITICAL] s13", "noc_act_now", "1 NOC Act now", "notified")
        mail.drafts["d_api"] = {"thread_id": "t_boss"}
        await db.create_pending_action(
            PendingAction(
                id="act_api_1",
                kind="approval_draft",
                message_id="m_boss",
                thread_id="t_boss",
                recipient="boss@nalosolutions.com",
                cc="",
                subject="Daily SMSC Report",
                draft_id="d_api",
                draft_body="Acknowledged, checking now.",
                original_summary="Check counts",
                rule_name="Boss",
                status="pending",
                send_after=None,
                expires_at=None,
                telegram_chat_id=None,
                telegram_message_id=None,
                rfc_message_id="",
                references="",
                vip_email="boss@nalosolutions.com",
                created_at=now_iso,
                updated_at=now_iso,
            )
        )
        await db.create_followup(
            FollowUpItem(
                id="fu_api_1",
                thread_id="t_boss",
                ack_message_id="sent_1",
                original_message_id="m_boss",
                recipient="boss@nalosolutions.com",
                subject="Daily SMSC Report",
                summary="Check counts",
                acked_at=now_iso,
                remind_at=now_iso,
                status="open",
                reminded_count=0,
                updated_at=now_iso,
            )
        )

        app = create_api_app(settings, pipeline)
        headers = {"Authorization": "Bearer super-secret-flutter-token"}

        with TestClient(app) as client:
            assert client.get("/api/status").status_code == 401
            assert client.get("/api/status", headers={"Authorization": "Bearer wrong"}).status_code == 401

            st = client.get("/api/status", headers=headers)
            assert st.status_code == 200
            assert st.json()["open_pending_count"] == 1
            assert st.json()["open_followup_count"] == 1

            inbox = client.get("/api/inbox?category=noc_act_now", headers=headers)
            assert inbox.status_code == 200
            assert inbox.json()["count"] == 1

            brief = client.get("/api/brief", headers=headers)
            assert brief.status_code == 200
            assert brief.json()["total_processed"] == 1

            # Pause & resume controls + Mark Read + runtime toggles
            assert client.post("/api/control/pause", json={"hours": 4}, headers=headers).json()["paused"] is True
            assert client.post("/api/control/resume", headers=headers).json()["paused"] is False
            tog = client.post(
                "/api/control/settings",
                json={"auto_mark_fyi_read": True},
                headers=headers,
            )
            assert tog.status_code == 200 and tog.json()["auto_mark_fyi_read"] is True
            mr = client.post(
                "/api/inbox/mark-read",
                json={"scope": "all_inbox"},
                headers=headers,
            )
            assert mr.status_code == 200 and mr.json()["marked_read"] == 42
            assert mail.marked_read_queries[-1] == "is:unread in:inbox"

            # Revise draft via raw: instruction and send
            rev = client.post(
                "/api/pending/act_api_1/revise",
                json={"instruction": "raw: Got it, checking SMSC counts right now."},
                headers=headers,
            )
            assert rev.status_code == 200
            assert rev.json()["action"]["draft_body"] == "Got it, checking SMSC counts right now."

            send_res = client.post("/api/pending/act_api_1/send", headers=headers)
            assert send_res.status_code == 200
            assert "d_api" in mail.sent_drafts

            # Follow-up snooze & done
            assert client.post("/api/followups/fu_api_1/snooze", json={"minutes": 45}, headers=headers).status_code == 200
            assert client.post("/api/followups/fu_api_1/done", headers=headers).status_code == 200
            assert client.get("/api/followups", headers=headers).json()["count"] == 0

            # Rules GET & PUT hot-reload
            r_get = client.get("/api/rules", headers=headers).json()
            r_get["persona"]["display_name"] = "Alex Updated"
            r_put = client.put("/api/rules", json=r_get, headers=headers)
            assert r_put.status_code == 200
            assert pipeline.rules.persona.display_name == "Alex Updated"
            assert rules_file.exists()

            # Claude Duet conversational /api/chat
            chat_json = (
                '{"answer":"There is 1 critical alert on s13 and 1 pending draft for Boss.",'
                '"suggested_action":"mark_fyi_watch_read",'
                '"suggested_action_label":"Clear FYI & Watch Unread",'
                '"highlights":["[CRITICAL] s13","Pending draft for boss@nalosolutions.com"]}'
            )
            factory, _ = _mock_llm_factory([chat_json])
            pipeline.llm = FreeLLMRouter(settings, db, client_factory=factory)
            chat_res = client.post(
                "/api/chat",
                json={"message": "Give me a quick status", "history": []},
                headers=headers,
            )
            assert chat_res.status_code == 200
            assert chat_res.json()["suggested_action"] == "mark_fyi_watch_read"
            assert len(chat_res.json()["highlights"]) == 2

            # LLM health
            lh = client.get("/api/llm/health", headers=headers)
            assert lh.status_code == 200
            assert lh.json()["targets"][0]["provider"] == "groq"

            # WebSocket live event stream
            with client.websocket_connect("/api/ws?token=super-secret-flutter-token") as ws:
                hello = ws.receive_json()
                assert hello["type"] == "connected"
                events.publish("noc_alert", {"tier": "act_now", "subject": "[CRITICAL] Test"})
                evt = ws.receive_json()
                assert evt["type"] == "noc_alert"
                assert evt["data"]["tier"] == "act_now"

            # A phone that lost its connection hears what it missed, once, and nothing it already had
            events.publish("monitor_down", {"name": "shop"})
            with client.websocket_connect(
                f"/api/ws?token=super-secret-flutter-token&ping=180&since={evt['id']}"
            ) as ws:
                assert ws.receive_json()["type"] == "connected"
                late = ws.receive_json()
                assert (late["type"], late["missed"]) == ("monitor_down", True)
                events.publish("draft_ready", {})
                assert ws.receive_json()["type"] == "draft_ready"

            # Big answers travel compressed
            big = client.get("/openapi.json", headers={"Accept-Encoding": "gzip"})
            assert big.status_code != 200 or big.headers["content-encoding"] == "gzip"
    finally:
        await db.close()
