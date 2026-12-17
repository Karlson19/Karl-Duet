"""Flutter-ready FastAPI REST & WebSocket API server.

Opt-in via API_ENABLED=true and fail-closed behind Bearer API_AUTH_TOKEN.
Shares the exact same Database, EmailPipeline, and EventBus in-process.
"""

from __future__ import annotations

import asyncio
import base64
import dataclasses
import hmac
import uuid
from collections.abc import Awaitable, Callable
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, WebSocket, WebSocketDisconnect, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from pydantic import BaseModel, Field

from emailbot import __version__
from emailbot.config import RulesConfig, Settings, save_rules
from emailbot.engine.pipeline import EmailPipeline, RevisionUnavailableError
from emailbot.connections.google import ConnectError, GoogleConnect
from emailbot.llm.router import AllLLMProvidersExhaustedError
from emailbot.llm.voice import VoiceTranscriptionError, transcribe_audio
from emailbot.logging_setup import get_logger
from emailbot.mail.report_formatter import format_structured_report
from emailbot.security.sanitizer import sanitize_email_content

log = get_logger(__name__)


class HoursRequest(BaseModel):
    hours: float | None = Field(default=None, ge=0.1, le=720)


class ReviseRequest(BaseModel):
    instruction: str = Field(min_length=1, max_length=2000)


class SnoozeRequest(BaseModel):
    minutes: int = Field(default=60, ge=5, le=1440)


class RuntimeTogglesRequest(BaseModel):
    vip_auto_ack_enabled: bool | None = None
    auto_archive_fyi: bool | None = None
    auto_mark_fyi_read: bool | None = None


class MarkReadRequest(BaseModel):
    scope: str = Field(default="all_inbox", pattern=r"^(all_inbox|fyi_only|fyi_and_watch|all_unread)$")


class ChatRequest(BaseModel):
    message: str = Field(min_length=1, max_length=2000)
    history: list[dict[str, str]] = Field(default_factory=list)
    on_screen: str = Field(default="", max_length=80)  # the app open on the phone, when it isn't ours
    can_operate: bool = False  # Jarvis hands are on, so the phone can work other apps
    overheard: bool = False  # said without the name in an open conversation: maybe for somebody else in the room


class DictationRequest(BaseModel):
    phrase: str = Field(min_length=1, max_length=2000)
    written: str = Field(default="", max_length=20000)
    title: str = Field(default="", max_length=200)
    named: bool = False


class PhoneStepRequest(BaseModel):
    goal: str = Field(min_length=1, max_length=1200)
    app: str = Field(default="", max_length=80)
    screen: list[dict[str, Any]] = Field(default_factory=list, max_length=200)
    history: list[str] = Field(default_factory=list, max_length=60)
    user_said: list[str] = Field(default_factory=list, max_length=20)
    installed: list[str] = Field(default_factory=list, max_length=200)


class SimulateVipRequest(BaseModel):
    delayed: bool = True


class ShiftModeRequest(BaseModel):
    mode: str = Field(pattern=r"^(on_shift|night_watch|off_shift|pto)$")


class RunbookNoteRequest(BaseModel):
    id: str | None = None
    keyword: str = Field(min_length=2, max_length=120)
    title: str = Field(min_length=2, max_length=140)
    steps: str = Field(min_length=2, max_length=3000)
    reply_template: str = Field(default="", max_length=2000)


class MagicReplyRequest(BaseModel):
    notes: str = Field(min_length=2, max_length=1500)
    tone: str = Field(default="professional", pattern=r"^(professional|brief|boss)$")


class DirectReplyRequest(BaseModel):
    body_text: str = Field(min_length=1, max_length=8000)
    mode: str = Field(default="draft", pattern=r"^(draft|send)$")
    to_override: str | None = None
    cc: list[str] | None = Field(default=None, max_length=20)  # None: everybody already on the mail


class TodayItemRequest(BaseModel):
    id: str = Field(min_length=3, max_length=2000)
    undo: bool = False
    hours: float = Field(default=3, ge=0, le=24 * 14)


class StartRequest(BaseModel):
    notes: str = Field(default="", max_length=2000)


class ForwardRequest(BaseModel):
    to_email: str = Field(min_length=3, max_length=200)
    note: str = Field(default="", max_length=2000)


class QuickReadRequest(BaseModel):
    archive: bool = False


class QuickSnoozeRequest(BaseModel):
    minutes: int = Field(default=30, ge=5, le=1440)
    subject: str = ""
    sender: str = ""


class RuleProposeRequest(BaseModel):
    instruction: str = Field(min_length=4, max_length=1200)


class RuleApplyRequest(BaseModel):
    proposal: dict[str, Any]


class EscalationRouteRequest(BaseModel):
    id: str | None = None
    team_name: str = Field(min_length=2, max_length=80)
    keywords: str = Field(min_length=2, max_length=400)
    email: str = Field(default="", max_length=200)
    whatsapp_group: str = Field(default="", max_length=100)
    note_template: str = Field(default="", max_length=500)


class MonitorEndpointRequest(BaseModel):
    id: str | None = None
    name: str = Field(min_length=2, max_length=80)
    url: str = Field(min_length=8, max_length=400)
    method: str = Field(default="GET", pattern=r"^(GET|HEAD|get|head)$")
    expected_status: int = Field(default=200, ge=100, le=599)
    enabled: bool = True


class ConnectStartRequest(BaseModel):
    redirect_uri: str = Field(min_length=10, max_length=200)


class ConnectFinishRequest(BaseModel):
    state: str = Field(min_length=8, max_length=200)
    code: str | None = Field(default=None, max_length=2000)
    error: str | None = Field(default=None, max_length=200)


class ICalConnectRequest(BaseModel):
    url: str = Field(min_length=12, max_length=1200)


class PlaybookStepToggleRequest(BaseModel):
    step_id: str = Field(min_length=1, max_length=40)
    done: bool


class PlaybookFindingsRequest(BaseModel):
    findings: str = Field(min_length=2, max_length=2000)


class WatchMissionRequest(BaseModel):
    instruction: str = Field(min_length=4, max_length=600)
    thread_id: str = ""
    sender_hint: str = ""
    subject_hint: str = ""


class WritingDnaToggleRequest(BaseModel):
    enabled: bool


class OpsEventRequest(BaseModel):
    kind: str = Field(default="maintenance", pattern=r"^(maintenance|deadline|freeze)$")
    title: str = Field(min_length=2, max_length=120)
    entity: str = Field(default="General", max_length=60)
    starts_at: str = Field(min_length=10, max_length=40)
    ends_at: str = Field(min_length=10, max_length=40)
    silence_alerts: bool = True
    notes: str = Field(default="", max_length=400)


class MemoryCreateRequest(BaseModel):
    content: str = Field(min_length=3, max_length=500)
    category: str = Field(default="", max_length=30)
    subject_key: str = Field(default="", max_length=50)


class PersonalTaskRequest(BaseModel):
    text: str = Field(min_length=2, max_length=400)
    priority: str | None = None
    category: str | None = None
    remind_at: str | None = None


class PersonalTaskCompleteRequest(BaseModel):
    done: bool = True


def _token_matches(expected: str, provided: str | None) -> bool:
    if not expected or not provided:
        return False
    return hmac.compare_digest(expected.encode("utf-8"), provided.encode("utf-8"))


def create_api_app(
    settings: Settings,
    pipeline: EmailPipeline,
    *,
    poll_callback: Callable[[], Awaitable[int]] | None = None,
) -> FastAPI:
    """Build the FastAPI application bound to a live EmailPipeline."""
    app = FastAPI(
        title="EmailBot API",
        version=__version__,
        description="Self-hosted NOC triage & VIP auto-ack backend API for Flutter / mobile clients.",
    )

    app.add_middleware(GZipMiddleware, minimum_size=800)  # the phone is often on mobile data
    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    async def require_auth(authorization: str | None = Header(default=None)) -> None:
        if not settings.api_auth_token:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="API_AUTH_TOKEN is not configured; refusing unauthenticated requests.",
            )
        token = ""
        if authorization and authorization.lower().startswith("bearer "):
            token = authorization[7:].strip()
        if not _token_matches(settings.api_auth_token, token):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid or missing Bearer token.",
            )

    @app.get("/api/health")
    async def health() -> dict[str, Any]:
        return {"status": "ok", "version": __version__}

    @app.get("/api/status", dependencies=[Depends(require_auth)])
    async def get_status() -> dict[str, Any]:
        paused = await pipeline.is_paused()
        watch_quiet = await pipeline.is_watch_quiet()
        shift_mode = await pipeline.get_shift_mode()
        metrics = await pipeline.db.get_today_metrics()
        cooldowns = await pipeline.db.list_active_cooldowns()
        open_pending = await pipeline.db.list_open_pending_actions()
        open_followups = await pipeline.db.list_open_followups()
        incidents = await pipeline.get_live_incidents(hours=24)
        active_inc = sum(1 for i in incidents if i["status"] == "active")
        return {
            "version": __version__,
            "user_email": settings.user_email,
            "vip_auto_ack_enabled": settings.vip_auto_ack_enabled,
            "auto_archive_fyi": settings.auto_archive_fyi,
            "auto_mark_fyi_read": settings.auto_mark_fyi_read,
            "dry_run": settings.dry_run,
            "poll_interval_seconds": settings.poll_interval_seconds,
            "paused": paused,
            "watch_quiet": watch_quiet,
            "shift_mode": shift_mode,
            "active_incident_count": active_inc,
            "open_pending_count": len(open_pending),
            "open_followup_count": len(open_followups),
            "ws_clients": pipeline.events.subscriber_count,
            "today_metrics": metrics,
            "active_cooldowns": cooldowns,
        }

    @app.get("/api/messages/{message_id}", dependencies=[Depends(require_auth)])
    async def get_message_detail(message_id: str) -> dict[str, Any]:
        if message_id.startswith("sim_"):
            clean_body = (
                "Expected counts for deadend1 and 2, and smsboc_kannel1 and 2, should be more than 1.4 million.\n\n"
                "@OnCall please find out why the counts here on the report are lower. "
                "Please acknowledge this email as soon as you see it before you start working on it."
            )
            subj = "Re: Daily SMSC Report [SIMULATED TEST]"
            ctx = await pipeline.get_message_context(message_id, subject=subj, clean_body=clean_body)
            report = format_structured_report(
                subject=subj, body_text=clean_body, body_html="", clean_body=clean_body
            )
            esc = await pipeline.get_suggested_escalation(
                subject=subj,
                clean_body=clean_body,
                entities=ctx["entities"],
                whatsapp_text=report["whatsapp_text"],
            )
            return {
                "id": message_id,
                "from": "Team Lead <lead@company.example.com>",
                "from_name": "Team Lead",
                "from_email": "lead@company.example.com",
                "to": [settings.user_email],
                "cc": [],
                "subject": subj,
                "received_at": "",
                "labels": ["INBOX", settings.label_act_now],
                "attachments": [],
                "clean_body": clean_body,
                "suggested_escalation": esc,
                **ctx,
                **report,
            }
        msg = await pipeline.mail.get_message(message_id)
        if msg is None:
            raise HTTPException(status_code=404, detail="Message not found in mailbox.")
        san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=8000)
        clean_body = san.text or msg.snippet
        ctx = await pipeline.get_message_context(msg.id, subject=msg.subject, clean_body=clean_body)
        received_iso = msg.received_at.isoformat(timespec="seconds")
        report = format_structured_report(
            subject=msg.subject,
            body_text=msg.body_text,
            body_html=msg.body_html,
            clean_body=clean_body,
            received_at=received_iso,
        )
        esc = await pipeline.get_suggested_escalation(
            subject=msg.subject,
            clean_body=clean_body,
            entities=ctx["entities"],
            whatsapp_text=report["whatsapp_text"],
        )
        enriched_atts = await pipeline.get_message_attachments(msg.id, raw_attachments=msg.attachments)
        return {
            "id": msg.id,
            "thread_id": msg.thread_id,
            "from": msg.from_raw or msg.from_email,
            "from_name": msg.from_name,
            "from_email": msg.from_email,
            "to": msg.to_emails,
            "cc": msg.cc_emails,
            "subject": msg.subject,
            "received_at": received_iso,
            "labels": msg.labels,
            "attachments": enriched_atts,
            "clean_body": clean_body,
            "suggested_escalation": esc,
            **ctx,
            **report,
        }

    @app.get("/api/messages/{message_id}/whatsapp", dependencies=[Depends(require_auth)])
    async def get_message_whatsapp(message_id: str) -> dict[str, Any]:
        detail = await get_message_detail(message_id)
        return {
            "id": message_id,
            "whatsapp_text": detail.get("whatsapp_text", detail.get("clean_body", "")),
            "is_structured_report": detail.get("is_structured_report", False),
        }

    @app.post("/api/poll", dependencies=[Depends(require_auth)])
    async def trigger_poll() -> dict[str, Any]:
        if poll_callback is None:
            return {"processed": 0, "status": "poller_not_bound"}
        count = await poll_callback()
        return {"processed": count, "status": "ok"}

    @app.post("/api/control/settings", dependencies=[Depends(require_auth)])
    async def update_toggles(body: RuntimeTogglesRequest) -> dict[str, Any]:
        return await pipeline.update_runtime_toggles(
            vip_auto_ack_enabled=body.vip_auto_ack_enabled,
            auto_archive_fyi=body.auto_archive_fyi,
            auto_mark_fyi_read=body.auto_mark_fyi_read,
        )

    @app.post("/api/inbox/mark-read", dependencies=[Depends(require_auth)])
    async def mark_inbox_read(body: MarkReadRequest | None = None) -> dict[str, Any]:
        scope = body.scope if body else "all_inbox"
        count = await pipeline.mark_inbox_read(scope=scope)
        return {"scope": scope, "marked_read": count}

    @app.post("/api/chat", dependencies=[Depends(require_auth)])
    async def chat_with_agent(body: ChatRequest) -> dict[str, Any]:
        try:
            return await pipeline.chat_with_agent(
                body.message, history=body.history, on_screen=body.on_screen, can_operate=body.can_operate,
                overheard=body.overheard,
            )
        except AllLLMProvidersExhaustedError:
            return {
                "answer": "My AI has used up its free minutes for the moment. Ask me again in a minute. "
                "Calls, messages, opening apps and typing still work.",
                "highlights": [], "suggested_action": "none", "suggested_action_label": "", "device_action": None,
            }

    @app.post("/api/dictation/decide", dependencies=[Depends(require_auth)])
    async def decide_dictation(body: DictationRequest) -> dict[str, Any]:
        steps = await pipeline.decide_dictation(
            body.phrase, written=body.written, title=body.title, named=body.named
        )
        return {"steps": steps}

    @app.post("/api/phone/step", dependencies=[Depends(require_auth)])
    async def phone_step(body: PhoneStepRequest) -> dict[str, Any]:
        try:
            return await pipeline.next_phone_step(
                goal=body.goal, app=body.app, screen=body.screen, history=body.history,
                user_said=body.user_said, installed=body.installed,
            )
        except AllLLMProvidersExhaustedError as exc:
            raise HTTPException(status_code=503, detail="No AI provider answered.") from exc

    @app.post("/api/test/simulate-vip", dependencies=[Depends(require_auth)])
    async def simulate_vip(body: SimulateVipRequest | None = None) -> dict[str, Any]:
        action = await pipeline.create_demo_vip_action(delayed=(body.delayed if body else True))
        return {"action": dataclasses.asdict(action)}

    @app.get("/api/inbox", dependencies=[Depends(require_auth)])
    async def list_inbox(
        category: str | None = Query(default=None),
        limit: int = Query(default=50, ge=1, le=200),
    ) -> dict[str, Any]:
        items = await pipeline.db.list_processed_messages(category=category, limit=limit)
        return {"items": items, "count": len(items)}

    @app.get("/api/pending", dependencies=[Depends(require_auth)])
    async def list_pending(kind: str | None = Query(default=None)) -> dict[str, Any]:
        items = await pipeline.db.list_open_pending_actions(kind=kind)
        return {"items": [dataclasses.asdict(a) for a in items], "count": len(items)}

    @app.post("/api/pending/{action_id}/send", dependencies=[Depends(require_auth)])
    async def send_pending(action_id: str) -> dict[str, Any]:
        msg = await pipeline.approve_and_send(action_id)
        if msg == "Action not found.":
            raise HTTPException(status_code=404, detail=msg)
        return {"message": msg}

    @app.post("/api/pending/{action_id}/cancel", dependencies=[Depends(require_auth)])
    async def cancel_pending(action_id: str) -> dict[str, Any]:
        msg = await pipeline.cancel_or_keep_draft(action_id)
        if msg == "Action not found.":
            raise HTTPException(status_code=404, detail=msg)
        return {"message": msg}

    @app.post("/api/pending/{action_id}/discard", dependencies=[Depends(require_auth)])
    async def discard_pending(action_id: str) -> dict[str, Any]:
        msg = await pipeline.discard_action(action_id)
        if msg == "Action not found.":
            raise HTTPException(status_code=404, detail=msg)
        return {"message": msg}

    @app.post("/api/pending/{action_id}/revise", dependencies=[Depends(require_auth)])
    async def revise_pending(action_id: str, body: ReviseRequest) -> dict[str, Any]:
        ok, msg = await pipeline.begin_edit(action_id)
        if not ok:
            raise HTTPException(status_code=404 if "not found" in msg.lower() else 409, detail=msg)
        try:
            updated = await pipeline.apply_edit_instruction(action_id, body.instruction)
        except RevisionUnavailableError as exc:
            raise HTTPException(status_code=503, detail=str(exc))
        if not updated:
            raise HTTPException(status_code=409, detail="Failed to apply revision.")
        return {"action": dataclasses.asdict(updated)}

    @app.get("/api/followups", dependencies=[Depends(require_auth)])
    async def list_followups() -> dict[str, Any]:
        items = await pipeline.db.list_open_followups()
        return {"items": [dataclasses.asdict(f) for f in items], "count": len(items)}

    @app.post("/api/followups/{followup_id}/done", dependencies=[Depends(require_auth)])
    async def mark_followup_done(followup_id: str) -> dict[str, Any]:
        msg = await pipeline.mark_followup_done(followup_id)
        if "not found" in msg.lower():
            raise HTTPException(status_code=404, detail=msg)
        return {"message": msg}

    @app.post("/api/followups/{followup_id}/snooze", dependencies=[Depends(require_auth)])
    async def snooze_followup(followup_id: str, body: SnoozeRequest) -> dict[str, Any]:
        msg = await pipeline.snooze_followup(followup_id, minutes=body.minutes)
        if "not found" in msg.lower():
            raise HTTPException(status_code=404, detail=msg)
        return {"message": msg}

    @app.get("/api/brief", dependencies=[Depends(require_auth)])
    async def get_brief(
        lookback_hours: int | None = Query(default=None, ge=1, le=72),
    ) -> dict[str, Any]:
        brief = await pipeline.generate_morning_brief(lookback_hours=lookback_hours)
        out = brief.to_dict()
        out["html_text"] = brief.html_text
        return out

    @app.post("/api/control/pause", dependencies=[Depends(require_auth)])
    async def pause_bot(body: HoursRequest | None = None) -> dict[str, Any]:
        desc = await pipeline.set_paused(body.hours if body else None)
        pipeline.events.publish("control_changed", {"paused": True, "detail": desc})
        return {"paused": True, "detail": desc}

    @app.post("/api/control/resume", dependencies=[Depends(require_auth)])
    async def resume_bot() -> dict[str, Any]:
        await pipeline.resume()
        pipeline.events.publish("control_changed", {"paused": False})
        return {"paused": False}

    @app.post("/api/control/quiet", dependencies=[Depends(require_auth)])
    async def quiet_watch(body: HoursRequest | None = None) -> dict[str, Any]:
        desc = await pipeline.set_watch_quiet(body.hours if body else None)
        pipeline.events.publish("control_changed", {"watch_quiet": True, "detail": desc})
        return {"watch_quiet": True, "detail": desc}

    @app.post("/api/control/unquiet", dependencies=[Depends(require_auth)])
    async def unquiet_watch() -> dict[str, Any]:
        await pipeline.unquiet_watch()
        pipeline.events.publish("control_changed", {"watch_quiet": False})
        return {"watch_quiet": False}

    @app.get("/api/rules", dependencies=[Depends(require_auth)])
    async def get_rules() -> dict[str, Any]:
        return pipeline.rules.model_dump(mode="python")

    @app.put("/api/rules", dependencies=[Depends(require_auth)])
    async def update_rules(new_rules: RulesConfig) -> dict[str, Any]:
        save_rules(settings.rules_path, new_rules)
        pipeline.reload_rules(new_rules)
        return {"status": "saved", "rules": new_rules.model_dump(mode="python")}

    @app.get("/api/llm/health", dependencies=[Depends(require_auth)])
    async def llm_health() -> dict[str, Any]:
        targets = await pipeline.llm.build_targets()
        cooldowns = await pipeline.db.list_active_cooldowns()
        metrics = await pipeline.db.get_today_metrics()
        return {
            "provider_order": settings.provider_order_list(),
            "privacy_mode": settings.llm_privacy_mode,
            "targets": [
                {"provider": t.provider, "model": t.model, "account": t.account, "key": t.key}
                for t in targets
            ],
            "active_cooldowns": cooldowns,
            "today_provider_calls": {
                k.replace("llm_provider:", ""): v
                for k, v in metrics.items()
                if k.startswith("llm_provider:")
            },
        }

    # --- Connections (one-tap Google Calendar, ...) ---
    google_connect = GoogleConnect(settings, pipeline.db, pipeline.calendar)

    @app.get("/api/connections", dependencies=[Depends(require_auth)])
    async def list_connections() -> dict[str, Any]:
        return await google_connect.status()

    @app.post("/api/connections/{connector_id}/start", dependencies=[Depends(require_auth)])
    async def start_connection(connector_id: str, body: ConnectStartRequest) -> dict[str, Any]:
        try:
            return await google_connect.start(connector_id, body.redirect_uri)
        except ConnectError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/connections/finish", dependencies=[Depends(require_auth)])
    async def finish_connection(body: ConnectFinishRequest) -> dict[str, Any]:
        try:
            return await google_connect.finish(body.state, code=body.code, error=body.error)
        except ConnectError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/connections/ical", dependencies=[Depends(require_auth)])
    async def save_ical_connection(body: ICalConnectRequest) -> dict[str, Any]:
        if pipeline.calendar is None:
            raise HTTPException(status_code=503, detail="Calendar service is not initialized.")
        try:
            upcoming = await pipeline.calendar.set_ical_url(body.url)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except Exception as exc:
            raise HTTPException(
                status_code=400,
                detail="Could not fetch that iCal link. Double-check the secret iCal URL and try again.",
            ) from exc
        status = await google_connect.status()
        status["upcoming_7d_count"] = upcoming
        return status

    @app.delete("/api/connections/ical", dependencies=[Depends(require_auth)])
    async def delete_ical_connection() -> dict[str, Any]:
        if pipeline.calendar is not None:
            await pipeline.calendar.clear_ical_url()
        return await google_connect.status()

    @app.get("/api/calendar/agenda", dependencies=[Depends(require_auth)])
    async def calendar_agenda(days: int = Query(default=2, ge=1, le=14)) -> dict[str, Any]:
        connected = pipeline.calendar is not None and await pipeline.calendar.is_any_connected()
        return {"connected": connected, "items": await pipeline.calendar_agenda(days=days) if connected else []}

    @app.get("/api/audit", dependencies=[Depends(require_auth)])
    async def list_audit(limit: int = Query(default=50, ge=1, le=200)) -> dict[str, Any]:
        items = await pipeline.db.list_recent_audit(limit=limit)
        return {"items": items, "count": len(items)}

    # --- Karl Duet v2.0 Power-Up Endpoints ---

    @app.post("/api/voice/transcribe", dependencies=[Depends(require_auth)])
    async def transcribe_voice(
        request: Request,
        x_audio_filename: str | None = Header(default=None),
    ) -> dict[str, Any]:
        """Accept raw audio bytes OR JSON {audio_b64, filename} and transcribe locally (faster-whisper)."""
        ct = (request.headers.get("content-type") or "").lower()
        if "application/json" in ct:
            payload = await request.json()
            raw_b64 = str(payload.get("audio_b64") or "")
            try:
                audio_bytes = base64.b64decode(raw_b64)
            except Exception as exc:
                raise HTTPException(status_code=400, detail=f"Invalid base64 audio: {exc}")
            filename = str(payload.get("filename") or "voice.m4a")
        else:
            audio_bytes = await request.body()
            filename = x_audio_filename or "voice.m4a"

        if len(audio_bytes) > 12 * 1024 * 1024:
            raise HTTPException(status_code=413, detail="Audio clip too large (max 12MB).")

        try:
            return await transcribe_audio(
                audio_bytes, filename=filename, vocabulary=await pipeline.speech_vocabulary()
            )
        except VoiceTranscriptionError as exc:
            raise HTTPException(status_code=503, detail=str(exc))

    @app.get("/api/voice/vocabulary", dependencies=[Depends(require_auth)])
    async def voice_vocabulary() -> dict[str, Any]:
        """Names the phone's own recognizer should expect."""
        return {"terms": await pipeline.speech_vocabulary()}

    @app.get("/api/incidents", dependencies=[Depends(require_auth)])
    async def list_incidents(hours: int = Query(default=24, ge=1, le=168)) -> dict[str, Any]:
        items = await pipeline.get_live_incidents(hours=hours)
        return {
            "items": items,
            "count": len(items),
            "active_count": sum(1 for i in items if i["status"] == "active"),
            "degraded_count": sum(1 for i in items if i["status"] == "degraded"),
            "recovered_count": sum(1 for i in items if i["status"] in {"recovered", "resolved"}),
        }

    @app.post("/api/incidents/{incident_key:path}/resolve", dependencies=[Depends(require_auth)])
    async def resolve_incident(incident_key: str) -> dict[str, Any]:
        return await pipeline.resolve_incident(incident_key)

    @app.get("/api/handover", dependencies=[Depends(require_auth)])
    async def get_handover(hours: int = Query(default=12, ge=1, le=72)) -> dict[str, Any]:
        return await pipeline.get_shift_handover(hours=hours)

    @app.get("/api/analytics", dependencies=[Depends(require_auth)])
    async def get_analytics(days: int = Query(default=7, ge=1, le=30)) -> dict[str, Any]:
        return await pipeline.get_analytics(days=days)

    @app.get("/api/control/shift", dependencies=[Depends(require_auth)])
    async def get_shift() -> dict[str, Any]:
        return {"shift_mode": await pipeline.get_shift_mode()}

    @app.post("/api/control/shift", dependencies=[Depends(require_auth)])
    async def set_shift(body: ShiftModeRequest) -> dict[str, Any]:
        return await pipeline.set_shift_mode(body.mode)

    @app.get("/api/catchup", dependencies=[Depends(require_auth)])
    async def get_catchup(hours: int = Query(default=8, ge=1, le=72)) -> dict[str, Any]:
        return await pipeline.get_catchup_brief(fallback_hours=hours)

    @app.get("/api/runbook", dependencies=[Depends(require_auth)])
    async def list_runbook() -> dict[str, Any]:
        items = await pipeline.db.list_runbook_notes()
        return {"items": items, "count": len(items)}

    @app.post("/api/runbook", dependencies=[Depends(require_auth)])
    async def save_runbook(body: RunbookNoteRequest) -> dict[str, Any]:
        nid = (body.id or "").strip() or f"rb_{uuid.uuid4().hex[:8]}"
        note = await pipeline.db.upsert_runbook_note(
            note_id=nid,
            keyword=body.keyword,
            title=body.title,
            steps=body.steps,
            reply_template=body.reply_template,
        )
        return {"note": note}

    @app.delete("/api/runbook/{note_id}", dependencies=[Depends(require_auth)])
    async def remove_runbook(note_id: str) -> dict[str, Any]:
        ok = await pipeline.db.delete_runbook_note(note_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Runbook note not found.")
        return {"deleted": True, "id": note_id}

    @app.post("/api/messages/{message_id}/magic-reply", dependencies=[Depends(require_auth)])
    async def magic_reply(message_id: str, body: MagicReplyRequest) -> dict[str, Any]:
        try:
            return await pipeline.generate_magic_reply(
                message_id, rough_notes=body.notes, tone=body.tone
            )
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.post("/api/messages/{message_id}/reply", dependencies=[Depends(require_auth)])
    async def direct_reply(message_id: str, body: DirectReplyRequest) -> dict[str, Any]:
        try:
            return await pipeline.send_or_draft_direct_reply(
                message_id,
                body_text=body.body_text,
                mode=body.mode,
                to_override=body.to_override,
                cc=body.cc,
            )
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    # --- Today and Mail ---

    @app.get("/api/today", dependencies=[Depends(require_auth)])
    async def today() -> dict[str, Any]:
        return await pipeline.today.brief()

    @app.post("/api/today/done", dependencies=[Depends(require_auth)])
    async def today_done(body: TodayItemRequest) -> dict[str, Any]:
        try:
            await pipeline.today.done(body.id, undo=body.undo)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))
        return {"status": "open" if body.undo else "done"}

    @app.post("/api/today/snooze", dependencies=[Depends(require_auth)])
    async def today_snooze(body: TodayItemRequest) -> dict[str, Any]:
        try:
            return {"until": await pipeline.today.snooze(body.id, 0 if body.undo else body.hours)}
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/conversations", dependencies=[Depends(require_auth)])
    async def conversations(
        view: str = Query(default="yours", pattern=r"^(yours|clients|waiting|all)$"),
        q: str = Query(default="", max_length=120),
        limit: int = Query(default=60, ge=1, le=200),
    ) -> dict[str, Any]:
        return await pipeline.desk.listing(view, search=q.strip(), limit=limit)

    @app.get("/api/conversations/{thread_id}", dependencies=[Depends(require_auth)])
    async def conversation(thread_id: str) -> dict[str, Any]:
        try:
            return await pipeline.desk.detail(thread_id)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.post("/api/conversations/{thread_id}/start", dependencies=[Depends(require_auth)])
    async def start_reply(thread_id: str, body: StartRequest) -> dict[str, Any]:
        """Writes the reply and reports back. It is sent only after the user approves it."""
        try:
            action, missing = await pipeline.desk.draft_for(thread_id, notes=body.notes.strip())
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))
        except AllLLMProvidersExhaustedError:
            raise HTTPException(status_code=503, detail="No AI service answered. Try again in a minute.")
        return {"action": dataclasses.asdict(action), "missing": missing}

    @app.post("/api/messages/{message_id}/forward", dependencies=[Depends(require_auth)])
    async def forward_message(message_id: str, body: ForwardRequest) -> dict[str, Any]:
        try:
            return await pipeline.forward_to_colleague(
                message_id, to_email=body.to_email, note=body.note
            )
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.post("/api/messages/{message_id}/mark-read", dependencies=[Depends(require_auth)])
    async def quick_mark_read(message_id: str, body: QuickReadRequest | None = None) -> dict[str, Any]:
        return await pipeline.quick_mark_read(
            message_id, archive=(body.archive if body else False)
        )

    @app.post("/api/messages/{message_id}/snooze", dependencies=[Depends(require_auth)])
    async def quick_snooze(message_id: str, body: QuickSnoozeRequest | None = None) -> dict[str, Any]:
        req = body or QuickSnoozeRequest()
        item = await pipeline.quick_snooze_message(
            message_id, minutes=req.minutes, subject=req.subject, sender=req.sender
        )
        return {"followup": dataclasses.asdict(item)}

    @app.get("/api/gmail/search", dependencies=[Depends(require_auth)])
    async def search_gmail(
        q: str = Query(min_length=1, max_length=200),
        limit: int = Query(default=25, ge=1, le=50),
    ) -> dict[str, Any]:
        msgs = await pipeline.mail.search_messages(q, max_results=limit)
        items = [
            {
                "message_id": m.id,
                "thread_id": m.thread_id,
                "sender": m.from_raw or m.from_email,
                "subject": m.subject,
                "snippet": m.snippet,
                "labels": m.labels,
                "received_at": m.received_at.isoformat(timespec="seconds"),
            }
            for m in msgs
        ]
        return {"query": q, "items": items, "count": len(items)}

    # --- v2.1 Endpoints: Live Blasts, Weekly Digest, Plain-English Rule Builder, Escalations ---

    @app.get("/api/blasts", dependencies=[Depends(require_auth)])
    async def list_blasts(hours: int = Query(default=24, ge=1, le=168)) -> dict[str, Any]:
        items = await pipeline.get_live_blasts(hours=hours)
        return {
            "items": items,
            "count": len(items),
            "stalled_count": sum(1 for b in items if b["status"] == "stalled"),
        }

    @app.get("/api/weekly-digest", dependencies=[Depends(require_auth)])
    async def get_weekly_digest(days: int = Query(default=7, ge=1, le=30)) -> dict[str, Any]:
        return await pipeline.get_weekly_digest(days=days)

    @app.post("/api/rules/propose", dependencies=[Depends(require_auth)])
    async def propose_rule(body: RuleProposeRequest) -> dict[str, Any]:
        try:
            return await pipeline.propose_rule_from_english(body.instruction)
        except Exception as exc:
            raise HTTPException(status_code=503, detail=f"Rule compilation failed: {exc}")

    @app.post("/api/rules/apply", dependencies=[Depends(require_auth)])
    async def apply_rule(body: RuleApplyRequest) -> dict[str, Any]:
        try:
            return await pipeline.apply_proposed_rule(body.proposal)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Invalid rule proposal: {exc}")

    @app.get("/api/escalations", dependencies=[Depends(require_auth)])
    async def list_escalations() -> dict[str, Any]:
        await pipeline.db.ensure_default_escalation_routes()
        items = await pipeline.db.list_escalation_routes()
        return {"items": items, "count": len(items)}

    @app.post("/api/escalations", dependencies=[Depends(require_auth)])
    async def save_escalation(body: EscalationRouteRequest) -> dict[str, Any]:
        rid = (body.id or "").strip() or f"esc_{uuid.uuid4().hex[:8]}"
        route = await pipeline.db.upsert_escalation_route(
            route_id=rid,
            team_name=body.team_name,
            keywords=body.keywords,
            email=body.email,
            whatsapp_group=body.whatsapp_group,
            note_template=body.note_template,
        )
        return {"route": route}

    @app.delete("/api/escalations/{route_id}", dependencies=[Depends(require_auth)])
    async def delete_escalation(route_id: str) -> dict[str, Any]:
        ok = await pipeline.db.delete_escalation_route(route_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Escalation route not found.")
        return {"deleted": True, "id": route_id}

    # --- v3.0 Endpoints: Full Thread Timeline, Predictions, Owed Commitments, Live Endpoint Monitors ---

    @app.get("/api/messages/{message_id}/thread", dependencies=[Depends(require_auth)])
    async def get_message_thread(message_id: str) -> dict[str, Any]:
        try:
            return await pipeline.get_message_thread_timeline(message_id)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/predictions", dependencies=[Depends(require_auth)])
    async def list_predictions(days: int = Query(default=7, ge=1, le=30)) -> dict[str, Any]:
        items = await pipeline.get_predictive_warnings(days=days)
        return {"items": items, "count": len(items)}

    @app.get("/api/commitments", dependencies=[Depends(require_auth)])
    async def list_commitments() -> dict[str, Any]:
        items = await pipeline.db.list_open_commitments()
        return {"items": items, "count": len(items)}

    @app.post("/api/commitments/scan", dependencies=[Depends(require_auth)])
    async def scan_commitments() -> dict[str, Any]:
        closed = await pipeline.reconcile_open_commitments()
        added = await pipeline.scan_recent_inbox_for_commitments()
        return {"added": added, "auto_closed": closed}

    @app.post("/api/commitments/{commitment_id}/done", dependencies=[Depends(require_auth)])
    async def mark_commitment_done(commitment_id: str) -> dict[str, Any]:
        ok = await pipeline.db.resolve_commitment(commitment_id, status="done")
        if not ok:
            raise HTTPException(status_code=404, detail="Commitment not found.")
        return {"id": commitment_id, "status": "done"}

    @app.get("/api/monitors", dependencies=[Depends(require_auth)])
    async def list_monitors() -> dict[str, Any]:
        items = await pipeline.db.list_monitored_endpoints()
        return {
            "items": items,
            "count": len(items),
            "down_count": sum(1 for m in items if m.get("last_status") == "down"),
        }

    @app.post("/api/monitors", dependencies=[Depends(require_auth)])
    async def save_monitor(body: MonitorEndpointRequest) -> dict[str, Any]:
        eid = (body.id or "").strip() or f"mon_{uuid.uuid4().hex[:8]}"
        ep = await pipeline.db.upsert_monitored_endpoint(
            endpoint_id=eid,
            name=body.name,
            url=body.url,
            method=body.method,
            expected_status=body.expected_status,
            enabled=body.enabled,
        )
        # Immediately probe once so user sees live status right away!
        if body.enabled:
            await pipeline.run_endpoint_monitors_once()
        all_eps = await pipeline.db.list_monitored_endpoints()
        updated = next((x for x in all_eps if x["id"] == eid), ep)
        return {"endpoint": updated}

    @app.post("/api/monitors/check", dependencies=[Depends(require_auth)])
    async def check_monitors_now() -> dict[str, Any]:
        results = await pipeline.run_endpoint_monitors_once()
        return {"checked": len(results), "results": results}

    @app.delete("/api/monitors/{endpoint_id}", dependencies=[Depends(require_auth)])
    async def delete_monitor(endpoint_id: str) -> dict[str, Any]:
        ok = await pipeline.db.delete_monitored_endpoint(endpoint_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Monitored endpoint not found.")
        return {"deleted": True, "id": endpoint_id}

    # --- v4.0 Endpoints: Playbook, Ghost Drafts, Vision Attachments, Watch Missions, RCA Correlator, Writing DNA, Maintenance Shield, Pre-Shift Brief ---

    @app.get("/api/messages/{message_id}/playbook", dependencies=[Depends(require_auth)])
    async def get_message_playbook(
        message_id: str,
        refresh: bool = Query(default=False),
    ) -> dict[str, Any]:
        try:
            return await pipeline.get_or_generate_playbook(message_id, force_refresh=refresh)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.post("/api/messages/{message_id}/playbook/step", dependencies=[Depends(require_auth)])
    async def toggle_playbook_step(message_id: str, body: PlaybookStepToggleRequest) -> dict[str, Any]:
        try:
            return await pipeline.toggle_playbook_step(message_id, body.step_id, body.done)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.post("/api/messages/{message_id}/playbook/draft-update", dependencies=[Depends(require_auth)])
    async def draft_playbook_update(message_id: str, body: PlaybookFindingsRequest) -> dict[str, Any]:
        try:
            return await pipeline.draft_playbook_findings_update(message_id, user_findings=body.findings)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/messages/{message_id}/ghost-drafts", dependencies=[Depends(require_auth)])
    async def get_message_ghost_drafts(
        message_id: str,
        refresh: bool = Query(default=False),
    ) -> dict[str, Any]:
        try:
            return await pipeline.get_or_generate_ghost_drafts(message_id, force_refresh=refresh)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/messages/{message_id}/attachments", dependencies=[Depends(require_auth)])
    async def get_message_attachments(message_id: str) -> dict[str, Any]:
        items = await pipeline.get_message_attachments(message_id)
        return {"items": items, "count": len(items)}

    @app.post("/api/messages/{message_id}/attachments/analyze", dependencies=[Depends(require_auth)])
    async def analyze_message_attachments(
        message_id: str,
        refresh: bool = Query(default=False),
    ) -> dict[str, Any]:
        try:
            items = await pipeline.analyze_message_attachments(message_id, force_refresh=refresh)
            return {"items": items, "count": len(items)}
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/missions", dependencies=[Depends(require_auth)])
    async def list_missions(status_filter: str | None = Query(default=None, alias="status")) -> dict[str, Any]:
        items = await pipeline.list_watch_missions(status=status_filter)
        return {
            "items": items,
            "count": len(items),
            "active_count": sum(1 for m in items if m.get("status") == "active"),
        }

    @app.post("/api/missions", dependencies=[Depends(require_auth)])
    async def create_mission(body: WatchMissionRequest) -> dict[str, Any]:
        m = await pipeline.create_watch_mission_from_text(
            body.instruction,
            thread_id=body.thread_id,
            sender_hint=body.sender_hint,
            subject_hint=body.subject_hint,
        )
        return {"mission": m}

    @app.delete("/api/missions/{mission_id}", dependencies=[Depends(require_auth)])
    async def cancel_mission(mission_id: str) -> dict[str, Any]:
        ok = await pipeline.cancel_watch_mission(mission_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Watch mission not found.")
        return {"cancelled": True, "id": mission_id}

    @app.get("/api/correlations", dependencies=[Depends(require_auth)])
    async def list_correlations(hours: int = Query(default=24, ge=1, le=168)) -> dict[str, Any]:
        items = await pipeline.get_root_cause_correlations(hours=hours)
        return {"items": items, "count": len(items)}

    @app.get("/api/correlations/{cluster_id}/rca", dependencies=[Depends(require_auth)])
    async def get_cluster_rca(cluster_id: str, hours: int = Query(default=48, ge=1, le=168)) -> dict[str, Any]:
        try:
            return await pipeline.get_rca_report(cluster_id, hours=hours)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/writing-dna", dependencies=[Depends(require_auth)])
    async def get_writing_dna() -> dict[str, Any]:
        return await pipeline.get_writing_dna()

    @app.post("/api/writing-dna/learn", dependencies=[Depends(require_auth)])
    async def learn_writing_dna_route() -> dict[str, Any]:
        return await pipeline.learn_writing_dna_from_sent()

    @app.post("/api/writing-dna/toggle", dependencies=[Depends(require_auth)])
    async def toggle_writing_dna_route(body: WritingDnaToggleRequest) -> dict[str, Any]:
        return await pipeline.toggle_writing_dna(body.enabled)

    @app.get("/api/ops-events", dependencies=[Depends(require_auth)])
    async def list_ops_events(include_past: bool = Query(default=False)) -> dict[str, Any]:
        items = await pipeline.list_ops_events(include_past=include_past)
        return {"items": items, "count": len(items)}

    @app.post("/api/ops-events", dependencies=[Depends(require_auth)])
    async def create_ops_event(body: OpsEventRequest) -> dict[str, Any]:
        ev = await pipeline.create_manual_ops_event(
            kind=body.kind,
            title=body.title,
            entity=body.entity,
            starts_at=body.starts_at,
            ends_at=body.ends_at,
            silence_alerts=body.silence_alerts,
            notes=body.notes,
        )
        return {"event": ev}

    @app.post("/api/ops-events/scan", dependencies=[Depends(require_auth)])
    async def scan_ops_events() -> dict[str, Any]:
        return await pipeline.scan_recent_inbox_for_ops_events()

    @app.delete("/api/ops-events/{event_id}", dependencies=[Depends(require_auth)])
    async def delete_ops_event(event_id: str) -> dict[str, Any]:
        ok = await pipeline.delete_ops_event(event_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Ops event not found.")
        return {"deleted": True, "id": event_id}

    @app.get("/api/preshift-brief", dependencies=[Depends(require_auth)])
    async def get_preshift_brief() -> dict[str, Any]:
        return await pipeline.get_preshift_brief()

    # --- v5.0 Personal Jarvis Endpoints: Memory Vault, Tribal Brain, SLA Radar, Personal Tasks, EOD Wrap-Up, Speed Triage Deck ---

    @app.get("/api/memories", dependencies=[Depends(require_auth)])
    async def list_memories(category: str | None = Query(default=None)) -> dict[str, Any]:
        items = await pipeline.list_memories(category=category)
        return {"items": items, "count": len(items)}

    @app.post("/api/memories", dependencies=[Depends(require_auth)])
    async def create_memory(body: MemoryCreateRequest) -> dict[str, Any]:
        mem = await pipeline.add_memory(
            body.content, category=body.category, subject_key=body.subject_key
        )
        return {"memory": mem}

    @app.delete("/api/memories/{memory_id}", dependencies=[Depends(require_auth)])
    async def remove_memory(memory_id: str) -> dict[str, Any]:
        ok = await pipeline.delete_memory(memory_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Memory not found.")
        return {"deleted": True, "id": memory_id}

    @app.get("/api/tribal", dependencies=[Depends(require_auth)])
    async def list_tribal(q: str = Query(default="")) -> dict[str, Any]:
        items = await pipeline.list_tribal_owners(query=q)
        return {"items": items, "count": len(items)}

    @app.post("/api/tribal/mine", dependencies=[Depends(require_auth)])
    async def mine_tribal(days: int = Query(default=30, ge=1, le=90)) -> dict[str, Any]:
        return await pipeline.mine_tribal_knowledge(days=days)

    @app.get("/api/messages/{message_id}/deja-vu", dependencies=[Depends(require_auth)])
    async def get_deja_vu(message_id: str) -> dict[str, Any]:
        return await pipeline.get_message_deja_vu(message_id)

    @app.get("/api/sla-radar", dependencies=[Depends(require_auth)])
    async def get_sla_radar() -> dict[str, Any]:
        return await pipeline.get_sla_radar()

    @app.post("/api/sla-radar/{item_id}/interim-draft", dependencies=[Depends(require_auth)])
    async def draft_sla_interim(item_id: str) -> dict[str, Any]:
        try:
            return await pipeline.generate_sla_interim_draft(item_id)
        except LookupError as exc:
            raise HTTPException(status_code=404, detail=str(exc))

    @app.get("/api/tasks", dependencies=[Depends(require_auth)])
    async def list_tasks(status_filter: str | None = Query(default="open", alias="status")) -> dict[str, Any]:
        st = None if status_filter == "all" else status_filter
        items = await pipeline.list_personal_tasks(status=st)
        return {"items": items, "count": len(items)}

    @app.post("/api/tasks", dependencies=[Depends(require_auth)])
    async def create_task(body: PersonalTaskRequest) -> dict[str, Any]:
        task = await pipeline.add_personal_task(
            body.text,
            priority=body.priority,
            category=body.category,
            remind_at=body.remind_at,
        )
        return {"task": task}

    @app.post("/api/tasks/{task_id}/complete", dependencies=[Depends(require_auth)])
    async def complete_task(task_id: str, body: PersonalTaskCompleteRequest | None = None) -> dict[str, Any]:
        done = body.done if body else True
        ok = await pipeline.complete_personal_task(task_id, done=done)
        if not ok:
            raise HTTPException(status_code=404, detail="Task not found.")
        return {"id": task_id, "status": "done" if done else "open"}

    @app.delete("/api/tasks/{task_id}", dependencies=[Depends(require_auth)])
    async def remove_task(task_id: str) -> dict[str, Any]:
        ok = await pipeline.delete_personal_task(task_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Task not found.")
        return {"deleted": True, "id": task_id}

    @app.get("/api/eod-wrapup", dependencies=[Depends(require_auth)])
    async def get_eod_wrapup() -> dict[str, Any]:
        return await pipeline.get_eod_wrapup()

    @app.get("/api/triage-deck", dependencies=[Depends(require_auth)])
    async def get_triage_deck(limit: int = Query(default=20, ge=1, le=50)) -> dict[str, Any]:
        items = await pipeline.get_triage_deck(limit=limit)
        return {"items": items, "count": len(items)}

    @app.websocket("/api/ws")
    async def websocket_events(
        websocket: WebSocket,
        token: str | None = Query(default=None),
        ping: float = Query(default=25.0, ge=10, le=600),
        since: int | None = Query(default=None),
    ) -> None:
        """[ping]: seconds of silence before a sign of life; each one wakes a phone's radio.
        [since]: the last event the phone got, to hear what it missed."""
        auth_header = websocket.headers.get("authorization", "")
        bearer = auth_header[7:].strip() if auth_header.lower().startswith("bearer ") else ""
        if not settings.api_auth_token or not (
            _token_matches(settings.api_auth_token, token)
            or _token_matches(settings.api_auth_token, bearer)
        ):
            await websocket.close(code=4401)
            return

        await websocket.accept()
        queue = pipeline.events.subscribe()
        missed, last_id = (pipeline.events.since(since) if since else []), pipeline.events.last_id
        try:
            await websocket.send_json({"type": "connected", "version": __version__, "id": last_id})
            for event in missed:
                await websocket.send_json({**event, "missed": True})
            while True:
                try:
                    event = await asyncio.wait_for(queue.get(), timeout=ping)
                    await websocket.send_json(event)
                except asyncio.TimeoutError:
                    await websocket.send_json({"type": "ping"})
        except WebSocketDisconnect:
            pass
        finally:
            pipeline.events.unsubscribe(queue)

    return app
