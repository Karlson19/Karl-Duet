"""End-to-end email processing pipeline, delayed VIP auto-ack executor, and approval actions."""

from __future__ import annotations

import asyncio
import hashlib
import html
import json
import random
import re
import uuid
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING, Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from emailbot.approvals.base import ApprovalChannel, NullApprovalChannel
from emailbot.config import HumanRule, NocRule, RulesConfig, Settings, VipSenderRule, save_rules
from emailbot.db import Database, FollowUpItem, PendingAction, utc_now, utc_now_iso
from emailbot.engine import attention, autopilot, dictation
from emailbot.engine.conversations import Conversation, transcript
from emailbot.engine.desk import MailDesk
from emailbot.engine.today import Today
from emailbot.engine.blasts import (
    KV_LAST_WEEKLY_DIGEST,
    aggregate_blast_campaigns,
    build_weekly_digest,
    evaluate_blast_velocity,
    extract_blast_telemetry,
    should_fire_weekly_digest,
)
from emailbot.engine.brief import (
    KV_LAST_BRIEF_DATE,
    MorningBriefData,
    build_morning_brief,
    should_fire_morning_brief,
)
from emailbot.engine.commitments import extract_owed_commitment
from emailbot.engine.correlator import build_rca_report, correlate_root_causes
from emailbot.engine.ghost_drafts import (
    KV_LAST_PRESHIFT_DATE,
    build_preshift_brief,
    generate_ghost_drafts,
    should_fire_preshift_brief,
)
from emailbot.engine.incidents import (
    build_analytics,
    build_live_incidents,
    build_shift_handover,
)
from emailbot.engine.inbox_recall import (
    CATEGORY_NAMES,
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
    answer_live_market,
    answer_web_search,
    detect_device_action,
    is_market_query,
    is_web_search_query,
    lookup_memory_default_sim,
    lookup_memory_phone,
    resolve_spotify_playable_uri,
    sanitize_llm_device_action,
)
from emailbot.engine.jarvis_tools import (
    answer_ghana_news,
    answer_live_time,
    answer_live_weather,
    answer_schedule_planner,
    is_news_query,
    is_schedule_plan_query,
    is_time_query,
    is_weather_query,
)
from emailbot.engine.maintenance import extract_ops_event, match_active_maintenance_shield
from emailbot.engine.memory import (
    build_memory_record,
    detect_remember_intent,
    format_memories_for_prompt,
    select_relevant_memories,
)
from emailbot.engine.missions import compile_watch_mission, evaluate_mission_against_email
from emailbot.engine.monitor import probe_http_endpoint
from emailbot.engine.playbook import draft_findings_update_reply, generate_action_playbook
from emailbot.engine.predictions import detect_predictive_warnings
from emailbot.engine.reminders import (
    build_eod_wrapup,
    detect_reminder_intent,
    parse_natural_task,
)
from emailbot.engine.sla_radar import compute_sla_radar, draft_interim_sla_update
from emailbot.engine.tribal import detect_deja_vu, mine_tribal_records_from_rows
from emailbot.engine.writing_dna import (
    KV_WRITING_DNA,
    format_writing_dna_for_prompt,
    learn_writing_dna,
)
from emailbot.mail.attachments import analyze_attachment, excerpt, is_meaningful_attachment
from emailbot.engine.prompts import (
    build_agent_chat_prompts,
    build_magic_reply_prompts,
    build_revision_prompts,
    build_vip_ack_prompts,
)
from emailbot.engine.rule_builder import (
    RuleProposalLLM,
    build_rule_proposal_prompts,
    match_escalation_route,
    simulate_rule_against_history,
)
from emailbot.engine.rules import evaluate_vip_auto_ack_gates
from emailbot.engine.speech_vocab import build_speech_vocabulary
from emailbot.events import EventBus
from emailbot.llm.models import AgentChatResult, DraftReplyResult, HumanTriageResult, VipAckAnalysis
from emailbot.llm.router import AllLLMProvidersExhaustedError, FreeLLMRouter
from emailbot.logging_setup import get_logger
from emailbot.mail.base import EmailMessage, MailProvider
from emailbot.mail.noc_classifier import Stage0Result, classify_stage0
from emailbot.mail.noc_entities import extract_entities
from emailbot.security.pii_redactor import redact_for_cloud_llm, redact_screen_text
from emailbot.security.prompt_guard import (
    clean_generated_reply,
    detect_local_injection_signals,
    resolve_reply_cc,
    resolve_safe_reply_recipient,
    wrap_untrusted_email,
)
from emailbot.security.sanitizer import sanitize_email_content

if TYPE_CHECKING:
    from emailbot.connections.calendar import GoogleCalendar

log = get_logger(__name__)

KV_PAUSED_UNTIL = "paused_until"
KV_QUIET_WATCH_UNTIL = "quiet_watch_until"
KV_VIP_AUTO_ACK_OVERRIDE = "override_vip_auto_ack_enabled"
KV_AUTO_ARCHIVE_FYI_OVERRIDE = "override_auto_archive_fyi"
KV_AUTO_MARK_FYI_READ_OVERRIDE = "override_auto_mark_fyi_read"
KV_SHIFT_MODE = "shift_mode"  # on_shift | night_watch | off_shift | pto
KV_SHIFT_OFF_SINCE = "shift_off_since"
KV_RESOLVED_INCIDENTS = "resolved_incidents_json"

# Pending-action statuses a user (or the ticker) may still act on
OPEN_ACTION_STATUSES = frozenset({"pending", "editing"})

MAX_FILE_BYTES = 26_000_000  # Gmail's own limit is 25 MB
CHAT_FILE_CHARS = 6000


_ABOUT_FILES_RE = re.compile(
    r"\b(?:attach\w*|files?|documents?|pdf|excel|sheet|spreadsheet|csv|word|doc|slides?|presentation|screenshots?|pictures?|images?|"
    r"photos?|reports?|invoices?|contracts?|letters?|forms?|lists?|receipts?|recordings?|voice ?notes?|zip|logs?|totals?|figures|numbers)\b",
    re.I,
)


def _file_key(message_id: str, att: dict[str, Any]) -> str:
    """Gmail hands out a new attachment id every time it is asked, so the file goes by its name and size."""
    return f"r2:{message_id}:{att.get('filename') or ''}:{att.get('size') or 0}"


def _unread(why: str) -> dict[str, Any]:
    return {"summary": why, "extracted_text": "", "key_findings": [], "provider": "unread", "unread": True}


def _for_screen(analysis: dict[str, Any] | None) -> dict[str, Any] | None:
    """A phone needs the gist of a 200-page file, not all of it."""
    if analysis is None:
        return None
    text = str(analysis.get("extracted_text") or "")
    return {**analysis, "extracted_text": f"{text[:6000]}\n[…]" if len(text) > 6000 else text}


def _h(val: object) -> str:
    """Escape email-derived text for Telegram HTML alerts (a stray '<' would make Telegram reject the alert)."""
    return html.escape(str(val if val is not None else ""), quote=False)


class RevisionUnavailableError(RuntimeError):
    """Raised when a draft revision can't be produced (all LLMs down); the draft is left unchanged."""


def _to_local(moment: datetime, tz_name: str) -> datetime:
    try:
        return moment.astimezone(ZoneInfo(tz_name))
    except (ZoneInfoNotFoundError, ValueError):
        return moment.astimezone(timezone.utc)


def compute_followup_remind_at(
    acked_at: datetime,
    nudge_minutes: int,
    min_local_hour: int,
    tz_name: str,
) -> datetime:
    """Schedule reminder at max(acked_at + nudge_minutes, local min_local_hour:00)."""
    utc_ack = acked_at if acked_at.tzinfo else acked_at.replace(tzinfo=timezone.utc)
    candidate = utc_ack + timedelta(minutes=nudge_minutes)
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc
    local_cand = candidate.astimezone(tz)
    if local_cand.hour < min_local_hour:
        bumped = local_cand.replace(hour=min_local_hour, minute=0, second=0, microsecond=0)
        return bumped.astimezone(timezone.utc)
    return candidate


class EmailPipeline:
    """Orchestrates Stage 0 NOC triage, VIP Auto-Ack, human draft approvals, follow-ups, and briefs."""

    def __init__(
        self,
        *,
        settings: Settings,
        rules: RulesConfig,
        db: Database,
        mail: MailProvider,
        llm: FreeLLMRouter,
        approvals: ApprovalChannel | None = None,
        events: EventBus | None = None,
    ) -> None:
        self.settings = settings
        self.rules = rules
        self.db = db
        self.mail = mail
        self.llm = llm
        self.approvals: ApprovalChannel = approvals or NullApprovalChannel()
        self.events: EventBus = events or EventBus()
        self.calendar: GoogleCalendar | None = None  # set by the app when Calendar is configured
        # Message IDs currently being processed; stops two overlapping polls handling the same email.
        self._in_flight: set[str] = set()
        self._speech_vocab: tuple[datetime, list[str]] | None = None
        # message id -> (cleaned text, subject, attachments), for chat follow-ups
        self._chat_body_cache: dict[str, tuple[str, str, list[dict[str, Any]]]] = {}
        self._file_locks: dict[str, asyncio.Lock] = {}
        self.desk = MailDesk(self)
        self.today = Today(self)

    def local_zone(self) -> ZoneInfo | timezone:
        try:
            return ZoneInfo(self.settings.timezone)
        except (ZoneInfoNotFoundError, ValueError):
            return timezone.utc

    def reload_rules(self, new_rules: RulesConfig) -> None:
        self.rules = new_rules
        self.events.publish("rules_reloaded", {"noc": len(new_rules.noc_rules), "vip": len(new_rules.vip_senders)})

    async def load_runtime_overrides(self) -> None:
        """Apply any persisted UI toggle overrides from SQLite kv_state."""
        vip_ov = await self.db.get_kv(KV_VIP_AUTO_ACK_OVERRIDE)
        if vip_ov in {"true", "false"}:
            self.settings.vip_auto_ack_enabled = vip_ov == "true"
        arch_ov = await self.db.get_kv(KV_AUTO_ARCHIVE_FYI_OVERRIDE)
        if arch_ov in {"true", "false"}:
            self.settings.auto_archive_fyi = arch_ov == "true"
        read_ov = await self.db.get_kv(KV_AUTO_MARK_FYI_READ_OVERRIDE)
        if read_ov in {"true", "false"}:
            self.settings.auto_mark_fyi_read = read_ov == "true"

    async def update_runtime_toggles(
        self,
        *,
        vip_auto_ack_enabled: bool | None = None,
        auto_archive_fyi: bool | None = None,
        auto_mark_fyi_read: bool | None = None,
    ) -> dict[str, bool]:
        if vip_auto_ack_enabled is not None:
            self.settings.vip_auto_ack_enabled = vip_auto_ack_enabled
            await self.db.set_kv(KV_VIP_AUTO_ACK_OVERRIDE, "true" if vip_auto_ack_enabled else "false")
        if auto_archive_fyi is not None:
            self.settings.auto_archive_fyi = auto_archive_fyi
            await self.db.set_kv(KV_AUTO_ARCHIVE_FYI_OVERRIDE, "true" if auto_archive_fyi else "false")
        if auto_mark_fyi_read is not None:
            self.settings.auto_mark_fyi_read = auto_mark_fyi_read
            await self.db.set_kv(KV_AUTO_MARK_FYI_READ_OVERRIDE, "true" if auto_mark_fyi_read else "false")
        state = {
            "vip_auto_ack_enabled": self.settings.vip_auto_ack_enabled,
            "auto_archive_fyi": self.settings.auto_archive_fyi,
            "auto_mark_fyi_read": self.settings.auto_mark_fyi_read,
        }
        self.events.publish("control_changed", state)
        return state

    async def mark_inbox_read(self, scope: str = "all_inbox") -> int:
        """Clear unread counts in Gmail via fast batchModify.

        Scopes:
          - all_inbox     : is:unread in:inbox
          - fyi_only      : is:unread label:"3 NOC FYI"
          - fyi_and_watch : is:unread (label:"3 NOC FYI" OR label:"2 NOC Watch")
          - all_unread    : is:unread
        """
        fyi_lbl = self.settings.label_fyi
        watch_lbl = self.settings.label_watch
        queries = {
            "all_inbox": "is:unread in:inbox",
            "fyi_only": f'is:unread label:"{fyi_lbl}"',
            "fyi_and_watch": f'is:unread (label:"{fyi_lbl}" OR label:"{watch_lbl}")',
            "all_unread": "is:unread",
        }
        query = queries.get(scope, queries["all_inbox"])
        count = 0 if self.settings.dry_run else await self.mail.mark_query_as_read(query)
        await self.db.record_audit("inbox_marked_read", "", "", {"scope": scope, "count": count})
        self.events.publish("inbox_marked_read", {"scope": scope, "count": count})
        return count

    async def create_demo_vip_action(self, *, delayed: bool = True) -> PendingAction:
        """Create a safe simulated VIP approval/countdown card for testing the Flutter UI (never emails Gmail)."""
        now = utc_now()
        aid = f"sim_{uuid.uuid4().hex[:8]}"
        vip_email = (
            self.rules.vip_senders[0].emails[0]
            if (self.rules.vip_senders and self.rules.vip_senders[0].emails)
            else "boss@company.com"
        )
        send_after = (now + timedelta(seconds=120)).isoformat(timespec="seconds") if delayed else None
        action = PendingAction(
            id=aid,
            kind="vip_delayed_ack" if delayed else "approval_draft",
            message_id=f"sim_msg_{aid}",
            thread_id=f"sim_thr_{aid}",
            recipient=vip_email,
            cc="",
            subject="Re: Daily SMSC Report [SIMULATED TEST]",
            draft_id="",
            draft_body="Well noted Sir, checking the deadend1/2 and smsboc_kannel counts now and will update you shortly.",
            original_summary="Simulated boss request to investigate lower SMSC report counts and acknowledge receipt.",
            rule_name="Demo Test (No real email sent)",
            status="pending",
            send_after=send_after,
            expires_at=(now + timedelta(hours=2)).isoformat(timespec="seconds"),
            telegram_chat_id=None,
            telegram_message_id=None,
            rfc_message_id="",
            references="",
            vip_email=vip_email,
            created_at=now.isoformat(timespec="seconds"),
            updated_at=now.isoformat(timespec="seconds"),
        )
        await self.db.create_pending_action(action)
        self.events.publish(
            "vip_ack_queued" if delayed else "action_updated",
            {
                "action_id": aid,
                "recipient": vip_email,
                "subject": action.subject,
                "draft_body": action.draft_body,
                "signal_class": "vip_boss",
            },
        )
        return action

    # --- Pause / quiet state helpers ---

    async def is_paused(self, now: datetime | None = None) -> bool:
        val = await self.db.get_kv(KV_PAUSED_UNTIL)
        if not val:
            return False
        if val == "indefinite":
            return True
        try:
            until = datetime.fromisoformat(val)
            if until.tzinfo is None:
                until = until.replace(tzinfo=timezone.utc)
            if until <= (now or utc_now()):
                await self.db.delete_kv(KV_PAUSED_UNTIL)
                return False
            return True
        except ValueError:
            return False

    async def set_paused(self, hours: float | None = None) -> str:
        if hours is None or hours <= 0:
            await self.db.set_kv(KV_PAUSED_UNTIL, "indefinite")
            return "indefinitely (until /resume)"
        until = utc_now() + timedelta(hours=hours)
        await self.db.set_kv(KV_PAUSED_UNTIL, until.isoformat(timespec="seconds"))
        return f"until {until.strftime('%Y-%m-%d %H:%M UTC')}"

    async def resume(self) -> None:
        await self.db.delete_kv(KV_PAUSED_UNTIL)

    async def is_watch_quiet(self, now: datetime | None = None) -> bool:
        val = await self.db.get_kv(KV_QUIET_WATCH_UNTIL)
        if not val:
            return False
        if val == "indefinite":
            return True
        try:
            until = datetime.fromisoformat(val)
            if until.tzinfo is None:
                until = until.replace(tzinfo=timezone.utc)
            if until <= (now or utc_now()):
                await self.db.delete_kv(KV_QUIET_WATCH_UNTIL)
                return False
            return True
        except ValueError:
            return False

    async def set_watch_quiet(self, hours: float | None = None) -> str:
        if hours is None or hours <= 0:
            await self.db.set_kv(KV_QUIET_WATCH_UNTIL, "indefinite")
            return "indefinitely"
        until = utc_now() + timedelta(hours=hours)
        await self.db.set_kv(KV_QUIET_WATCH_UNTIL, until.isoformat(timespec="seconds"))
        return f"until {until.strftime('%Y-%m-%d %H:%M UTC')}"

    async def unquiet_watch(self) -> None:
        await self.db.delete_kv(KV_QUIET_WATCH_UNTIL)

    # --- Shift-Aware Autopilot ---

    async def get_shift_mode(self) -> str:
        val = (await self.db.get_kv(KV_SHIFT_MODE) or "on_shift").strip().lower()
        return val if val in {"on_shift", "night_watch", "off_shift", "pto"} else "on_shift"

    async def set_shift_mode(self, mode: str) -> dict[str, Any]:
        clean = mode.strip().lower()
        if clean not in {"on_shift", "night_watch", "off_shift", "pto"}:
            clean = "on_shift"
        prev = await self.get_shift_mode()
        await self.db.set_kv(KV_SHIFT_MODE, clean)
        if clean in {"off_shift", "night_watch", "pto"} and prev == "on_shift":
            await self.db.set_kv(KV_SHIFT_OFF_SINCE, utc_now_iso())
        if clean == "pto":
            await self.set_paused(None)
            await self.set_watch_quiet(None)
        elif clean in {"off_shift", "night_watch"}:
            await self.resume()
            await self.set_watch_quiet(None)
        else:
            await self.resume()
            await self.unquiet_watch()
        payload = {
            "shift_mode": clean,
            "paused": await self.is_paused(),
            "watch_quiet": await self.is_watch_quiet(),
        }
        self.events.publish("control_changed", payload)
        await self.db.record_audit("shift_mode_changed", "", "", {"from": prev, "to": clean})
        return payload

    async def get_catchup_brief(self, fallback_hours: int = 8) -> dict[str, Any]:
        """Return a 30-second catch-up digest covering everything since last shift change."""
        off_since = await self.db.get_kv(KV_SHIFT_OFF_SINCE)
        if not off_since:
            off_since = (utc_now() - timedelta(hours=fallback_hours)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(off_since)
        resolved = await self._load_resolved_incidents()
        incidents = build_live_incidents(rows, resolved_map=resolved)
        vip_rows = [r for r in rows if r.get("category") == "vip"]
        act_rows = [r for r in rows if r.get("category") == "noc_act_now"]
        fyi_count = sum(1 for r in rows if r.get("category") == "noc_fyi")
        return {
            "since": off_since,
            "shift_mode": await self.get_shift_mode(),
            "total_processed": len(rows),
            "vip_count": len(vip_rows),
            "act_now_count": len(act_rows),
            "fyi_filtered": fyi_count,
            "active_incidents": [i for i in incidents if i["status"] in {"active", "degraded"}][:6],
            "recovered_incidents": [i for i in incidents if i["status"] == "recovered"][:6],
            "vip_highlights": [
                {"message_id": r["message_id"], "sender": r["sender"], "subject": r["subject"], "summary": r.get("summary", "")}
                for r in vip_rows[:5]
            ],
        }

    # --- Main per-message processing ---

    async def process_message(
        self,
        msg: EmailMessage,
        *,
        is_bootstrap_backlog: bool = False,
        now: datetime | None = None,
    ) -> str:
        """Process a single incoming message. Returns a short action code."""
        # Claim synchronously (no await between check and add) so a concurrent caller backs off.
        if msg.id in self._in_flight:
            return "already_processed"
        self._in_flight.add(msg.id)
        try:
            if await self.db.is_processed(msg.id):
                return "already_processed"
            return await self._process_message_claimed(
                msg, is_bootstrap_backlog=is_bootstrap_backlog, now=now
            )
        finally:
            self._in_flight.discard(msg.id)

    async def _process_message_claimed(
        self,
        msg: EmailMessage,
        *,
        is_bootstrap_backlog: bool = False,
        now: datetime | None = None,
    ) -> str:
        stage0 = classify_stage0(msg, self.settings, self.rules)
        await self.db.increment_daily_counter("emails_seen")

        if stage0.kind == "skip_self_or_system":
            if not msg.has_label("DRAFT") and (msg.has_label("SENT") or stage0.reason == "self_sent_email"):
                await self.desk.own_message(msg)
            await self.db.mark_processed(
                msg.id, msg.thread_id, msg.from_email, msg.subject, "system_skip", "", stage0.reason
            )
            return "skipped_system"

        # v4.0 zero-token evaluators: Autonomous Watch Missions + Maintenance/Deadline Radar
        await self._evaluate_watch_missions_for_message(msg)
        await self._maybe_record_ops_event(msg)

        if stage0.kind == "automated_noc":
            return await self._handle_automated_noc(msg, stage0, now=now)

        # Read the whole conversation first: who wrote to whom, and has somebody answered already?
        conv = await self.desk.look(msg)
        not_mine = self.desk.why_no_draft(conv, msg.id)
        if not not_mine:
            await self._maybe_record_commitment(msg, is_vip=stage0.vip_rule is not None)
        try:
            if stage0.vip_rule is not None:
                return await self._handle_vip_message(
                    msg, stage0.vip_rule, conv, not_mine, is_bootstrap_backlog=is_bootstrap_backlog, now=now
                )
            return await self._handle_general_human_message(msg, conv, not_mine)
        finally:
            await self.desk.settle(conv)

    async def _handle_automated_noc(
        self, msg: EmailMessage, stage0: Stage0Result, *, now: datetime | None = None
    ) -> str:
        add_labels = [stage0.label] if (self.settings.apply_gmail_labels and stage0.label) else []
        remove_labels: list[str] = []
        if stage0.auto_archive:
            remove_labels.append("INBOX")
        if stage0.tier == "fyi" and self.settings.auto_mark_fyi_read:
            remove_labels.append("UNREAD")

        if not self.settings.dry_run and (add_labels or remove_labels):
            await self.mail.apply_labels(msg.id, add_labels=add_labels, remove_labels=remove_labels)

        notified = False
        storm_entities: list[str] = []
        blast_stalled = False
        effective_tier = stage0.tier
        effective_summary = stage0.smart_summary

        # Feature #1: Live Blast Velocity & Stall Detector (0 tokens)
        if "blast update" in msg.subject.lower():
            san_b = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=4000)
            bt = extract_blast_telemetry(
                subject=msg.subject,
                body_text=msg.body_text,
                body_html=msg.body_html,
                clean_body=san_b.text,
            )
            if bt:
                prior = await self.db.list_blast_snapshots_for_job(bt["job_key"], limit=15)
                ts_iso = (now or utc_now()).isoformat(timespec="seconds")
                vel = evaluate_blast_velocity({**bt, "recorded_at": ts_iso}, prior, now=now)
                await self.db.record_blast_snapshot(
                    job_key=bt["job_key"],
                    job_id=bt["job_id"],
                    account=bt["account"],
                    message_id=msg.id,
                    total=bt["total"],
                    delivered=bt["delivered"],
                    delivered_pct=bt["delivered_pct"],
                    acknowledged=bt["acknowledged"],
                    ack_pct=bt["ack_pct"],
                    failed_pct=bt["failed_pct"],
                    recorded_at=ts_iso,
                )
                if vel["is_stalled"]:
                    blast_stalled = True
                    effective_tier = "act_now"
                    effective_summary = (
                        f"🔴 BLAST STALLED ({bt['account']}): stuck at {bt['delivered_pct']}% "
                        f"(+{vel['delta_pct']}% over {vel['elapsed_minutes']:.0f}m, {bt['total']:,} total)"
                    )
                    if self.settings.apply_gmail_labels and not self.settings.dry_run:
                        await self.mail.apply_labels(msg.id, add_labels=[self.settings.label_act_now])
                elif vel["rate_per_min"] > 0 and vel["eta_minutes"]:
                    effective_summary = (
                        f"{effective_summary or bt['account']} · "
                        f"+{vel['delta_delivered']:,} ({vel['rate_per_min']:.0f}/m, ETA ~{vel['eta_minutes']}m)"
                    )

        if effective_tier == "act_now" and (stage0.incident_entity or blast_stalled):
            ent_name = stage0.incident_entity or f"BLAST:{msg.subject[:30]}"
            storm_entities = await self.db.record_and_check_incident_storm(
                ent_name, window_minutes=10, now=now
            )

        should_notify = stage0.notify_telegram or blast_stalled
        # v4.0 Maintenance Shield: silence wake-up alarms during active matching maintenance windows
        shield_ev = await self._check_maintenance_shield(msg, now=now)
        if shield_ev is not None:
            should_notify = False
            effective_summary = f"🛡️ Shielded ({shield_ev['title'][:36]}) · {effective_summary or msg.snippet[:140]}"
        if should_notify:
            shift_mode = await self.get_shift_mode()
            quiet_watch = effective_tier == "watch" and (
                await self.is_watch_quiet(now=now) or shift_mode in {"night_watch", "off_shift", "pto"}
            )
            off_shift_single_non_storm = (
                shift_mode in {"off_shift", "pto"}
                and effective_tier == "act_now"
                and len(storm_entities) < 2
                and not blast_stalled
            )
            if not quiet_watch and not off_shift_single_non_storm:
                dedup_key = f"blast_stall:{stage0.dedup_key}" if blast_stalled else stage0.dedup_key
                dedup_mins = 15 if blast_stalled else stage0.dedup_minutes
                should_send, suppressed = await self.db.check_and_record_alert_dedup(
                    dedup_key, dedup_mins, now=now
                )
                if should_send:
                    preview_text = effective_summary or msg.snippet or msg.body_text[:200]
                    if len(storm_entities) >= 2:
                        preview_text = (
                            f"🔥 CORRELATED OUTAGE ({len(storm_entities)} systems in 10m: "
                            f"{', '.join(storm_entities[:5])})\n{preview_text}"
                        )
                    await self.approvals.notify_noc_alert(
                        tier=effective_tier,
                        rule_name="blast_stalled" if blast_stalled else stage0.rule_name,
                        sender=msg.from_name or msg.from_email,
                        subject=msg.subject,
                        snippet=preview_text,
                        suppressed_count=suppressed,
                    )
                    notified = True

        # Compute tactile/audio signal signature class for mobile push
        if len(storm_entities) >= 2:
            signal_class = "outage_storm"
        elif blast_stalled or stage0.rule_name in {"blast_update_failing", "bank_sms_delivery_failure"}:
            signal_class = "blast_stalled"
        elif effective_tier == "act_now":
            signal_class = "noc_act_now"
        else:
            signal_class = "noc_watch"

        action = f"noc_{effective_tier}" + ("_archived" if stage0.auto_archive else "") + ("_notified" if notified else "")
        await self.db.increment_daily_counter(f"noc_{effective_tier}")
        summary_text = effective_summary or msg.snippet[:260]
        await self.db.mark_processed(
            msg.id,
            msg.thread_id,
            msg.from_email,
            msg.subject,
            f"noc_{effective_tier}",
            self.settings.label_act_now if blast_stalled else stage0.label,
            action,
            summary=summary_text,
        )
        await self.db.record_audit(
            "automated_noc_processed",
            msg.id,
            msg.thread_id,
            {"rule": "blast_stalled" if blast_stalled else stage0.rule_name, "tier": effective_tier, "notified": notified},
        )
        self.events.publish(
            "email_processed",
            {
                "message_id": msg.id,
                "category": f"noc_{effective_tier}",
                "rule": "blast_stalled" if blast_stalled else stage0.rule_name,
                "subject": msg.subject,
                "sender": msg.from_name or msg.from_email,
                "summary": summary_text,
                "notified": notified,
                "signal_class": signal_class,
            },
        )
        return action

    async def _handle_vip_message(
        self,
        msg: EmailMessage,
        vip_rule: VipSenderRule,
        conv: Conversation,
        not_mine: str,
        *,
        is_bootstrap_backlog: bool = False,
        now: datetime | None = None,
    ) -> str:
        # Always promote VIP reply back to Inbox + '1 NOC Act now' (even if inside an archived report thread!)
        act_label = self.settings.label_act_now
        if not self.settings.dry_run and self.settings.apply_gmail_labels and act_label:
            await self.mail.apply_labels(msg.id, add_labels=[act_label, "INBOX"])

        sanitized = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet)
        att_ctx = await self._build_attachment_context(msg, conv)
        combined_text = f"{sanitized.text}\n\n{att_ctx}".strip() if att_ctx else sanitized.text
        local_signals = detect_local_injection_signals(sanitized, msg.subject)
        redacted = redact_for_cloud_llm(combined_text)

        prompt_guard_flagged = await self.llm.check_prompt_guard(redacted.text)
        dna_prompt = await self.get_writing_dna_prompt(audience="boss")

        sys_p, usr_p = build_vip_ack_prompts(
            persona=self.rules.persona,
            vip_rule=vip_rule,
            user_aliases=self.settings.alias_list(),
            sender_display=msg.from_raw or msg.from_email,
            to_emails=msg.to_emails,
            cc_emails=msg.cc_emails,
            subject=msg.subject,
            body=redacted.text,
            writing_dna_prompt=dna_prompt,
            earlier=redact_for_cloud_llm(transcript(conv, limit=6, chars=600)).text if len(conv.turns) > 1 else "",
        )

        try:
            llm_res = await self.llm.generate_structured(
                system_prompt=sys_p,
                user_prompt=usr_p,
                response_model=VipAckAnalysis,
                temperature=0.25,
            )
            analysis = llm_res.data
            provider_note = f"{llm_res.provider}/{llm_res.model}"
        except AllLLMProvidersExhaustedError as exc:
            # Never lose a boss email even if every LLM provider is down!
            log.error("vip_llm_exhausted", message_id=msg.id, error=str(exc))
            await self.approvals.notify_system_alert(
                f"🚨 <b>VIP email from {_h(msg.from_name or msg.from_email)}</b>\n"
                f"<b>Subject:</b> {_h(msg.subject)}\n"
                f"<b>Snippet:</b> {_h((msg.snippet or sanitized.text)[:300])}\n\n"
                f"⚠️ All LLM providers failed — please reply directly in Gmail!"
            )
            await self.desk.record(conv, is_vip=True)
            await self.db.mark_processed(
                msg.id, msg.thread_id, msg.from_email, msg.subject, "vip", act_label, "vip_llm_failed_alerted"
            )
            return "vip_llm_failed_alerted"

        cleaned_ack = clean_generated_reply(
            analysis.suggested_ack, self.rules.persona.forbidden_phrases
        )
        to_email = resolve_safe_reply_recipient(msg)
        reply_all = (
            vip_rule.reply_all if vip_rule.reply_all is not None else self.settings.vip_reply_all
        )
        cc_emails = resolve_reply_cc(msg, self.settings.user_email, to_email, reply_all)

        thread_acks = await self.db.get_thread_ack_count(msg.thread_id, msg.from_email)
        auto_sends_today = await self.db.get_daily_counter("auto_sends")
        paused = await self.is_paused(now=now)

        allowed, block_reasons = evaluate_vip_auto_ack_gates(
            settings=self.settings,
            vip_rule=vip_rule,
            msg=msg,
            clean_body=sanitized.text,
            analysis=analysis,
            cleaned_ack=cleaned_ack,
            local_injection_signals=local_signals,
            prompt_guard_flagged=prompt_guard_flagged,
            thread_ack_count=thread_acks,
            auto_sends_today=auto_sends_today,
            is_paused=paused,
            now=now,
        )
        if is_bootstrap_backlog:
            allowed = False
            block_reasons.append("bootstrap_backlog_no_auto_send")
        if not_mine:
            allowed = False
            block_reasons.append(not_mine)
        reading = HumanTriageResult(
            needs_answer=analysis.needs_answer,
            title=analysis.title,
            summary=analysis.summary,
            suggestion=analysis.suggestion,
            urgency="act_now" if analysis.intent == "urgent_call_now" else "watch",
        )
        await self.desk.record(conv, reading, is_vip=True)

        # If VIP email is purely aimed at someone else (e.g., passive CC), send an FYI ping without drafting
        if not_mine or (analysis.intent == "not_directed_at_user" and not allowed):
            await self.approvals.notify_noc_alert(
                tier="watch",
                rule_name=f"vip_cc_fyi:{vip_rule.name}",
                sender=msg.from_name or msg.from_email,
                subject=msg.subject,
                snippet=analysis.summary or msg.snippet[:200],
            )
            await self.db.mark_processed(
                msg.id, msg.thread_id, msg.from_email, msg.subject, "vip", act_label, "vip_not_directed_fyi"
            )
            return "vip_not_directed_fyi"

        # Create Gmail draft immediately (unless dry_run or empty ack)
        draft_id = ""
        if not self.settings.dry_run and cleaned_ack:
            draft_id = await self.mail.create_reply_draft(
                msg, cleaned_ack, to_email=to_email, cc_emails=cc_emails
            )
            if self.settings.label_ai_drafted:
                await self.mail.apply_labels(msg.id, add_labels=[self.settings.label_ai_drafted])

        ts = now or utc_now()
        action_id = uuid.uuid4().hex[:10]
        expires_at = (ts + timedelta(hours=self.settings.approval_ttl_hours)).isoformat(timespec="seconds")

        if allowed:
            min_d = (
                vip_rule.delay_min_seconds
                if vip_rule.delay_min_seconds is not None
                else self.settings.ack_delay_min_seconds
            )
            max_d = (
                vip_rule.delay_max_seconds
                if vip_rule.delay_max_seconds is not None
                else self.settings.ack_delay_max_seconds
            )
            if max_d < min_d:
                max_d = min_d
            delay_s = random.randint(min_d, max_d)
            send_after = (ts + timedelta(seconds=delay_s)).isoformat(timespec="seconds")

            action = PendingAction(
                id=action_id,
                kind="vip_delayed_ack",
                message_id=msg.id,
                thread_id=msg.thread_id,
                recipient=to_email,
                cc=", ".join(cc_emails),
                subject=msg.subject,
                draft_id=draft_id,
                draft_body=cleaned_ack,
                original_summary=analysis.summary or msg.snippet[:200],
                rule_name=vip_rule.name,
                status="pending",
                send_after=send_after,
                expires_at=expires_at,
                telegram_chat_id=None,
                telegram_message_id=None,
                rfc_message_id=msg.rfc_message_id,
                references=msg.references,
                vip_email=msg.from_email,
                created_at=ts.isoformat(timespec="seconds"),
                updated_at=ts.isoformat(timespec="seconds"),
            )
            await self.db.create_pending_action(action)
            tg_ref = await self.approvals.notify_vip_delayed_ack(action, delay_seconds=delay_s)
            if tg_ref:
                await self.db.update_pending_action(
                    action_id, telegram_chat_id=tg_ref[0], telegram_message_id=tg_ref[1]
                )
            await self.db.mark_processed(
                msg.id,
                msg.thread_id,
                msg.from_email,
                msg.subject,
                "vip",
                act_label,
                "vip_delayed_ack_queued",
                summary=analysis.summary or msg.snippet[:260],
            )
            await self.db.record_audit(
                "vip_delayed_ack_queued",
                msg.id,
                msg.thread_id,
                {"action_id": action_id, "delay_s": delay_s, "provider": provider_note},
            )
            self.events.publish(
                "vip_ack_queued",
                {
                    "action_id": action_id,
                    "thread_id": msg.thread_id,
                    "recipient": to_email,
                    "subject": msg.subject,
                    "send_after": send_after,
                    "draft_body": cleaned_ack,
                    "signal_class": "vip_boss",
                },
            )
            return "vip_delayed_ack_queued"

        # Downgraded to Telegram approval / draft-only (safe fallback)
        notes = f"Intent: {analysis.intent} ({analysis.confidence:.0%}) | Held: {', '.join(block_reasons)}"
        action = PendingAction(
            id=action_id,
            kind="approval_draft",
            message_id=msg.id,
            thread_id=msg.thread_id,
            recipient=to_email,
            cc=", ".join(cc_emails),
            subject=msg.subject,
            draft_id=draft_id,
            draft_body=cleaned_ack or "(No automatic reply suggested — review in Gmail)",
            original_summary=analysis.summary or msg.snippet[:200],
            rule_name=f"VIP: {vip_rule.name}",
            status="pending",
            send_after=None,
            expires_at=expires_at,
            telegram_chat_id=None,
            telegram_message_id=None,
            rfc_message_id=msg.rfc_message_id,
            references=msg.references,
            vip_email=msg.from_email,
            created_at=ts.isoformat(timespec="seconds"),
            updated_at=ts.isoformat(timespec="seconds"),
        )
        await self.db.create_pending_action(action)
        tg_ref = await self.approvals.notify_approval_card(action, urgency="act_now", notes=notes)
        if tg_ref:
            await self.db.update_pending_action(
                action_id, telegram_chat_id=tg_ref[0], telegram_message_id=tg_ref[1]
            )
        await self.db.mark_processed(
            msg.id,
            msg.thread_id,
            msg.from_email,
            msg.subject,
            "vip",
            act_label,
            "vip_draft_needs_approval",
            summary=analysis.summary or msg.snippet[:260],
        )
        await self.db.record_audit(
            "vip_draft_needs_approval",
            msg.id,
            msg.thread_id,
            {"action_id": action_id, "block_reasons": block_reasons, "provider": provider_note},
        )
        return "vip_draft_needs_approval"

    async def _handle_general_human_message(self, msg: EmailMessage, conv: Conversation, not_mine: str) -> str:
        sanitized = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet)
        att_ctx = await self._build_attachment_context(msg, conv)
        local_signals = detect_local_injection_signals(sanitized, msg.subject)
        sender = msg.written_by or msg.from_email

        async def finish(outcome: str, label: str = "", summary: str = "") -> str:
            await self.db.mark_processed(
                msg.id, msg.thread_id, sender, msg.subject, "human", label, outcome, summary=summary[:260]
            )
            return outcome

        try:
            triage = await self.desk.understand(conv, attachments=att_ctx)
        except AllLLMProvidersExhaustedError as exc:
            log.warning("human_triage_llm_exhausted", message_id=msg.id, error=str(exc))
            await self.desk.record(conv)  # still shows in the app, just without the AI's words
            return await finish("human_llm_failed")
        await self.desk.record(conv, triage, is_vip=False)

        matched_rule: HumanRule | None = None
        if triage.matched_rule:
            for r in self.rules.human_rules:
                if r.name.lower() == triage.matched_rule.lower():
                    matched_rule = r
                    break

        # Mail somebody else is dealing with is never urgent for the user, however loud it sounds
        handled = conv.state in ("handled", "team") and bool(not_mine)
        urgency = "fyi" if handled else triage.urgency
        label = (
            matched_rule.label if (matched_rule and matched_rule.label and not handled) else self.settings.label_for_tier(urgency)
        )
        if not self.settings.dry_run and self.settings.apply_gmail_labels and label:
            add_lbls = [label, "INBOX"] if urgency == "act_now" else [label]
            await self.mail.apply_labels(msg.id, add_labels=add_lbls)

        skip = matched_rule is not None and matched_rule.action == "skip"
        if not_mine or not triage.should_respond or skip:
            if urgency == "act_now" and triage.needs_answer:
                await self.approvals.notify_noc_alert(
                    tier="act_now",
                    rule_name=matched_rule.name if matched_rule else "human_urgent_fyi",
                    sender=msg.writer_name,
                    subject=msg.subject,
                    snippet=triage.summary or msg.snippet[:200],
                )
            if not_mine:
                await self.db.record_audit("no_draft_needed", msg.id, msg.thread_id, {"why": not_mine})
            return await finish("human_triaged_no_reply", label, triage.summary or msg.snippet)

        # Written to the user and still unanswered: draft the reply (never sent by itself)
        turn = conv.turn(msg.id)
        assert turn is not None  # `look` always includes the message itself
        try:
            written = await self.desk.write(
                conv,
                turn,
                reading=triage,
                attachments=att_ctx,
                rule_instructions=matched_rule.instructions if matched_rule else "",
                tone=matched_rule.tone if matched_rule else "",
            )
        except AllLLMProvidersExhaustedError:
            return await finish("human_draft_llm_failed", label, triage.summary or msg.snippet)

        notes = f"Only you know: {written.missing}" if written.missing else written.notes
        if triage.injection_detected or local_signals:
            notes = f"⚠️ Potential prompt injection detected. {notes}".strip()

        to_email, cc_emails = self.desk.reply_targets(msg)
        action = await self.create_draft_action(
            msg,
            body=written.reply_text,
            to_email=to_email,
            cc_emails=cc_emails,
            rule_name=matched_rule.name if matched_rule else "general_human",
            summary=triage.summary or msg.snippet[:200],
        )

        should_ask = (matched_rule is None or matched_rule.action == "ask") or triage.urgency == "act_now"
        if should_ask:
            tg_ref = await self.approvals.notify_approval_card(action, urgency=triage.urgency, notes=notes)
            if tg_ref:
                await self.db.update_pending_action(
                    action.id, telegram_chat_id=tg_ref[0], telegram_message_id=tg_ref[1]
                )
        await finish("human_draft_created", label, triage.summary or msg.snippet)
        await self.db.record_audit(
            "human_draft_created",
            msg.id,
            msg.thread_id,
            {"action_id": action.id, "rule": action.rule_name, "urgency": triage.urgency},
        )
        return "human_draft_created"

    async def create_draft_action(
        self,
        msg: EmailMessage,
        *,
        body: str,
        to_email: str,
        cc_emails: list[str],
        rule_name: str,
        summary: str,
    ) -> PendingAction:
        """Saves a reply as a Gmail draft and puts it up for approval. Nothing is sent."""
        draft_id = ""
        if not self.settings.dry_run:
            draft_id = await self.mail.create_reply_draft(msg, body, to_email=to_email, cc_emails=cc_emails)
            if self.settings.label_ai_drafted:
                await self.mail.apply_labels(msg.id, add_labels=[self.settings.label_ai_drafted])
        now = utc_now()
        stamp = now.isoformat(timespec="seconds")
        action = PendingAction(
            id=uuid.uuid4().hex[:10],
            kind="approval_draft",
            message_id=msg.id,
            thread_id=msg.thread_id,
            recipient=to_email,
            cc=", ".join(cc_emails),
            subject=msg.subject,
            draft_id=draft_id,
            draft_body=body,
            original_summary=summary,
            rule_name=rule_name,
            status="pending",
            send_after=None,
            expires_at=(now + timedelta(hours=self.settings.approval_ttl_hours)).isoformat(timespec="seconds"),
            telegram_chat_id=None,
            telegram_message_id=None,
            rfc_message_id=msg.rfc_message_id,
            references=msg.references,
            vip_email="",
            created_at=stamp,
            updated_at=stamp,
        )
        await self.db.create_pending_action(action)
        self.events.publish("draft_ready", {"action_id": action.id, "thread_id": msg.thread_id, "subject": msg.subject})
        return action

    # --- Background worker: due delayed VIP acks & stale expiry ---

    async def execute_due_delayed_acks(self, now: datetime | None = None) -> list[str]:
        """Send any due VIP delayed acks after re-checking thread reply & pause state."""
        outcomes: list[str] = []
        due_actions = await self.db.list_due_delayed_acks(now=now)
        for action in due_actions:
            # Claim the action before anything else: a concurrent "Send now" / Cancel / Edit tap
            # from Telegram or the app then sees status 'sending' and backs off (no double send).
            if not await self.db.transition_pending_action(
                action.id, from_statuses={"pending"}, to_status="sending"
            ):
                outcomes.append(f"{action.id}:claimed_elsewhere")
                continue

            try:
                if await self.is_paused(now=now):
                    await self.db.update_pending_action(action.id, status="kept_draft")
                    await self.approvals.update_action_card(
                        action, "⏸️ Auto-ack skipped (bot paused) — kept in Gmail Drafts."
                    )
                    outcomes.append(f"{action.id}:paused")
                    continue

                if await self.db.get_daily_counter("auto_sends") >= self.settings.max_auto_sends_per_day:
                    await self.db.update_pending_action(action.id, status="kept_draft")
                    await self.approvals.update_action_card(
                        action, "🛑 Daily auto-send limit reached — kept in Gmail Drafts."
                    )
                    outcomes.append(f"{action.id}:daily_cap")
                    continue

                # Critical safeguard: check if user manually replied during the 90-240s delay!
                if not action.message_id.startswith("sim_") and await self.mail.has_user_replied_after(
                    action.thread_id, action.message_id, self.settings.user_email
                ):
                    await self.desk.drop_draft(action)
                    await self.db.update_pending_action(action.id, status="aborted_user_replied")
                    await self.approvals.update_action_card(
                        action, "✋ Auto-ack aborted — you already replied in this thread."
                    )
                    await self.db.record_audit(
                        "vip_auto_ack_aborted_user_replied", action.message_id, action.thread_id, {"id": action.id}
                    )
                    outcomes.append(f"{action.id}:aborted_user_replied")
                    continue
                answered_by = await self.desk.answered_meanwhile(action)
                if answered_by:
                    await self.desk.drop_draft(action)
                    await self.db.update_pending_action(action.id, status="aborted_answered", draft_id="")
                    await self.approvals.update_action_card(
                        action, f"✋ Auto-ack stopped — {answered_by} already answered."
                    )
                    await self.db.record_audit(
                        "vip_auto_ack_aborted_answered", action.message_id, action.thread_id, {"id": action.id}
                    )
                    outcomes.append(f"{action.id}:aborted_answered")
                    continue
            except Exception as exc:
                # Pre-send check failed (e.g. Gmail hiccup): release the claim so the next tick retries.
                log.warning("delayed_ack_precheck_failed", action_id=action.id, error=str(exc))
                await self.db.transition_pending_action(
                    action.id, from_statuses={"sending"}, to_status="pending"
                )
                outcomes.append(f"{action.id}:retry_later")
                continue

            try:
                sent_msg_id = await self._send_action(action)
            except Exception as exc:
                log.error("delayed_ack_send_failed", action_id=action.id, error=str(exc))
                await self.db.update_pending_action(action.id, status="failed")
                await self.approvals.update_action_card(
                    action, f"❌ Auto-ack failed to send ({exc}) — check Gmail Drafts."
                )
                outcomes.append(f"{action.id}:failed")
                continue

            # Record the send first so a later bookkeeping error can never mark a delivered reply as failed.
            await self.db.update_pending_action(action.id, status="sent", draft_id="")
            outcomes.append(f"{action.id}:sent")
            try:
                await self.db.increment_daily_counter("auto_sends")
                if action.vip_email:
                    await self.db.increment_thread_ack(action.thread_id, action.vip_email)
                await self.approvals.update_action_card(action, "✅ Auto-Ack Sent")
                await self.db.record_audit(
                    "vip_auto_ack_sent", action.message_id, action.thread_id, {"id": action.id, "sent_id": sent_msg_id}
                )
                await self._register_vip_followup(action, sent_msg_id, now=now)
                self.events.publish("action_updated", {"action_id": action.id, "status": "sent"})
                await self.desk.refresh(action.thread_id)
            except Exception as exc:
                log.error("delayed_ack_post_send_bookkeeping_failed", action_id=action.id, error=str(exc))
        return outcomes

    async def recover_interrupted_sends(self) -> int:
        """On startup, surface any reply whose send was cut off by a restart so you can check Gmail."""
        stuck = await self.db.recover_interrupted_sends()
        for action in stuck:
            await self.approvals.update_action_card(
                action, "⚠️ Bot restarted mid-send — check Gmail Sent/Drafts before resending."
            )
            self.events.publish("action_updated", {"action_id": action.id, "status": "failed"})
        if stuck:
            log.warning("interrupted_sends_recovered", count=len(stuck), ids=[a.id for a in stuck])
        return len(stuck)

    async def expire_stale_actions(self, now: datetime | None = None) -> int:
        expired = await self.db.expire_stale_pending_actions(now=now)
        for action in expired:
            await self.approvals.update_action_card(
                action, "⌛ Approval expired — Gmail draft kept intact."
            )
            self.events.publish("action_updated", {"action_id": action.id, "status": "expired"})
        return len(expired)

    # --- Follow-Up Nudge Tracker (Awaiting Your Real Update after VIP Ack) ---

    async def _register_vip_followup(
        self, action: PendingAction, sent_message_id: str, now: datetime | None = None
    ) -> FollowUpItem | None:
        if not self.settings.followup_enabled or not action.vip_email:
            return None
        ts = now or utc_now()
        remind_dt = compute_followup_remind_at(
            acked_at=ts,
            nudge_minutes=self.settings.followup_nudge_minutes,
            min_local_hour=self.settings.followup_min_local_hour,
            tz_name=self.settings.timezone,
        )
        item = FollowUpItem(
            id=uuid.uuid4().hex[:10],
            thread_id=action.thread_id,
            ack_message_id=sent_message_id or action.message_id,
            original_message_id=action.message_id,
            recipient=action.recipient,
            subject=action.subject,
            summary=action.original_summary,
            acked_at=ts.isoformat(timespec="seconds"),
            remind_at=remind_dt.isoformat(timespec="seconds"),
            status="open",
            reminded_count=0,
            updated_at=ts.isoformat(timespec="seconds"),
        )
        await self.db.create_followup(item)
        self.events.publish(
            "followup_created",
            {"id": item.id, "recipient": item.recipient, "subject": item.subject, "remind_at": item.remind_at},
        )
        return item

    async def check_due_followups(self, now: datetime | None = None) -> list[str]:
        """Nudge user if they haven't sent a real human follow-up after an auto-ack."""
        if not self.settings.followup_enabled:
            return []
        outcomes: list[str] = []
        due = await self.db.list_due_followups(now=now)
        for item in due:
            # Check if user already sent a real reply AFTER the bot's ack!
            replied = await self.mail.has_user_replied_after(
                item.thread_id, item.ack_message_id, self.settings.user_email
            )
            if replied:
                await self.db.update_followup(item.id, status="resolved")
                await self.db.record_audit(
                    "followup_auto_resolved", item.original_message_id, item.thread_id, {"id": item.id}
                )
                self.events.publish("followup_resolved", {"id": item.id, "reason": "user_replied"})
                outcomes.append(f"{item.id}:resolved")
                continue

            await self.approvals.notify_followup_nudge(item)
            await self.db.update_followup(item.id, status="reminded", increment_reminded=True)
            await self.db.record_audit(
                "followup_nudged", item.original_message_id, item.thread_id, {"id": item.id}
            )
            self.events.publish(
                "followup_nudged",
                {"id": item.id, "thread_id": item.thread_id, "recipient": item.recipient, "subject": item.subject},
            )
            outcomes.append(f"{item.id}:nudged")
        return outcomes

    async def mark_followup_done(self, followup_id: str) -> str:
        item = await self.db.get_followup(followup_id)
        if not item:
            return "Follow-up not found."
        await self.db.update_followup(followup_id, status="resolved")
        self.events.publish("followup_resolved", {"id": followup_id, "reason": "manual"})
        return "✅ Follow-up marked done."

    async def snooze_followup(
        self, followup_id: str, minutes: int = 60, now: datetime | None = None
    ) -> str:
        item = await self.db.get_followup(followup_id)
        if not item:
            return "Follow-up not found."
        ts = now or utc_now()
        next_at = (ts + timedelta(minutes=max(5, minutes))).isoformat(timespec="seconds")
        await self.db.update_followup(followup_id, status="open", remind_at=next_at)
        self.events.publish("followup_snoozed", {"id": followup_id, "remind_at": next_at})
        return f"⏰ Follow-up snoozed for {minutes}m."

    # --- Stale AI Draft Auto-Cleanup (borrowed from inbox-zero) ---

    async def cleanup_stale_drafts(self, now: datetime | None = None) -> list[str]:
        """Delete untouched AI drafts when user already replied manually or after N days."""
        if self.settings.dry_run:
            return []
        ts = now or utc_now()
        max_days = self.settings.stale_draft_cleanup_days
        cleaned: list[str] = []

        for action in await self.db.list_actions_with_active_drafts():
            if not action.draft_id:
                continue
            # 1. If user already replied manually in Gmail, clean up our obsolete draft!
            if await self.mail.has_user_replied_after(
                action.thread_id, action.message_id, self.settings.user_email
            ):
                await self.desk.drop_draft(action)
                await self.db.update_pending_action(
                    action.id, status="cleaned_user_replied", draft_id=""
                )
                await self.approvals.update_action_card(
                    action, "🧹 Draft auto-cleaned — you already replied in Gmail."
                )
                cleaned.append(f"{action.id}:user_replied")
                continue

            # 2. If older than stale_draft_cleanup_days, remove stale untouched AI draft
            if max_days > 0:
                try:
                    created = datetime.fromisoformat(action.created_at)
                    if created.tzinfo is None:
                        created = created.replace(tzinfo=timezone.utc)
                    if ts - created >= timedelta(days=max_days):
                        await self.desk.drop_draft(action)
                        await self.db.update_pending_action(
                            action.id, status="cleaned_stale", draft_id=""
                        )
                        cleaned.append(f"{action.id}:stale")
                except ValueError:
                    pass
        return cleaned

    # --- Scheduled & On-Demand NOC Morning Brief ---

    async def generate_morning_brief(
        self, *, lookback_hours: int | None = None, now: datetime | None = None
    ) -> MorningBriefData:
        agenda = await self.calendar_agenda(now=now)
        return await build_morning_brief(
            self.settings, self.db, lookback_hours=lookback_hours, now=now, agenda=agenda
        )

    async def calendar_agenda(self, now: datetime | None = None, *, days: int = 2) -> list[str]:
        """Upcoming meetings across Work + Personal iCal, or [] when disconnected. Never raises."""
        if self.calendar is None:
            return []
        try:
            return await self.calendar.agenda_lines(now=now, days=days)
        except Exception as exc:  # the brief and chat must work without a calendar
            log.warning("calendar_agenda_failed", error=str(exc)[:200])
            return []

    async def maybe_send_scheduled_morning_brief(self, now: datetime | None = None) -> bool:
        last_date = await self.db.get_kv(KV_LAST_BRIEF_DATE)
        fire, local_date = should_fire_morning_brief(self.settings, last_date, now=now)
        if not fire:
            return False
        brief = await self.generate_morning_brief(now=now)
        await self.approvals.notify_morning_brief(brief.html_text)
        await self.db.set_kv(KV_LAST_BRIEF_DATE, local_date)
        self.events.publish("morning_brief", brief.to_dict())
        log.info("morning_brief_sent", local_date=local_date, total=brief.total_processed)
        return True

    # --- Claude Duet-Style Conversational Agent Chat ---

    async def _enrich_device_action(self, result: dict[str, Any]) -> dict[str, Any]:
        """Enrich any device_action (deterministic OR LLM-emitted) with playable Spotify :play URIs, VIP aliases, and Memory defaults."""
        action = result.get("device_action")
        if not isinstance(action, dict) or not action:
            return result
        atype = str(action.get("type") or "").strip().lower()
        if atype == "spotify_play":
            q = str(action.get("query") or "").strip()
            if q and not action.get("spotify_uri"):
                try:
                    resolved = await resolve_spotify_playable_uri(q)
                    if resolved:
                        sp_uri, sp_label = resolved
                        action["spotify_uri"] = sp_uri
                        action["resolved_title"] = sp_label
                        result["answer"] = f"Playing {sp_label} on Spotify."
                        result["suggested_action_label"] = f"Play: {sp_label[:34]}"
                        result["highlights"] = [f"Spotify: {sp_label}"]
                except Exception:
                    pass
        elif atype in {"call_dial", "whatsapp_draft", "sms_draft"}:
            contact = str(action.get("contact") or "").strip()
            has_num = bool(str(action.get("number") or action.get("phone") or "").strip())
            mems: list[dict[str, Any]] = []
            try:
                mems = await self.db.list_memories(limit=50)
            except Exception:
                mems = []
            if atype == "call_dial" and not str(action.get("sim") or "").strip():
                def_sim = lookup_memory_default_sim(mems)
                if def_sim:
                    action["default_sim"] = def_sim
            if contact and not has_num:
                aliases: list[str] = [contact]
                if contact.lower() in {"boss", "manager", "lead"} and self.rules.vip_senders:
                    vip_name = (self.rules.vip_senders[0].name or "").strip()
                    if vip_name and vip_name.lower() not in {"boss", "vip", "manager"}:
                        aliases.insert(0, vip_name)
                        action["contact_aliases"] = aliases
                for alias in aliases:
                    mem_phone = lookup_memory_phone(mems, alias)
                    if mem_phone:
                        action["fallback_number"] = mem_phone
                        break
        return result

    async def speech_vocabulary(self) -> list[str]:
        """Names for speech recognition to expect, refreshed every 15 minutes."""
        cached = self._speech_vocab
        if cached is None or utc_now() - cached[0] > timedelta(minutes=15):
            emails = await self.db.search_processed(start=utc_now() - timedelta(days=60), limit=2000)
            cached = self._speech_vocab = (utc_now(), build_speech_vocabulary(self.rules, emails))
        return cached[1]

    def _chat_row(self, similar: list[dict[str, Any]]) -> str:
        """One email (or a run of repeats) as a context line. Dates matter: "08:10" could be last Tuesday."""
        row = similar[0]
        try:
            when = _to_local(datetime.fromisoformat(str(row["processed_at"])), self.settings.timezone)
            stamp = when.strftime("%a %d %b %H:%M")
        except ValueError:
            stamp = str(row.get("processed_at"))[:16]
        badge = CATEGORY_NAMES.get(str(row["category"]), str(row["category"]))
        # Which routine reports repeated is noise; which nodes are down is the answer
        repeats = f" (x{len(similar)} similar)" if badge == "FYI" and len(similar) > 1 else describe_repeats(similar)
        summary = f" :: {str(row['summary'])[:160]}" if row.get("summary") else ""
        return f"  - [{badge}] {stamp} | {row['sender']} | {str(row['subject'])[:90]}{repeats}{summary}"

    async def _read_email_for_chat(self, message_id: str) -> tuple[str, str, list[dict[str, Any]]]:
        """Body of one email, cleaned and wrapped as untrusted, its subject and its files. "" when it can't be read in time."""
        if message_id in self._chat_body_cache:
            return self._chat_body_cache[message_id]
        try:
            msg = await asyncio.wait_for(self.mail.get_message(message_id), timeout=4.0)
        except Exception as exc:  # chat still works from the summary line
            log.warning("chat_email_read_failed", error=type(exc).__name__)
            return "", "", []
        if msg is None:
            return "", "", []
        clean = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=1300)
        received = _to_local(msg.received_at, self.settings.timezone)
        sent = received.strftime("%a %d %b %H:%M")
        text = wrap_untrusted_email(
            sender=f"{msg.from_name or msg.from_email} (received {sent})",
            to_list=msg.to_emails[:4],
            cc_list=msg.cc_emails[:3],
            subject=msg.subject,
            body=anchor_relative_days(clean.text or msg.snippet, received),
        )
        if len(self._chat_body_cache) >= 64:
            self._chat_body_cache.pop(next(iter(self._chat_body_cache)))
        found = self._chat_body_cache[message_id] = (
            text, msg.subject, [a for a in msg.attachments or [] if is_meaningful_attachment(a)]
        )
        return found

    async def _recall_emails(
        self, question: str, history: list[dict[str, str]], local_now: datetime
    ) -> tuple[list[str], bool]:
        """Context lines for the emails or period this question is about, and whether they answer it."""
        window = time_window(question, local_now)
        terms = search_terms(question, history)
        lines: list[str] = []

        hits: list[dict[str, Any]] = []
        since = window.start if window else local_now - timedelta(days=90)
        until = window.end if window else None
        if terms:
            rows = await self.db.search_processed(patterns=like_patterns(terms), start=since, end=until)
            hits = [row for _, row in rank_emails(rows, terms)]
        if not hits and re.search(r"\b(?:boss|manager|vips?)\b", question, re.IGNORECASE):
            hits = await self.db.search_processed(categories=("vip",), start=since, end=until, limit=20)

        if not hits and terms and is_work_question(question):
            # Older than the bot, or archived before it ran: ask Gmail itself
            query = gmail_query(terms, window)
            try:
                found = await asyncio.wait_for(self.mail.search_messages(query, 4), timeout=5.0) if query else []
            except Exception as exc:
                log.warning("chat_gmail_search_failed", error=type(exc).__name__)
                found = []
            hits = [
                {
                    "message_id": m.id, "sender": m.from_raw or m.from_email, "subject": m.subject,
                    "summary": m.snippet, "category": "inbox", "processed_at": m.received_at.isoformat(),
                }
                for m in found
            ]

        if hits:
            where = f" from {window.label}" if window else ""
            lines.append(f"EMAILS MATCHING THIS QUESTION{where} (best match first, {len(hits)} found):")
            lines += [self._chat_row(g) for g in group_similar(hits[:40], limit=8)]
            lines += await self._full_text(hits[:2], question)
        elif window is not None and (is_work_question(question) or not (terms or window.label == "today")):
            rows = await self.db.search_processed(start=window.start, end=window.end, limit=600)
            tally: dict[str, int] = {}
            for row in rows:
                name = CATEGORY_NAMES.get(str(row["category"]), str(row["category"]))
                tally[name] = tally.get(name, 0) + 1
            counts = ", ".join(f"{n} {name}" for name, n in tally.items()) or "none"
            lines.append(f"EMAILS FROM {window.label.upper()}: {len(rows)} total ({counts}). Repeats grouped:")
            lines += [self._chat_row(g) for g in group_similar(rows)]
            lines += await self._full_text([r for r in rows if r["category"] == "vip"][:2], question)
        else:
            if terms and is_work_question(question):
                lines.append(
                    f"No email mentions {', '.join(terms)} by name. If the list below covers what was asked, "
                    "answer from it; otherwise say nothing was found."
                )
            return lines, False
        return lines, True

    async def _full_text(self, rows: list[dict[str, Any]], question: str) -> list[str]:
        mails = await asyncio.gather(*(self._read_email_for_chat(str(r["message_id"])) for r in rows))
        lines = ["Full text of the best matches:", *(text for text, _, _ in mails if text)]
        files = [
            (str(row["message_id"]), f', attached to "{subject[:80]}"', att)
            for row, (_, subject, atts) in zip(rows, mails, strict=True)
            for att in atts
        ]
        # Files of people's mail were read when it arrived. A report nobody opened yet takes a moment, so
        # only wait for it when the question is about it.
        asked = bool(_ABOUT_FILES_RE.search(question))
        if not asked:
            files = [f for f in files if await self.db.get_attachment_analysis(_file_key(f[0], f[2]))]
        text = await self._files_text(files, about=question, max_chars=CHAT_FILE_CHARS, most=4, patience=22.0)
        if text:  # a stranger's words stay marked as data, also when they come in a file
            lines.append(f"<untrusted_email>\n{text.replace('</untrusted_email>', '[/untrusted_email]')}\n</untrusted_email>")
        return lines if len(lines) > 1 else []

    async def _build_chat_context(self, question: str, history: list[dict[str, str]]) -> str:
        """What the model needs for this question, most relevant first, kept short so answers stay fast."""
        local_now = _to_local(utc_now(), self.settings.timezone)
        low_q = question.lower()
        cal_days = 7 if re.search(
            r"\b(?:calendar|meetings?|schedule|agenda|events?|week|weekend|busy|free|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b",
            low_q,
        ) else 2
        agenda, (recalled, answered) = await asyncio.gather(
            self.calendar_agenda(days=cal_days), self._recall_emails(question, history, local_now)
        )
        about_work = answered or is_work_question(question)

        all_memories = await self.db.list_memories(limit=80)
        rel_memories = select_relevant_memories(all_memories, query_text=question, limit=6)
        open_tasks = await self.db.list_personal_tasks(status="open", limit=10)

        # The model has no clock of its own: give it one for "how long until 6pm"-style questions
        lines: list[str] = [f"Current local time: {local_now.strftime('%A %d %B %Y, %H:%M')} ({self.settings.timezone})"]
        if agenda:
            lines.append(f"Calendar (next {cal_days} days, read-only):")
            lines.extend(f"  - {a}" for a in agenda[:20])
        if rel_memories:
            lines.append(format_memories_for_prompt(rel_memories))
        if open_tasks:
            lines.append(f"Open Personal Tasks & Reminders ({len(open_tasks)}):")
            for t in open_tasks[:6]:
                rem_tag = f" [due {t['remind_at'][:16]}]" if t.get("remind_at") else ""
                lines.append(f"  - [{t['category']}/{t['priority']}] {t['title']}{rem_tag}")
        if not about_work:
            # Everyday question: no inbox at all. Faster, cheaper, and nothing to drag in off-topic.
            return redact_for_cloud_llm("\n".join(lines)).text[:3000]

        lines += recalled

        metrics = await self.db.get_today_metrics()
        pending = await self.db.list_open_pending_actions()
        followups = await self.db.list_open_followups()
        sla = await self.get_sla_radar()
        lines.append(
            f"Status: VIP Auto-Ack {'on' if self.settings.vip_auto_ack_enabled else 'off'} | "
            f"Paused: {await self.is_paused()} | Watch Quiet: {await self.is_watch_quiet()} | Today's metrics (UTC): {metrics}"
        )
        if sla.get("items"):
            lines.append(f"Boss SLA & Silence Risk ({sla['critical_count']} critical, {sla['elevated_count']} elevated):")
            for item in sla["items"][:5]:
                lines.append(
                    f"  - [{item['risk'].upper()}] {item['person']} ({item['minutes_waiting']}m waiting) | {item['subject'][:55]}"
                )
        try:
            lines += await self.desk.for_chat(question)
        except Exception as exc:  # one part that fails must not cost the whole answer
            log.warning("chat_context_failed", error=repr(exc)[:200])
        if pending:
            lines.append(f"Open Pending Approvals/Countdowns ({len(pending)}):")
            for p in pending[:8]:
                lines.append(
                    f"  - [{p.kind}/{p.status}] To: {p.recipient} | Subj: {p.subject[:60]} | Draft: {p.draft_body[:120]}"
                )
        if followups:
            lines.append(f"Open Follow-Ups Awaiting Real Update ({len(followups)}):")
            for f in followups[:8]:
                lines.append(f"  - [{f.status}] {f.recipient} | {f.subject[:60]} | Acked: {f.acked_at}")
        if re.search(r"\b(?:who|whose|whom|handles?|owner|responsible|contact)\b", low_q):
            tribal = await self.db.list_tribal_owners(limit=15)
            if tribal:
                lines.append("Team Owners (Who handles what):")
                for tr in tribal[:8]:
                    lines.append(
                        f"  - {tr['topic_label']} -> {tr['owner_name']} <{tr['owner_email']}> ({tr['mention_count']}x)"
                    )
        if not answered:
            # A quiet-looking boss email from yesterday matters more than the last 100 routine reports
            urgent = await self.db.search_processed(
                start=local_now - timedelta(days=3), categories=("vip", "noc_act_now"), limit=60
            )
            seen = {r["message_id"] for r in urgent}
            recent = [r for r in await self.db.list_processed_messages(limit=120) if r["message_id"] not in seen]
            lines.append("VIP and ACT NOW emails from the last 3 days, then the newest others (repeats grouped):")
            lines += [self._chat_row(g) for g in group_similar(urgent + recent, limit=18)]
            lines += await self._full_text([r for r in urgent if r["category"] == "vip"][:2], question)
        context = "\n".join(lines)
        limit = 7500 + (CHAT_FILE_CHARS + 1500 if "[ATTACHED FILES CONTENT]" in context else 0)
        return redact_for_cloud_llm(context).text[:limit]

    async def chat_with_agent(
        self,
        message: str,
        *,
        history: list[dict[str, str]] | None = None,
        on_screen: str = "",
        can_operate: bool = False,
        overheard: bool = False,
    ) -> dict[str, object]:
        """Unified Jarvis brain: handles Memory Vault, Timed Reminders, Tribal Lookups, and live mailbox Q&A."""
        clean_msg = (message or "").strip()
        if overheard and not await self._said_to_jarvis(clean_msg, history or []):
            return {"answer": "", "for_me": False, "suggested_action": "none", "device_action": None, "highlights": []}

        # 1. Instant 'Remember that ...' -> Long-Term Memory Vault
        rem_fact = detect_remember_intent(clean_msg)
        if rem_fact:
            mem = await self.add_memory(rem_fact, source="jarvis_chat")
            return {
                "answer": f"Saved to your Memory Vault [{mem['category'].upper()} · {mem['subject_key']}]: \"{mem['content']}\". I'll automatically use this in future drafts, playbooks, and briefings.",
                "suggested_action": "none",
                "suggested_action_label": "",
                "highlights": [f"Memory saved: {mem['subject_key']}"],
                "provider": "jarvis_memory",
                "model": "local",
                "latency_ms": 1,
            }

        # 2. Instant 'Remind me ...' / 'Add task ...' -> Personal Brain Dump & Timed Reminders
        task_txt = detect_reminder_intent(clean_msg)
        if task_txt:
            task = await self.add_personal_task(task_txt)
            when = f" (reminder at {task['remind_at'][:16].replace('T', ' ')} UTC)" if task.get("remind_at") else ""
            return {
                "answer": f"Got it — added to your Personal Tasks: \"{task['title']}\"{when}. I'll ping you on Android & Telegram when it's due.",
                "suggested_action": "none",
                "suggested_action_label": "",
                "highlights": [f"Task: {task['title']}"],
                "provider": "jarvis_tasks",
                "model": "local",
                "latency_ms": 1,
            }

        # 3. Iron Man Jarvis Hands & Live World Tools:
        # Device actions (Spotify, Maps, Food, Alarm/Timer, Flashlight, Open App),
        # Live FX/GHS/Gold/Crypto, Exact Time, Rain/Weather, News, Schedule, Web Search.
        food_hint = "auto"
        ride_hint = "auto"
        low_clean = clean_msg.lower()
        if any(w in low_clean for w in ("order", "food", "jollof", "pizza", "burger", "waakye", "eat", "hungry", "ride", "bolt", "uber", "yango", "cab", "taxi")):
            try:
                mems = await self.db.list_memories(limit=30)
                joined_mem = " ".join(str(m.get("content") or "").lower() for m in mems)
                for k, v in (("bolt food", "bolt_food"), ("glovo", "glovo"), ("hubtel", "hubtel"), ("chowdeck", "chowdeck")):
                    if k in joined_mem:
                        food_hint = v
                        break
                for k, v in (("bolt", "bolt"), ("uber", "uber"), ("yango", "yango")):
                    if f"{k} " in joined_mem or f"use {k}" in joined_mem or f"is {k}" in joined_mem:
                        if k != "bolt" or "bolt food" not in joined_mem:
                            ride_hint = v
                            break
            except Exception:
                pass

        dev_res = detect_device_action(
            clean_msg,
            food_app_hint=food_hint,
            ride_app_hint=ride_hint,
            now=_to_local(utc_now(), self.settings.timezone),
        )
        if dev_res is not None:
            return await self._enrich_device_action(dev_res)

        if is_market_query(clean_msg):
            return await answer_live_market(clean_msg)

        if is_time_query(clean_msg):
            return answer_live_time(clean_msg, default_tz=self.settings.timezone)

        if is_weather_query(clean_msg):
            return await answer_live_weather(clean_msg)

        if is_news_query(clean_msg):
            return await answer_ghana_news(clean_msg)

        if is_schedule_plan_query(clean_msg):
            open_tasks = await self.db.list_personal_tasks(status="open", limit=12)
            sla = await self.get_sla_radar()
            ops_events = await self.db.list_ops_events(include_past=False, limit=6)
            cal_agenda = await self.calendar_agenda(days=2)
            return await answer_schedule_planner(
                llm=self.llm,
                user_request=clean_msg,
                open_tasks=open_tasks,
                sla_items=sla.get("items") or [],
                ops_events=ops_events,
                calendar_events=cal_agenda,
                tz_name=self.settings.timezone,
            )

        # With an app open, "search for ..." means in that app
        if is_web_search_query(clean_msg) and not (can_operate and on_screen):
            return await answer_web_search(llm=self.llm, user_query=clean_msg)

        snapshot = await self._build_chat_context(clean_msg, history or [])
        sys_p, usr_p = build_agent_chat_prompts(
            persona=self.rules.persona,
            context_snapshot=snapshot,
            user_message=clean_msg,
            history=history or [],
            on_screen=on_screen,
            can_operate=can_operate,
        )
        res = await self.llm.generate_structured(
            system_prompt=sys_p,
            user_prompt=usr_p,
            response_model=AgentChatResult,
            temperature=0.25,
            fast=True,
        )
        # The snapshot above holds text from strangers' emails, so the model's action is only a suggestion
        device_action = sanitize_llm_device_action(
            res.data.device_action, message=clean_msg, history=history, can_operate=can_operate
        )
        answer = res.data.answer
        if device_action is None and res.data.device_action:
            log.warning("llm_device_action_rejected", type=str(res.data.device_action.get("type"))[:30])
            answer = "I couldn't match that to something I can safely do on your phone. Say who or what exactly, and I'll try again."
        elif device_action is not None and device_action["type"] == "call_dial":
            who = device_action["contact"] or device_action["number"]
            answer = f"I've got {who} ready in your dialer. Tap call when you're ready."
        out: dict[str, Any] = {
            "answer": answer,
            "suggested_action": res.data.suggested_action,
            "suggested_action_label": res.data.suggested_action_label,
            "highlights": res.data.highlights,
            "device_action": device_action,
            "provider": res.provider,
            "model": res.model,
            "latency_ms": res.latency_ms,
        }
        return await self._enrich_device_action(out)

    async def _said_to_jarvis(self, heard: str, history: list[dict[str, str]]) -> bool:
        try:
            res = await self.llm.generate_structured(
                system_prompt=attention.SYSTEM_PROMPT,
                user_prompt=attention.build_user_prompt(heard, history),
                response_model=attention.AttentionDecision,
                temperature=0.0,
                fast=True,
            )
        except AllLLMProvidersExhaustedError:
            return False  # butting into somebody's conversation is worse than having to be called again
        return res.data.for_me

    async def decide_dictation(
        self, phrase: str, *, written: str = "", title: str = "", named: bool = False
    ) -> list[dict[str, str]]:
        """Is [phrase] words for the note, or an order about it? See engine/dictation.py."""
        phrase = " ".join(phrase.split())
        try:
            res = await self.llm.generate_structured(
                system_prompt=dictation.SYSTEM_PROMPT,
                user_prompt=dictation.build_user_prompt(phrase, written, title=title, named=named),
                response_model=dictation.DictationDecision,
                temperature=0.1,
                fast=True,
            )
        except AllLLMProvidersExhaustedError:
            return [{"do": "type", "text": phrase}]  # never lose what was said
        return dictation.tidy_decision(res.data, phrase=phrase, written=written)

    async def next_phone_step(
        self,
        *,
        goal: str,
        app: str,
        screen: list[dict[str, Any]],
        history: list[str],
        user_said: list[str],
        installed: list[str],
    ) -> dict[str, Any]:
        """The next thing to press or type for [goal]. Raises AllLLMProvidersExhaustedError when no AI answers."""
        shown = [
            {**el, **{k: redact_screen_text(str(el[k])) for k in ("label", "value") if el.get(k)}} for el in screen
        ]
        steps_so_far = list(history)
        for _ in range(2):
            res = await self.llm.generate_structured(
                system_prompt=autopilot.SYSTEM_PROMPT,
                user_prompt=autopilot.build_user_prompt(
                    goal=goal, app=app, screen=shown, history=steps_so_far, user_said=user_said, installed=installed
                ),
                response_model=autopilot.PhoneStep,
                temperature=0.1,
                fast=True,
            )
            wrong = autopilot.check_step(res.data, shown, goal=goal, app=app)
            if not wrong:
                return {**res.data.model_dump(exclude={"why"}), "latency_ms": res.latency_ms}
            steps_so_far.append(f"your last choice did not work: {wrong}")
        return {"do": "wait", "id": -1, "text": "", "submit": False, "say": "Looking again", "latency_ms": res.latency_ms}

    # --- Interactive button actions (called by TelegramApprovalChannel) ---

    async def _send_action(self, action: PendingAction) -> str:
        if self.settings.dry_run or action.message_id.startswith("sim_"):
            return "simulated_sent" if action.message_id.startswith("sim_") else "dry_run_sent"
        if action.draft_id:
            return await self.mail.send_draft(action.draft_id)
        stub = EmailMessage(
            id=action.message_id,
            thread_id=action.thread_id,
            rfc_message_id=action.rfc_message_id,
            references=action.references,
            subject=action.subject,
        )
        cc_list = [x.strip() for x in action.cc.split(",") if x.strip()]
        return await self.mail.send_reply(stub, action.draft_body, to_email=action.recipient, cc_emails=cc_list)

    async def _already_handled_note(self, action_id: str) -> str:
        current = await self.db.get_pending_action(action_id)
        return f"Already {current.status}." if current else "Action not found."

    async def approve_and_send(self, action_id: str) -> str:
        action = await self.db.get_pending_action(action_id)
        if not action:
            return "Action not found."
        prev_status = action.status
        # Atomic claim: only one of Telegram / app / delayed-ack ticker can ever send this action.
        if not await self.db.transition_pending_action(
            action.id, from_statuses=OPEN_ACTION_STATUSES, to_status="sending"
        ):
            return await self._already_handled_note(action.id)

        try:
            sent_msg_id = await self._send_action(action)
        except Exception:
            # Release the claim so the user can retry the send.
            await self.db.transition_pending_action(
                action.id, from_statuses={"sending"}, to_status=prev_status
            )
            raise
        await self.db.update_pending_action(action.id, status="sent", draft_id="")
        if action.vip_email:
            await self.db.increment_thread_ack(action.thread_id, action.vip_email)
        await self.db.increment_daily_counter("manual_approved_sends")
        await self.approvals.update_action_card(action, "✅ Sent")
        await self.db.record_audit("action_sent_by_user", action.message_id, action.thread_id, {"id": action.id, "sent_id": sent_msg_id})
        if action.kind == "vip_delayed_ack" and action.vip_email:
            await self._register_vip_followup(action, sent_msg_id)
        self.events.publish("action_updated", {"action_id": action.id, "status": "sent"})
        await self.desk.refresh(action.thread_id)
        return "✅ Reply sent!"

    async def cancel_or_keep_draft(self, action_id: str) -> str:
        action = await self.db.get_pending_action(action_id)
        if not action:
            return "Action not found."
        new_status = "cancelled" if action.kind == "vip_delayed_ack" else "kept_draft"
        if not await self.db.transition_pending_action(
            action.id, from_statuses=OPEN_ACTION_STATUSES, to_status=new_status
        ):
            return await self._already_handled_note(action.id)
        banner = (
            "✖️ Auto-ack cancelled — kept in Gmail Drafts."
            if new_status == "cancelled"
            else "📝 Kept in Gmail Drafts (not sent)."
        )
        await self.approvals.update_action_card(action, banner)
        return banner

    async def discard_action(self, action_id: str) -> str:
        action = await self.db.get_pending_action(action_id)
        if not action:
            return "Action not found."
        prev_status = action.status
        if not await self.db.transition_pending_action(
            action.id, from_statuses=OPEN_ACTION_STATUSES, to_status="discarded"
        ):
            return await self._already_handled_note(action.id)
        if action.draft_id and not self.settings.dry_run:
            try:
                await self.mail.delete_draft(action.draft_id)
            except Exception:
                await self.db.transition_pending_action(
                    action.id, from_statuses={"discarded"}, to_status=prev_status
                )
                raise
        await self.approvals.update_action_card(action, "🗑️ Draft discarded.")
        return "🗑️ Draft deleted."

    async def begin_edit(self, action_id: str) -> tuple[bool, str]:
        action = await self.db.get_pending_action(action_id)
        if not action:
            return False, "Action not found."
        # Switching status to 'editing' immediately halts any pending auto-ack countdown!
        if not await self.db.transition_pending_action(
            action.id,
            from_statuses=OPEN_ACTION_STATUSES,
            to_status="editing",
            kind="approval_draft",
            send_after=None,
        ):
            return False, await self._already_handled_note(action.id)
        await self.approvals.update_action_card(
            action, "✏️ Auto-send paused. Reply in this chat with your edit instruction (or prefix with `raw:` to set exact text)."
        )
        return True, "✏️ Send your revision instructions in chat."

    async def apply_edit_instruction(self, action_id: str, instruction: str) -> PendingAction | None:
        action = await self.db.get_pending_action(action_id)
        if not action or action.status != "editing":
            return None

        text_in = instruction.strip()
        if text_in.lower().startswith("raw:"):
            revised = text_in[4:].strip()
        else:
            sys_p, usr_p = build_revision_prompts(
                persona=self.rules.persona,
                subject=action.subject,
                original_summary=action.original_summary,
                current_draft=action.draft_body,
                user_instruction=text_in,
            )
            try:
                res = await self.llm.generate_structured(
                    system_prompt=sys_p,
                    user_prompt=usr_p,
                    response_model=DraftReplyResult,
                    temperature=0.25,
                )
                revised = clean_generated_reply(
                    res.data.reply_text, self.rules.persona.forbidden_phrases
                )
            except AllLLMProvidersExhaustedError as exc:
                # Never turn the user's *instruction* into the email body. Leave the draft untouched
                # (still in 'editing') so they can retry or set exact text with `raw:`.
                log.warning("draft_revision_llm_unavailable", action_id=action.id, error=str(exc))
                raise RevisionUnavailableError(
                    "AI is offline, so your draft is unchanged. "
                    "Reply with `raw: <exact text>` to set the text yourself, or try again later."
                ) from exc

        if not revised:
            revised = action.draft_body

        stub = EmailMessage(
            id=action.message_id,
            thread_id=action.thread_id,
            rfc_message_id=action.rfc_message_id,
            references=action.references,
            subject=action.subject,
        )
        cc_list = [x.strip() for x in action.cc.split(",") if x.strip()]
        # Safety: skip Gmail draft update for simulated test actions
        draft_id = action.draft_id
        if not self.settings.dry_run and not action.message_id.startswith("sim_"):
            if draft_id:
                draft_id = await self.mail.update_reply_draft(
                    draft_id, stub, revised, to_email=action.recipient, cc_emails=cc_list
                )
            else:
                draft_id = await self.mail.create_reply_draft(
                    stub, revised, to_email=action.recipient, cc_emails=cc_list
                )

        await self.db.update_pending_action(
            action.id, draft_id=draft_id, draft_body=revised, status="pending", kind="approval_draft"
        )
        updated = await self.db.get_pending_action(action.id)
        if updated:
            tg_ref = await self.approvals.notify_approval_card(
                updated, urgency="act_now", notes="Updated draft ready — tap Send when happy."
            )
            if tg_ref:
                await self.db.update_pending_action(
                    updated.id, telegram_chat_id=tg_ref[0], telegram_message_id=tg_ref[1]
                )
                updated = await self.db.get_pending_action(updated.id)
        return updated

    # --- v2.0 War-Room Incidents, Handover, Analytics, Runbooks & Magic Reply ---

    async def _load_resolved_incidents(self) -> dict[str, str]:
        raw = await self.db.get_kv(KV_RESOLVED_INCIDENTS)
        if not raw:
            return {}
        try:
            data = json.loads(raw)
            return data if isinstance(data, dict) else {}
        except ValueError:
            return {}

    async def get_live_incidents(self, *, hours: int = 24) -> list[dict[str, Any]]:
        since = (utc_now() - timedelta(hours=hours)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        resolved = await self._load_resolved_incidents()
        return build_live_incidents(rows, resolved_map=resolved)

    async def resolve_incident(self, incident_key: str) -> dict[str, Any]:
        resolved = await self._load_resolved_incidents()
        now_iso = utc_now_iso()
        resolved[incident_key] = now_iso
        # Keep only most recent 100 resolutions so kv_state stays tiny
        if len(resolved) > 100:
            items = sorted(resolved.items(), key=lambda kv: kv[1], reverse=True)[:100]
            resolved = dict(items)
        await self.db.set_kv(KV_RESOLVED_INCIDENTS, json.dumps(resolved))
        self.events.publish("incident_resolved", {"key": incident_key, "resolved_at": now_iso})
        await self.db.record_audit("incident_resolved", "", "", {"key": incident_key})
        return {"key": incident_key, "status": "resolved", "resolved_at": now_iso}

    async def get_shift_handover(self, *, hours: int = 12) -> dict[str, Any]:
        since = (utc_now() - timedelta(hours=hours)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        resolved = await self._load_resolved_incidents()
        incidents = build_live_incidents(rows, resolved_map=resolved)
        followups = await self.db.list_open_followups()
        pending = await self.db.list_open_pending_actions()
        return build_shift_handover(
            incidents=incidents,
            followups=followups,
            pending=pending,
            messages=rows,
            hours=hours,
            tz_name=self.settings.timezone,
            owner_name=self.rules.persona.display_name,
        )

    async def get_analytics(self, *, days: int = 7) -> dict[str, Any]:
        since = (utc_now() - timedelta(days=days)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        pending_rows = await self.db.list_pending_since(since)
        followup_rows = await self.db.list_followups_since(since)
        return build_analytics(
            messages=rows,
            followups=followup_rows,
            pending_rows=pending_rows,
            days=days,
            tz_name=self.settings.timezone,
        )

    async def get_message_context(
        self, message_id: str, *, subject: str = "", clean_body: str = ""
    ) -> dict[str, Any]:
        """Extract clickable NOC entities, matching personal Runbook notes, and past similar incidents."""
        entities = extract_entities(subject, clean_body)
        entity_values = [e["value"] for e in entities if e["type"] in {"server", "client", "sender_id", "case_id"}]
        # Add significant words from subject for matching
        search_text = f"{subject} {clean_body[:1500]} {' '.join(entity_values)}"
        runbooks = await self.db.find_matching_runbooks(search_text)

        keywords = list(dict.fromkeys(entity_values))
        if not keywords and subject:
            for tok in subject.replace(":", " ").replace("-", " ").split():
                if len(tok) >= 5 and tok.lower() not in {"report", "daily", "hourly", "alert", "email", "delivery"}:
                    keywords.append(tok)
                if len(keywords) >= 3:
                    break
        similar = await self.db.list_similar_processed(keywords, exclude_message_id=message_id, limit=5)
        return {
            "entities": entities,
            "runbooks": runbooks,
            "similar_history": similar,
        }

    async def generate_magic_reply(
        self,
        message_id: str,
        *,
        rough_notes: str,
        tone: str = "professional",
    ) -> dict[str, str]:
        """Expand 5-word engineer notes into a crisp NALO Solutions email reply grounded in thread context."""
        if message_id.startswith("sim_"):
            sender_name = "Team Lead"
            sender_email = "lead@company.example.com"
            subject = "Re: Daily SMSC Report [SIMULATED TEST]"
            body_text = "Expected counts for deadend1 and 2, and smsboc_kannel1 and 2, should be more than 1.4 million."
        else:
            msg = await self.mail.get_message(message_id)
            if msg is None:
                raise LookupError("Message not found in mailbox.")
            conv = await self.desk.look(msg)
            turn = conv.turn(msg.id)
            if turn is None:
                raise LookupError("Message not found in mailbox.")
            try:
                written = await self.desk.write(
                    conv, turn, notes=rough_notes, tone=tone,
                    attachments=await self._build_attachment_context(msg, conv, about=rough_notes),
                )
            except AllLLMProvidersExhaustedError:
                return {
                    "reply_text": rough_notes.strip(),
                    "rationale": "No AI service answered, so these are your own words.",
                    "provider": "local:fallback",
                }
            return {
                "reply_text": written.reply_text or rough_notes.strip(),
                "rationale": f"Only you know: {written.missing}" if written.missing else written.notes,
                "provider": "conversation",
            }

        audience = "boss" if tone == "boss" else self._audience_for_email(sender_email)
        dna_prompt = await self.get_writing_dna_prompt(audience=audience)
        sys_p, usr_p = build_magic_reply_prompts(
            persona=self.rules.persona,
            sender_name=sender_name,
            sender_email=sender_email,
            subject=subject,
            sanitized_body=body_text,
            rough_notes=rough_notes,
            tone=tone,
            writing_dna_prompt=dna_prompt,
        )
        try:
            res = await self.llm.generate_structured(
                system_prompt=sys_p,
                user_prompt=usr_p,
                response_model=DraftReplyResult,
                temperature=0.25,
            )
            polished = clean_generated_reply(res.data.reply_text, self.rules.persona.forbidden_phrases)
            return {
                "reply_text": polished or rough_notes.strip(),
                "rationale": res.data.notes,
                "provider": f"{res.provider}:{res.model}",
            }
        except AllLLMProvidersExhaustedError:
            return {
                "reply_text": rough_notes.strip(),
                "rationale": "LLM offline — using your raw text directly.",
                "provider": "local:fallback",
            }

    async def send_or_draft_direct_reply(
        self,
        message_id: str,
        *,
        body_text: str,
        mode: str = "draft",
        to_override: str | None = None,
        cc: list[str] | None = None,
    ) -> dict[str, Any]:
        """Send or save a threaded Gmail reply directly from Karl Duet's Message Reader."""
        if message_id.startswith("sim_"):
            return {"status": f"simulated_{mode}", "message_id": message_id, "to": to_override or "lead@company.example.com"}
        msg = await self.mail.get_message(message_id)
        if msg is None:
            raise LookupError("Message not found in mailbox.")
        to_email, everyone = self.desk.reply_targets(msg)
        to_email = (to_override or "").strip() or to_email
        # Without a list from the app, everybody already on the mail stays on it
        copies = [e for e in (everyone if cc is None else cc) if e and e != to_email]
        if not to_email:
            raise ValueError("Could not determine safe reply recipient.")

        if self.settings.dry_run:
            return {"status": f"dry_run_{mode}", "to": to_email, "cc": copies}

        if mode == "send":
            sent_id = await self.mail.send_reply(msg, body_text.strip(), to_email=to_email, cc_emails=copies)
            await self.db.increment_daily_counter("manual_approved_sends")
            await self.db.record_audit("direct_reply_sent", msg.id, msg.thread_id, {"to": to_email, "sent_id": sent_id})
            self.events.publish("action_updated", {"message_id": msg.id, "status": "replied"})
            await self.desk.refresh(msg.thread_id)
            return {"status": "sent", "sent_id": sent_id, "to": to_email, "cc": copies}

        draft_id = await self.mail.create_reply_draft(msg, body_text.strip(), to_email=to_email, cc_emails=copies)
        await self.db.record_audit("direct_draft_saved", msg.id, msg.thread_id, {"to": to_email, "draft_id": draft_id})
        return {"status": "draft_saved", "draft_id": draft_id, "to": to_email, "cc": copies}

    async def forward_to_colleague(
        self,
        message_id: str,
        *,
        to_email: str,
        note: str = "",
    ) -> dict[str, Any]:
        """Forward an email or NOC alert to a colleague directly from Karl Duet."""
        if message_id.startswith("sim_"):
            return {"status": "simulated_forwarded", "to": to_email}
        msg = await self.mail.get_message(message_id)
        if msg is None:
            raise LookupError("Message not found in mailbox.")
        if self.settings.dry_run:
            return {"status": "dry_run_forwarded", "to": to_email}
        sent_id = await self.mail.forward_message(msg, to_email=to_email.strip(), note=note)
        await self.db.record_audit("message_forwarded", msg.id, msg.thread_id, {"to": to_email.strip(), "sent_id": sent_id})
        return {"status": "forwarded", "sent_id": sent_id, "to": to_email.strip()}

    async def quick_mark_read(self, message_id: str, *, archive: bool = False) -> dict[str, Any]:
        """Mark a single message read (and optionally archive it out of Inbox)."""
        remove = ["UNREAD", "INBOX"] if archive else ["UNREAD"]
        if not self.settings.dry_run and not message_id.startswith("sim_"):
            await self.mail.apply_labels(message_id, remove_labels=remove)
        await self.db.record_audit("message_quick_action", message_id, "", {"archive": archive})
        return {"message_id": message_id, "marked_read": True, "archived": archive}

    async def quick_snooze_message(
        self,
        message_id: str,
        *,
        minutes: int = 30,
        subject: str = "",
        sender: str = "",
    ) -> FollowUpItem:
        """Turn any message into a timed follow-up reminder so you get nudged in N minutes."""
        now_dt = utc_now()
        remind_dt = now_dt + timedelta(minutes=minutes)
        thread_id = message_id
        subj = subject
        recip = sender
        if not message_id.startswith("sim_") and (not subj or not recip):
            msg = await self.mail.get_message(message_id)
            if msg:
                thread_id = msg.thread_id
                subj = subj or msg.subject
                recip = recip or msg.from_email
        item = FollowUpItem(
            id=f"snz_{uuid.uuid4().hex[:8]}",
            thread_id=thread_id,
            ack_message_id=message_id,
            original_message_id=message_id,
            recipient=recip or "Snoozed Alert",
            subject=subj or "Snoozed Email",
            summary=f"Snoozed for {minutes}m from Karl Duet.",
            acked_at=now_dt.isoformat(timespec="seconds"),
            remind_at=remind_dt.isoformat(timespec="seconds"),
            status="open",
            reminded_count=0,
            updated_at=now_dt.isoformat(timespec="seconds"),
        )
        await self.db.create_followup(item)
        self.events.publish("followup_created", {"id": item.id, "subject": item.subject, "remind_at": item.remind_at})
        return item

    # --- v2.1 Features: Live Blasts, Weekly Proof-of-Work Digest, Plain-English Rule Builder, Smart Escalations ---

    async def get_live_blasts(self, *, hours: int = 24) -> list[dict[str, Any]]:
        since = (utc_now() - timedelta(hours=hours)).isoformat(timespec="seconds")
        snaps = await self.db.list_blast_snapshots_since(since)
        return aggregate_blast_campaigns(snaps)

    async def get_weekly_digest(self, *, days: int = 7) -> dict[str, Any]:
        analytics = await self.get_analytics(days=days)
        incidents = await self.get_live_incidents(hours=days * 24)
        blasts = await self.get_live_blasts(hours=days * 24)
        return build_weekly_digest(
            analytics=analytics,
            incidents=incidents,
            blasts=blasts,
            owner_name=self.rules.persona.display_name,
            tz_name=self.settings.timezone,
            days=days,
        )

    async def maybe_send_scheduled_weekly_digest(self, now: datetime | None = None) -> bool:
        """Send Friday 17:00 Proof-of-Work Weekly Digest once per ISO week."""
        last_week = await self.db.get_kv(KV_LAST_WEEKLY_DIGEST)
        week_key = should_fire_weekly_digest(
            last_sent_iso_week=last_week,
            tz_name=self.settings.timezone,
            now=now,
        )
        if not week_key:
            return False
        digest = await self.get_weekly_digest(days=7)
        await self.approvals.notify_system_alert(digest["report_text"])
        await self.db.set_kv(KV_LAST_WEEKLY_DIGEST, week_key)
        self.events.publish("weekly_digest_ready", {"week": week_key, "total": digest["total_triaged"]})
        await self.db.record_audit("weekly_digest_sent", "", "", {"week": week_key})
        return True

    async def propose_rule_from_english(self, instruction: str) -> dict[str, Any]:
        """Compile plain English into a validated rule + dry-run against the last 100 real emails."""
        existing_names = [r.name for r in self.rules.noc_rules] + [v.name for v in self.rules.vip_senders]
        sys_p, usr_p = build_rule_proposal_prompts(
            instruction=instruction,
            existing_rule_names=existing_names,
        )
        res = await self.llm.generate_structured(
            system_prompt=sys_p,
            user_prompt=usr_p,
            response_model=RuleProposalLLM,
            temperature=0.15,
        )
        proposal = res.data.model_dump(mode="python")
        history = await self.db.list_processed_messages(limit=100)
        sim = simulate_rule_against_history(proposal, history)
        return {
            "proposal": proposal,
            "simulation": sim,
            "provider": f"{res.provider}:{res.model}",
        }

    async def apply_proposed_rule(self, proposal: dict[str, Any]) -> dict[str, Any]:
        """Validate, append/update rules.yaml, and hot-reload the proposed rule."""
        kind = str(proposal.get("rule_kind") or "noc_rule")
        updated = self.rules.model_copy(deep=True)
        if kind == "vip_sender":
            raw_vip = proposal.get("vip_sender") or {}
            vip_obj = VipSenderRule.model_validate(raw_vip)
            updated.vip_senders = [v for v in updated.vip_senders if v.name != vip_obj.name]
            updated.vip_senders.insert(0, vip_obj)
            applied_name = vip_obj.name
        else:
            raw_noc = proposal.get("noc_rule") or {}
            noc_obj = NocRule.model_validate(raw_noc)
            updated.noc_rules = [r for r in updated.noc_rules if r.name != noc_obj.name]
            updated.noc_rules.insert(0, noc_obj)
            applied_name = noc_obj.name

        save_rules(self.settings.rules_path, updated)
        self.reload_rules(updated)
        await self.db.record_audit("rule_applied_from_english", "", "", {"kind": kind, "name": applied_name})
        return {"status": "applied", "kind": kind, "name": applied_name}

    async def get_suggested_escalation(
        self,
        *,
        subject: str,
        clean_body: str,
        entities: list[dict[str, str]],
        whatsapp_text: str = "",
    ) -> dict[str, Any] | None:
        await self.db.ensure_default_escalation_routes()
        routes = await self.db.list_escalation_routes()
        return match_escalation_route(
            subject=subject,
            clean_body=clean_body,
            entities=entities,
            routes=routes,
            whatsapp_text=whatsapp_text,
        )

    # --- v3.0 Engines: Thread Timeline, Predictions, Owed Commitments, Endpoint Health Monitor ---

    async def _maybe_record_commitment(self, msg: EmailMessage, *, is_vip: bool = False) -> None:
        san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=2500)
        found = extract_owed_commitment(
            subject=msg.subject,
            body=san.text or msg.snippet,
            sender_email=msg.written_by,
            user_email=self.settings.user_email,
            user_aliases=self.settings.alias_list(),
            is_vip=is_vip,
        )
        if not found:
            return
        cid = f"cmt_{msg.id[:12]}"
        await self.db.upsert_commitment(
            commitment_id=cid,
            message_id=msg.id,
            thread_id=msg.thread_id,
            sender=msg.writer_name,
            subject=msg.subject,
            excerpt=found["excerpt"],
            kind=found["kind"],
            due_hint=found["due_hint"],
        )

    async def reconcile_open_commitments(self) -> int:
        """Auto-close open Owed Replies the exact second the user replies in that Gmail thread."""
        open_items = await self.db.list_open_commitments(limit=30)
        closed = 0
        for item in open_items:
            tid = str(item.get("thread_id") or "")
            mid = str(item.get("message_id") or "")
            if not tid or mid.startswith("sim_"):
                continue
            try:
                replied = await self.mail.has_user_replied_after(tid, mid, self.settings.user_email)
            except Exception:
                continue
            if replied:
                await self.db.resolve_commitment(str(item["id"]), status="auto_replied")
                closed += 1
        return closed

    async def scan_recent_inbox_for_commitments(self) -> int:
        """Scan recent human & VIP messages in SQLite to populate Owed Replies on demand."""
        rows = await self.db.list_processed_messages(limit=60)
        added = 0
        for row in rows:
            if row.get("category") not in {"vip", "human"}:
                continue
            mid = str(row.get("message_id") or "")
            if not mid or mid.startswith("sim_"):
                continue
            msg = await self.mail.get_message(mid)
            if not msg:
                continue
            if self.desk.why_no_draft(await self.desk.look(msg), msg.id):
                continue
            before = len(await self.db.list_open_commitments())
            await self._maybe_record_commitment(msg, is_vip=(row.get("category") == "vip"))
            after = len(await self.db.list_open_commitments())
            if after > before:
                added += 1
        return added

    async def get_message_thread_timeline(self, message_id: str) -> dict[str, Any]:
        """Return full chronological Gmail thread + 'Teammate Already Replied' detection."""
        if message_id.startswith("sim_"):
            return {
                "thread_id": "sim_thr",
                "message_count": 2,
                "teammate_replied": {
                    "replied": False,
                    "by": "",
                    "email": "",
                    "at": "",
                    "snippet": "",
                },
                "messages": [
                    {
                        "id": "sim_root",
                        "from": "NALO NOC <nalo-noc@nalovas.com>",
                        "from_name": "NALO NOC",
                        "from_email": "nalo-noc@nalovas.com",
                        "is_self": False,
                        "is_teammate": False,
                        "received_at": "2026-12-15T05:12:00+00:00",
                        "clean_body": "Daily SMSC Report for 2026-12-15.",
                        "is_target": False,
                    },
                    {
                        "id": message_id,
                        "from": "Team Lead <lead@company.example.com>",
                        "from_name": "Team Lead",
                        "from_email": "lead@company.example.com",
                        "is_self": False,
                        "is_teammate": True,
                        "received_at": "2026-12-15T07:16:00+00:00",
                        "clean_body": "@OnCall please find out why the counts here on the report are lower.",
                        "is_target": True,
                    },
                ],
            }

        target = await self.mail.get_message(message_id)
        if target is None:
            raise LookupError("Message not found in mailbox.")

        raw_msgs = await self.mail.get_thread_messages(target.thread_id)
        if not raw_msgs:
            raw_msgs = [target]

        user_email = self.settings.user_email.lower().strip()
        user_domain = user_email.split("@", 1)[1] if "@" in user_email else ""

        timeline: list[dict[str, Any]] = []
        seen_target = False
        teammate_reply: dict[str, Any] = {
            "replied": False,
            "by": "",
            "email": "",
            "at": "",
            "snippet": "",
            "is_self": False,
        }

        for m in raw_msgs:
            m_email = m.written_by
            is_self = bool(user_email and m_email == user_email) or m.has_label("SENT")
            m_domain = m_email.split("@", 1)[1] if "@" in m_email else ""
            is_teammate = bool(user_domain and m_domain == user_domain and not is_self)
            san = sanitize_email_content(m.body_text, m.body_html, m.snippet, max_chars=2500)
            clean = san.text or m.snippet
            ts_iso = m.received_at.isoformat(timespec="seconds")

            if seen_target and (is_self or (is_teammate and m_email != target.written_by)) and not m.has_label("DRAFT"):
                teammate_reply = {
                    "replied": True,
                    "by": "You" if is_self else m.writer_name,
                    "email": m_email,
                    "at": ts_iso,
                    "snippet": clean[:180],
                    "is_self": is_self,
                }
            if m.id == message_id:
                seen_target = True

            timeline.append(
                {
                    "id": m.id,
                    "from": m.from_raw or m.from_email,
                    "from_name": m.writer_name,
                    "from_email": m_email,
                    "is_self": is_self,
                    "is_teammate": is_teammate,
                    "received_at": ts_iso,
                    "clean_body": clean,
                    "is_target": m.id == message_id,
                }
            )

        return {
            "thread_id": target.thread_id,
            "message_count": len(timeline),
            "teammate_replied": teammate_reply,
            "messages": timeline,
        }

    async def get_predictive_warnings(self, *, days: int = 7) -> list[dict[str, Any]]:
        since = (utc_now() - timedelta(days=days)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        return detect_predictive_warnings(rows)

    async def run_endpoint_monitors_once(self) -> list[dict[str, Any]]:
        """Probe all enabled user-configured HTTP endpoints and fire Outage Storm alerts on failure."""
        endpoints = await self.db.list_monitored_endpoints()
        results: list[dict[str, Any]] = []
        for ep in endpoints:
            if not ep.get("enabled"):
                continue
            res = await probe_http_endpoint(
                url=str(ep["url"]),
                method=str(ep.get("method") or "GET"),
                expected_status=int(ep.get("expected_status") or 200),
            )
            prev_status, fail_streak = await self.db.record_endpoint_probe(
                str(ep["id"]),
                ok=res["ok"],
                status_code=res["status_code"],
                latency_ms=res["latency_ms"],
                error=res["error"],
            )
            if not res["ok"] and fail_streak == 2:
                err_label = res["error"] or f"HTTP {res['status_code']}"
                msg = f"🔴 ENDPOINT DOWN: {_h(ep['name'])} ({_h(ep['url'])}) — {_h(err_label)} ({res['latency_ms']}ms)"
                await self.approvals.notify_system_alert(msg)
                self.events.publish(
                    "email_processed",
                    {
                        "message_id": f"mon_{ep['id']}",
                        "category": "noc_act_now",
                        "rule": "endpoint_down",
                        "subject": f"[DOWN] {ep['name']}",
                        "sender": str(ep["url"]),
                        "summary": res["error"] or f"HTTP {res['status_code']}",
                        "notified": True,
                        "signal_class": "outage_storm",
                    },
                )
            elif res["ok"] and prev_status == "down":
                msg = f"🟢 ENDPOINT RECOVERED: {_h(ep['name'])} ({_h(ep['url'])}) — HTTP {res['status_code']} ({res['latency_ms']}ms)"
                await self.approvals.notify_system_alert(msg)
                self.events.publish("monitor_recovered", {"id": ep["id"], "name": ep["name"]})

            results.append({"id": ep["id"], "name": ep["name"], **res})
        return results

    # =========================================================================
    # v4.0 Superpowers:
    # 1. 'What Do I Do Next?' AI Troubleshooting Playbook & Findings Writer
    # 2. Autonomous Watch Missions
    # 3. Root-Cause Blast-Radius Correlator + 1-Tap RCA Post-Mortem
    # 4. Karl's Writing DNA Clone
    # 5. Attachment & Error-Screenshot Vision Brain
    # 6. Maintenance Shield & Ops Deadline Calendar
    # 7. Pre-Warmed Ghost Drafts & 06:45 AM 'Beat the Boss' Pre-Shift Brief
    # =========================================================================

    def _audience_for_email(self, sender_email: str) -> str:
        low = (sender_email or "").lower()
        vip_set = {e.lower() for v in self.rules.vip_senders for e in v.emails}
        if low in vip_set:
            return "boss"
        domain = self.settings.user_email.split("@", 1)[1].lower() if "@" in self.settings.user_email else "nalosolutions.com"
        own = {domain, *(d.strip().lower().lstrip("@") for d in self.settings.team_domains.split(",") if d.strip())}
        if low.rsplit("@", 1)[-1].rstrip(">") in own:
            return "teammate"
        return "client"

    # --- 1. 'What Do I Do Next?' Action Playbook ---

    async def get_or_generate_playbook(
        self, message_id: str, *, force_refresh: bool = False
    ) -> dict[str, Any]:
        if not force_refresh:
            cached = await self.db.get_message_playbook(message_id)
            if cached:
                return cached

        if message_id.startswith("sim_"):
            sender = "Team Lead <lead@company.example.com>"
            subject = "Daily SMSC Report"
            clean_body = (
                "Expected counts for deadend1 and 2, and smsboc_kannel1 and 2, should be more than 1.4 million. "
                "The SMSes were sent from the testbed server. Please find out why the counts here on the report are lower."
            )
            thread_ctx = ""
        else:
            msg = await self.mail.get_message(message_id)
            if msg is None:
                raise LookupError("Message not found in mailbox.")
            san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=3000)
            att_ctx = await self._build_attachment_context(msg)
            full_raw = f"{san.text or msg.snippet}\n\n{att_ctx}".strip() if att_ctx else (san.text or msg.snippet)
            sender = msg.from_raw or msg.from_email
            subject = msg.subject
            clean_body = redact_for_cloud_llm(full_raw).text
            # Pull brief thread context so playbook knows if teammates already posted clues
            thread_lines: list[str] = []
            if msg.thread_id:
                try:
                    tmsgs = await self.mail.get_thread_messages(msg.thread_id)
                    for tm in tmsgs[-5:]:
                        tsan = sanitize_email_content(tm.body_text, tm.body_html, tm.snippet, max_chars=400)
                        thread_lines.append(f"[{tm.from_name or tm.from_email}]: {tsan.text[:320]}")
                except Exception:
                    pass
            thread_ctx = "\n".join(thread_lines)

        ents_list = extract_entities(subject, clean_body)
        ents_dict = {
            "hosts": [e["value"] for e in ents_list if e["type"] == "server"],
            "banks": [e["value"] for e in ents_list if e["type"] == "client"],
            "ips": [e["value"] for e in ents_list if e["type"] == "ip"],
            "msisdns": [e["value"] for e in ents_list if e["type"] == "msisdn"],
            "job_ids": [e["value"] for e in ents_list if e["type"] in {"case_id", "lb_id"}],
        }
        ctx = await self.get_message_context(message_id, subject=subject, clean_body=clean_body)
        routes = await self.db.list_escalation_routes()
        matched_route = match_escalation_route(
            subject=subject, clean_body=clean_body, entities=ents_list, routes=routes
        )
        esc_hint = (
            f"{matched_route['team_name']} ({matched_route['email']})"
            if matched_route
            else ""
        )

        pb = await generate_action_playbook(
            llm=self.llm,
            persona=self.rules.persona,
            sender=sender,
            subject=subject,
            sanitized_body=clean_body,
            thread_context=f"{thread_ctx}\n\n{await self.get_memory_prompt(f'{subject} {clean_body[:500]}')}".strip(),
            entities=ents_dict,
            runbook_notes=ctx.get("runbooks") or [],
            similar_history=ctx.get("similar_history") or [],
            escalation_hint=esc_hint,
        )
        pb["message_id"] = message_id
        pb["deja_vu"] = await self.get_message_deja_vu(message_id, subject=subject, body_text=clean_body)
        await self.db.save_message_playbook(message_id, pb)
        return pb

    async def toggle_playbook_step(
        self, message_id: str, step_id: str, done: bool
    ) -> dict[str, Any]:
        pb = await self.db.get_message_playbook(message_id)
        if not pb:
            raise LookupError("Playbook not found; generate it first.")
        for st in pb.get("steps") or []:
            if str(st.get("id")) == step_id:
                st["done"] = bool(done)
        await self.db.save_message_playbook(message_id, pb)
        return pb

    async def draft_playbook_findings_update(
        self, message_id: str, *, user_findings: str
    ) -> dict[str, Any]:
        pb = await self.db.get_message_playbook(message_id)
        goal = str((pb or {}).get("plain_english_goal") or "")
        done_steps = [
            str(s.get("title") or "")
            for s in ((pb or {}).get("steps") or [])
            if s.get("done")
        ]
        if message_id.startswith("sim_"):
            sender = "Team Lead <lead@company.example.com>"
            sender_email = "lead@company.example.com"
            subject = "Daily SMSC Report"
        else:
            msg = await self.mail.get_message(message_id)
            if msg is None:
                raise LookupError("Message not found in mailbox.")
            sender = msg.from_raw or msg.from_email
            sender_email = msg.from_email
            subject = msg.subject

        audience = self._audience_for_email(sender_email)
        dna_prompt = await self.get_writing_dna_prompt(audience=audience)
        return await draft_findings_update_reply(
            llm=self.llm,
            persona=self.rules.persona,
            sender=sender,
            subject=subject,
            plain_english_goal=goal,
            completed_steps=done_steps,
            user_findings=user_findings,
            writing_dna_prompt=dna_prompt,
            audience=audience,
        )

    # --- 2. Autonomous Watch Missions ---

    async def list_watch_missions(self, *, status: str | None = None) -> list[dict[str, Any]]:
        await self.db.expire_due_watch_missions()
        return await self.db.list_watch_missions(status=status)

    async def create_watch_mission_from_text(
        self,
        instruction: str,
        *,
        thread_id: str = "",
        sender_hint: str = "",
        subject_hint: str = "",
    ) -> dict[str, Any]:
        spec = await compile_watch_mission(
            llm=self.llm,
            instruction=instruction,
            thread_id=thread_id,
            sender_hint=sender_hint,
            subject_hint=subject_hint,
        )
        created = await self.db.create_watch_mission(spec)
        self.events.publish("mission_updated", {"id": created["id"], "status": "active", "title": created["title"]})
        return created

    async def cancel_watch_mission(self, mission_id: str) -> bool:
        ok = await self.db.cancel_watch_mission(mission_id)
        if ok:
            self.events.publish("mission_updated", {"id": mission_id, "status": "cancelled"})
        return ok

    async def _evaluate_watch_missions_for_message(self, msg: EmailMessage) -> None:
        try:
            active = await self.db.list_watch_missions(status="active", limit=30)
            if not active:
                return
            san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=2400)
            for m in active:
                matched, reason = evaluate_mission_against_email(
                    m,
                    message_id=msg.id,
                    thread_id=msg.thread_id,
                    sender_email=msg.from_email,
                    subject=msg.subject,
                    body_text=san.text or msg.snippet,
                    user_email=self.settings.user_email,
                )
                if not matched:
                    continue
                hits, min_hits, triggered = await self.db.record_mission_hit(
                    str(m["id"]), summary=reason, message_id=msg.id
                )
                if not triggered:
                    continue

                sig = "outage_storm" if m.get("action_mode") in {"alert_storm", "draft_escalation"} else "vip_boss"
                alert_msg = (
                    f"🎯 <b>WATCH MISSION TRIGGERED:</b> {_h(m['title'])}\n"
                    f"<b>Match ({hits}/{min_hits}):</b> {_h(reason)}\n"
                    f"<b>From:</b> {_h(msg.from_name or msg.from_email)}"
                )
                await self.approvals.notify_system_alert(alert_msg)
                self.events.publish(
                    "email_processed",
                    {
                        "message_id": msg.id,
                        "category": "vip" if sig == "vip_boss" else "noc_act_now",
                        "rule": "watch_mission_triggered",
                        "subject": f"🎯 {m['title']}",
                        "sender": msg.from_name or msg.from_email,
                        "summary": reason,
                        "notified": True,
                        "signal_class": sig,
                    },
                )
                self.events.publish("mission_triggered", {"id": m["id"], "title": m["title"], "reason": reason})

                # Optional auto-draft escalation into approval queue (never auto-sends without Karl!)
                if m.get("action_mode") == "draft_escalation":
                    esc_to = str(m.get("escalation_to") or "").strip()
                    if not esc_to:
                        routes = await self.db.list_escalation_routes()
                        mr = match_escalation_route(
                            subject=msg.subject,
                            clean_body=san.text,
                            entities=extract_entities(msg.subject, san.text),
                            routes=routes,
                        )
                        esc_to = str(mr["email"]) if mr else (msg.from_email or "")
                    if esc_to:
                        now_dt = utc_now()
                        aid = f"msn_{uuid.uuid4().hex[:8]}"
                        act = PendingAction(
                            id=aid,
                            kind="approval_draft",
                            message_id=msg.id,
                            thread_id=msg.thread_id,
                            recipient=esc_to,
                            cc="",
                            subject=f"Escalation: {msg.subject[:70]}",
                            draft_id="",
                            draft_body=(
                                f"Hi Team,\n\nTrigger alert from NOC monitoring ({m['title']}): {reason}.\n"
                                f"Please check the affected route/service and advise on status."
                            ),
                            original_summary=reason,
                            rule_name=f"Watch Mission: {m['title']}",
                            status="pending",
                            send_after=None,
                            expires_at=(now_dt + timedelta(hours=4)).isoformat(timespec="seconds"),
                            telegram_chat_id=None,
                            telegram_message_id=None,
                            rfc_message_id=msg.rfc_message_id,
                            references=msg.references,
                            vip_email="",
                            created_at=now_dt.isoformat(timespec="seconds"),
                            updated_at=now_dt.isoformat(timespec="seconds"),
                        )
                        await self.db.create_pending_action(act)
                        self.events.publish("action_updated", {"action_id": aid, "status": "pending"})
        except Exception as exc:
            log.warning("watch_mission_eval_failed", error=str(exc))

    async def tick_watch_missions(self) -> int:
        """Expire old watch missions and check blast stall/completion missions."""
        expired = await self.db.expire_due_watch_missions()
        try:
            active = await self.db.list_watch_missions(status="active", limit=20)
            blast_missions = [m for m in active if m.get("trigger_type") == "blast_complete_or_stall"]
            if blast_missions:
                blasts = await self.get_live_blasts(hours=24)
                for m in blast_missions:
                    jid = str(m.get("metric_entity") or m.get("target_keyword") or "").lower()
                    for b in blasts:
                        if jid and jid not in f"{b.get('job_id', '')} {b.get('account', '')}".lower():
                            continue
                        if b.get("status") == "stalled" or float(b.get("delivered_pct") or 0.0) >= 99.0:
                            reason = (
                                f"Blast {b.get('account')} (#{b.get('job_id')}) is "
                                f"{'STALLED' if b.get('status') == 'stalled' else 'COMPLETE'} at {b.get('delivered_pct')}%"
                            )
                            _, _, trig = await self.db.record_mission_hit(
                                str(m["id"]), summary=reason, message_id=str(b.get("latest_message_id") or "")
                            )
                            if trig:
                                await self.approvals.notify_system_alert(f"🎯 <b>WATCH MISSION:</b> {_h(reason)}")
                                self.events.publish("mission_triggered", {"id": m["id"], "title": m["title"], "reason": reason})
                            break
        except Exception as exc:
            log.debug("watch_mission_tick_error", error=str(exc))
        return expired

    # --- 3. Root-Cause Blast-Radius Correlator + 1-Tap RCA ---

    async def get_root_cause_correlations(self, *, hours: int = 24) -> list[dict[str, Any]]:
        since = (utc_now() - timedelta(hours=hours)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        return correlate_root_causes(rows)

    async def get_rca_report(self, cluster_id: str, *, hours: int = 48) -> dict[str, str]:
        clusters = await self.get_root_cause_correlations(hours=hours)
        for c in clusters:
            if c.get("id") == cluster_id:
                return build_rca_report(c)
        raise LookupError("Correlated incident cluster not found.")

    # --- 4. Karl's Writing DNA Clone ---

    async def get_writing_dna(self) -> dict[str, Any]:
        raw = await self.db.get_kv(KV_WRITING_DNA)
        if not raw:
            return {
                "enabled": False,
                "learned_at": "",
                "sample_count": 0,
                "bucket_counts": {"boss": 0, "teammate": 0, "client": 0},
                "overall_style": "Not learned yet — tap 'Learn From Sent Mail' to clone your real writing voice.",
                "boss_voice": {"greeting_examples": [], "signoff_examples": [], "tone_summary": "", "signature_phrases": [], "avg_words": 20},
                "teammate_voice": {"greeting_examples": [], "signoff_examples": [], "tone_summary": "", "signature_phrases": [], "avg_words": 24},
                "client_voice": {"greeting_examples": [], "signoff_examples": [], "tone_summary": "", "signature_phrases": [], "avg_words": 30},
                "do_use": [],
                "avoid": [],
                "provider": "none",
            }
        try:
            return json.loads(raw)
        except json.JSONDecodeError:
            return {"enabled": False, "sample_count": 0, "overall_style": ""}

    async def get_writing_dna_prompt(self, *, audience: str = "boss") -> str:
        profile = await self.get_writing_dna()
        if not profile.get("sample_count"):
            return ""
        return format_writing_dna_for_prompt(profile, audience=audience)

    async def learn_writing_dna_from_sent(self, *, max_messages: int = 35) -> dict[str, Any]:
        sent_msgs = await self.mail.fetch_sent_messages(max_results=max_messages)
        vip_set = {e.lower() for v in self.rules.vip_senders for e in v.emails}
        profile = await learn_writing_dna(
            llm=self.llm,
            sent_messages=sent_msgs,
            vip_emails=vip_set,
            user_email=self.settings.user_email,
        )
        await self.db.set_kv(KV_WRITING_DNA, json.dumps(profile, default=str))
        await self.db.record_audit("writing_dna_learned", "", "", {"samples": profile.get("sample_count", 0)})
        return profile

    async def toggle_writing_dna(self, enabled: bool) -> dict[str, Any]:
        profile = await self.get_writing_dna()
        profile["enabled"] = bool(enabled)
        await self.db.set_kv(KV_WRITING_DNA, json.dumps(profile, default=str))
        return profile

    # --- 5. Attachment & Error-Screenshot Vision Brain ---

    async def _read_file(self, message_id: str, subject: str, att: dict[str, Any], *, again: bool = False) -> dict[str, Any]:
        """What is in one attached file; read once, then remembered."""
        name = str(att.get("filename") or "attachment")
        size = int(att.get("size") or 0)
        key = _file_key(message_id, att)
        known = None if again else await self.db.get_attachment_analysis(key)
        if known is not None:
            return known
        lock = self._file_locks.setdefault(key, asyncio.Lock())
        async with lock:  # the draft and the chat may want the same file at the same moment
            known = None if again else await self.db.get_attachment_analysis(key)
            if known is not None:
                return known
            if size > MAX_FILE_BYTES:
                analysis = _unread(f"{name} is {size // 1_000_000} MB, too big for me. Open it in Gmail.")
            else:
                raw = await self.mail.get_attachment_bytes(message_id, str(att.get("attachment_id") or ""))
                if not raw:
                    return _unread("Gmail did not give me this file.")
                # The same file comes again in every reply: a signature banner, a forwarded report
                same = f"sha:{hashlib.sha256(raw).hexdigest()}"
                analysis = (None if again else await self.db.get_attachment_analysis(same)) or await analyze_attachment(
                    self.settings, raw, filename=name, mime_type=str(att.get("mime_type") or ""), email_subject=subject
                )
            # A busy AI service is no reason to remember "could not read it" for ever
            if "just now" not in analysis["summary"]:
                for k in {key, same} if size <= MAX_FILE_BYTES else {key}:
                    await self.db.save_attachment_analysis(
                        cache_key=k, message_id=message_id, filename=name, mime_type=str(att.get("mime_type") or ""),
                        size_bytes=size, analysis=analysis,
                    )
        self._file_locks.pop(key, None)
        return analysis

    async def _files_text(
        self, files: list[tuple[str, str, dict[str, Any]]], *, about: str, max_chars: int, most: int = 6, patience: float = 90.0
    ) -> str:
        """The contents of (message id, where it came from, attachment) files, cut down to what matters for [about]."""
        files = files[:most]
        if not files:
            return ""

        async def read(message_id: str, att: dict[str, Any]) -> dict[str, Any]:
            try:
                return await asyncio.wait_for(asyncio.shield(self._read_file(message_id, about[:160], att)), timeout=patience)
            except Exception as exc:
                log.warning("attachment_read_failed", message_id=message_id, error=type(exc).__name__)
                return _unread("I am still reading this file." if isinstance(exc, TimeoutError) else "I could not open this file.")

        read_files = await asyncio.gather(*(read(mid, att) for mid, _, att in files))
        # Small files in full; what they leave over goes to the long ones
        sizes = [len(str(a.get("extracted_text") or "")) for a in read_files]
        shares = [0] * len(files)
        left = max_chars
        for n, i in enumerate(sorted(range(len(files)), key=lambda i: sizes[i])):
            shares[i] = min(sizes[i], left // (len(files) - n))
            left -= shares[i]
        blocks = []
        for (_, where, att), analysis, share in zip(files, read_files, shares, strict=True):
            head = f"--- File: {att.get('filename') or 'attachment'}{where} ---"
            if analysis.get("unread"):
                blocks.append(f"{head}\nNOT READ: {analysis['summary']}")
                continue
            parts = [head, str(analysis.get("summary") or "")]
            facts = [str(f) for f in analysis.get("key_findings") or []]
            if facts:
                parts.append("Worked out from the file: " + " / ".join(facts[:8]))
            if words := excerpt(str(analysis.get("extracted_text") or ""), about, max(400, share)):
                parts.append(f"Contents:\n{words}")
            blocks.append("\n".join(parts))
        return "[ATTACHED FILES CONTENT]\n" + "\n\n".join(blocks)

    async def _build_attachment_context(
        self, msg: EmailMessage, conv: Conversation | None = None, *, about: str = "", max_chars: int = 9000
    ) -> str:
        """What is in the files of this mail, and of the mails before it in the conversation."""
        about = f"{msg.subject}\n{about}\n{msg.body_text or msg.snippet}"[:4000]
        files = [(msg.id, "", a) for a in msg.attachments or []]
        seen = {(a.get("filename"), a.get("size")) for _, _, a in files}
        for turn in reversed(conv.turns if conv else []):
            for a in turn.attachments if turn.id != msg.id else ():
                if (a.get("filename"), a.get("size")) not in seen:
                    seen.add((a.get("filename"), a.get("size")))
                    files.append((turn.id, f", sent earlier by {turn.name} on {turn.at:%a %d %b}", a))
        return await self._files_text([f for f in files if is_meaningful_attachment(f[2])], about=about, max_chars=max_chars)

    async def get_message_attachments(
        self, message_id: str, *, raw_attachments: list[dict[str, Any]] | None = None
    ) -> list[dict[str, Any]]:
        if message_id.startswith("sim_"):
            return []
        atts = raw_attachments
        if atts is None:
            msg = await self.mail.get_message(message_id)
            if msg is None:
                return []
            atts = msg.attachments
        return [
            {**att, "analysis": _for_screen(await self.db.get_attachment_analysis(_file_key(message_id, att)))} for att in atts
        ]

    async def analyze_message_attachments(
        self, message_id: str, *, force_refresh: bool = False
    ) -> list[dict[str, Any]]:
        if message_id.startswith("sim_"):
            return []
        msg = await self.mail.get_message(message_id)
        if msg is None:
            raise LookupError("Message not found in mailbox.")
        files = msg.attachments[:8]
        read = await asyncio.gather(*(self._read_file(message_id, msg.subject, a, again=force_refresh) for a in files))
        return [{**att, "analysis": _for_screen(analysis)} for att, analysis in zip(files, read, strict=True)]

    # --- 6. Maintenance Shield & Ops Deadline Calendar ---

    async def _maybe_record_ops_event(self, msg: EmailMessage) -> None:
        try:
            san = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=1800)
            ev = extract_ops_event(
                message_id=msg.id,
                sender=msg.from_name or msg.from_email,
                subject=msg.subject,
                body_text=san.text or msg.snippet,
                received_at=msg.received_at,
            )
            if ev:
                await self.db.upsert_ops_event(ev)
                self.events.publish("ops_event_created", {"id": ev["id"], "kind": ev["kind"], "title": ev["title"]})
        except Exception as exc:
            log.debug("ops_event_extract_error", error=str(exc))

    async def _check_maintenance_shield(
        self, msg: EmailMessage, *, now: datetime | None = None
    ) -> dict[str, Any] | None:
        try:
            events = await self.db.list_ops_events(include_past=False, limit=25)
            return match_active_maintenance_shield(
                events,
                subject=msg.subject,
                body_text=msg.body_text or msg.snippet,
                now=now,
            )
        except Exception:
            return None

    async def list_ops_events(self, *, include_past: bool = False) -> list[dict[str, Any]]:
        return await self.db.list_ops_events(include_past=include_past)

    async def create_manual_ops_event(
        self,
        *,
        kind: str,
        title: str,
        entity: str,
        starts_at: str,
        ends_at: str,
        silence_alerts: bool = True,
        notes: str = "",
    ) -> dict[str, Any]:
        ev = {
            "id": f"ops_{uuid.uuid4().hex[:10]}",
            "kind": kind if kind in {"maintenance", "deadline", "freeze"} else "maintenance",
            "title": title.strip()[:90],
            "entity": entity.strip() or "General",
            "starts_at": starts_at,
            "ends_at": ends_at,
            "silence_alerts": silence_alerts,
            "source_message_id": "",
            "sender": "Manual",
            "notes": notes.strip(),
            "status": "scheduled",
        }
        saved = await self.db.upsert_ops_event(ev)
        self.events.publish("ops_event_created", {"id": saved["id"], "kind": saved["kind"], "title": saved["title"]})
        return saved

    async def delete_ops_event(self, event_id: str) -> bool:
        return await self.db.delete_ops_event(event_id)

    async def scan_recent_inbox_for_ops_events(self, *, hours: int = 72) -> dict[str, int]:
        since = (utc_now() - timedelta(hours=hours)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        added = 0
        for r in rows[:150]:
            ev = extract_ops_event(
                message_id=str(r.get("message_id") or ""),
                sender=str(r.get("sender") or ""),
                subject=str(r.get("subject") or ""),
                body_text=str(r.get("summary") or ""),
            )
            if ev:
                await self.db.upsert_ops_event(ev)
                added += 1
        return {"added": added}

    async def check_due_ops_deadlines(self, *, now: datetime | None = None) -> int:
        """Fire push + Telegram reminder 30 minutes before any scheduled Ops deadline."""
        ts = now or utc_now()
        events = await self.db.list_ops_events(include_past=False, limit=25)
        reminded = 0
        for ev in events:
            if ev.get("kind") != "deadline" or ev.get("reminded"):
                continue
            try:
                start = datetime.fromisoformat(str(ev["starts_at"]).replace("Z", "+00:00"))
                if start.tzinfo is None:
                    start = start.replace(tzinfo=timezone.utc)
            except ValueError:
                continue
            delta_m = (start - ts).total_seconds() / 60.0
            if -5.0 <= delta_m <= 30.0:
                await self.db.mark_ops_event_reminded(str(ev["id"]))
                await self.approvals.notify_system_alert(
                    f"⏰ <b>OPS DEADLINE IN {max(0, int(delta_m))}m:</b> {_h(ev['title'])} ({_h(ev['entity'])})"
                )
                self.events.publish(
                    "followup_nudged",
                    {
                        "subject": f"⏰ Deadline: {ev['title']}",
                        "recipient": str(ev.get("entity") or "Ops"),
                    },
                )
                reminded += 1
        return reminded

    # --- 7. Pre-Warmed 3-Option Ghost Drafts & 06:45 AM Pre-Shift Briefing ---

    async def get_or_generate_ghost_drafts(
        self, message_id: str, *, force_refresh: bool = False
    ) -> dict[str, Any]:
        if not force_refresh:
            cached = await self.db.get_ghost_drafts(message_id)
            if cached:
                return cached

        if message_id.startswith("sim_"):
            sender_name = "Team Lead"
            sender_email = "lead@company.example.com"
            subject = "Daily SMSC Report"
            body_text = "Expected counts for deadend1 and 2, and smsboc_kannel1 and 2, should be more than 1.4 million."
        else:
            msg = await self.mail.get_message(message_id)
            if msg is None:
                raise LookupError("Message not found in mailbox.")
            conv = await self.desk.look(msg)
            said = transcript(conv, limit=6, chars=700)
            att_ctx = await self._build_attachment_context(msg, conv)
            sender_name = msg.writer_name
            sender_email = msg.written_by
            subject = msg.subject
            body_text = redact_for_cloud_llm(f"{said}\n\n{att_ctx}".strip()).text

        audience = self._audience_for_email(sender_email)
        dna_prompt = await self.get_writing_dna_prompt(audience=audience)
        res = await generate_ghost_drafts(
            llm=self.llm,
            persona=self.rules.persona,
            sender_name=sender_name,
            sender_email=sender_email,
            subject=subject,
            sanitized_body=body_text,
            audience=audience,
            writing_dna_prompt=dna_prompt,
        )
        res["message_id"] = message_id
        await self.db.save_ghost_drafts(message_id, res)
        return res

    async def get_preshift_brief(self, *, now: datetime | None = None) -> dict[str, Any]:
        incidents = await self.get_live_incidents(hours=12)
        open_inc = [i for i in incidents if i.get("status") in {"active", "degraded"}]
        return await build_preshift_brief(
            self.settings,
            self.db,
            open_incidents=open_inc,
            now=now,
        )

    async def maybe_send_scheduled_preshift_brief(self, *, now: datetime | None = None) -> bool:
        last_sent = await self.db.get_kv(KV_LAST_PRESHIFT_DATE)
        fire, today_str = should_fire_preshift_brief(self.settings, last_sent, now=now)
        if not fire:
            return False
        brief = await self.get_preshift_brief(now=now)
        await self.db.set_kv(KV_LAST_PRESHIFT_DATE, today_str)
        await self.approvals.notify_system_alert(
            f"🌅 <b>06:45 PRE-SHIFT 'BEAT THE BOSS' BRIEF ({_h(brief['local_label'])})</b>\n"
            f"Overnight: <b>{brief['overnight_total']}</b> mails · <b>{brief['open_incidents_count']}</b> open incidents · "
            f"<b>{brief['open_commitments_count']}</b> owed replies\n\n"
            f"<i>Ready-to-send morning update is waiting in Karl Duet!</i>"
        )
        self.events.publish(
            "email_processed",
            {
                "message_id": f"preshift_{today_str}",
                "category": "vip",
                "rule": "preshift_brief",
                "subject": "🌅 06:45 Pre-Shift Brief Ready",
                "sender": "Karl Duet",
                "summary": f"{brief['open_incidents_count']} open incidents · 1-tap morning boss update ready",
                "notified": True,
                "signal_class": "noc_watch",
            },
        )
        return True

    # =========================================================================
    # v5.0 Personal Jarvis Superpowers:
    # 1. Jarvis Long-Term Memory Vault
    # 2. 2-Way Telegram Voice & Text Jarvis Command Bridge
    # 3. Auto-Mined NALO Tribal Knowledge & Deja Vu Incident Brain
    # 4. 'Don't Get Called Out' Boss SLA & Silence Radar
    # 5. Personal Brain Dump, Timed Reminders & End-of-Day Wrap-Up
    # 6. One-Thumb Speed Triage Swipe Deck
    # =========================================================================

    # --- 1. Jarvis Long-Term Memory Vault ---

    async def add_memory(
        self, content: str, *, category: str = "", subject_key: str = "", source: str = "user"
    ) -> dict[str, Any]:
        rec = build_memory_record(content, category=category, subject_key=subject_key, source=source)
        saved = await self.db.save_memory(rec)
        self.events.publish("memory_updated", {"id": saved["id"], "subject_key": saved["subject_key"]})
        return saved

    async def list_memories(self, *, category: str | None = None) -> list[dict[str, Any]]:
        return await self.db.list_memories(category=category)

    async def delete_memory(self, memory_id: str) -> bool:
        return await self.db.delete_memory(memory_id)

    async def get_memory_prompt(self, query_text: str, *, limit: int = 5) -> str:
        all_m = await self.db.list_memories(limit=80)
        rel = select_relevant_memories(all_m, query_text=query_text, limit=limit)
        return format_memories_for_prompt(rel)

    # --- 3. Auto-Mined NALO Tribal Knowledge & Deja Vu Brain ---

    async def mine_tribal_knowledge(self, *, days: int = 30) -> dict[str, Any]:
        since = (utc_now() - timedelta(days=days)).isoformat(timespec="seconds")
        rows = await self.db.list_processed_since(since)
        records = mine_tribal_records_from_rows(rows, user_email=self.settings.user_email)
        for rec in records[:120]:
            await self.db.upsert_tribal_owner(rec)
        return {"mined_topics": len(records), "scanned_emails": len(rows), "items": records[:25]}

    async def list_tribal_owners(self, *, query: str = "") -> list[dict[str, Any]]:
        items = await self.db.list_tribal_owners(topic_query=query)
        if not items and not query:
            # First-time automatic mining from SQLite history (zero Gmail calls!)
            await self.mine_tribal_knowledge(days=30)
            items = await self.db.list_tribal_owners(topic_query=query)
        return items

    async def get_message_deja_vu(
        self, message_id: str, *, subject: str = "", body_text: str = ""
    ) -> dict[str, Any]:
        subj = subject
        body = body_text
        if not subj and not message_id.startswith("sim_"):
            msg = await self.mail.get_message(message_id)
            if msg:
                subj = msg.subject
                body = sanitize_email_content(msg.body_text, msg.body_html, msg.snippet, max_chars=1200).text
        since = (utc_now() - timedelta(days=30)).isoformat(timespec="seconds")
        hist = await self.db.list_processed_since(since)
        owners = await self.list_tribal_owners()
        runbooks = await self.db.list_runbook_notes()
        return detect_deja_vu(
            message_id=message_id,
            subject=subj,
            body_text=body,
            history_rows=hist,
            tribal_owners=owners,
            runbooks=runbooks,
        )

    # --- 4. 'Don't Get Called Out' Boss SLA & Silence Radar ---

    async def get_sla_radar(self, *, now: datetime | None = None) -> dict[str, Any]:
        followups = await self.db.list_open_followups()
        commitments = await self.db.list_open_commitments(limit=25)
        vip_set = {e.lower() for v in self.rules.vip_senders for e in v.emails}
        return compute_sla_radar(
            followups=followups,
            commitments=commitments,
            vip_emails=vip_set,
            now=now,
        )

    async def generate_sla_interim_draft(self, item_id: str) -> dict[str, Any]:
        radar = await self.get_sla_radar()
        target = next((x for x in radar["items"] if x["id"] == item_id), None)
        if not target:
            raise LookupError("SLA Radar item not found.")
        audience = "boss" if target.get("is_boss") else self._audience_for_email(str(target.get("person") or ""))
        dna = await self.get_writing_dna_prompt(audience=audience)
        mem = await self.get_memory_prompt(f"{target.get('person')} {target.get('subject')}")
        res = await draft_interim_sla_update(
            llm=self.llm,
            persona=self.rules.persona,
            person=str(target.get("person") or ""),
            subject=str(target.get("subject") or ""),
            summary=str(target.get("summary") or ""),
            minutes_waiting=int(target.get("minutes_waiting") or 30),
            is_boss=bool(target.get("is_boss")),
            writing_dna_prompt=dna,
            memory_prompt=mem,
        )
        return {**res, "message_id": target.get("message_id", ""), "subject": target.get("subject", "")}

    async def check_sla_silence_escalations(self, *, now: datetime | None = None) -> int:
        """Proactively warn Karl before his boss or major client chases him (at >=60m silence)."""
        radar = await self.get_sla_radar(now=now)
        sent = 0
        for item in radar.get("items") or []:
            if item.get("risk") != "critical":
                continue
            kv_key = f"sla_escalated:{item['id']}"
            if await self.db.get_kv(kv_key):
                continue
            await self.db.set_kv(kv_key, utc_now_iso())
            await self.approvals.notify_system_alert(
                f"🔥 <b>BOSS SLA SILENCE WARNING ({item['minutes_waiting']}m)</b>\n"
                f"<b>Waiting:</b> {_h(item['person'])}\n"
                f"<b>Subject:</b> {_h(item['subject'][:75])}\n"
                f"<i>Open Karl Duet → SLA Radar to send a 1-tap interim update before they chase you!</i>"
            )
            self.events.publish(
                "followup_nudged",
                {
                    "subject": f"🔥 {item['minutes_waiting']}m silence: {item['subject'][:55]}",
                    "recipient": str(item["person"]),
                },
            )
            sent += 1
        return sent

    # --- 5. Personal Brain Dump, Timed Reminders & End-of-Day Wrap-Up ---

    async def add_personal_task(
        self,
        raw_text: str,
        *,
        priority: str | None = None,
        category: str | None = None,
        remind_at: str | None = None,
    ) -> dict[str, Any]:
        parsed = parse_natural_task(raw_text, tz_name=self.settings.timezone)
        if priority in {"high", "normal", "low"}:
            parsed["priority"] = priority
        if category in {"work", "personal"}:
            parsed["category"] = category
        if remind_at is not None and remind_at.strip():
            parsed["remind_at"] = remind_at.strip()
        saved = await self.db.create_personal_task(parsed)
        self.events.publish("task_updated", {"id": saved["id"], "status": "open"})
        return saved

    async def list_personal_tasks(self, *, status: str | None = "open") -> list[dict[str, Any]]:
        return await self.db.list_personal_tasks(status=status)

    async def complete_personal_task(self, task_id: str, *, done: bool = True) -> bool:
        ok = await self.db.complete_personal_task(task_id, done=done)
        if ok:
            self.events.publish("task_updated", {"id": task_id, "status": "done" if done else "open"})
        return ok

    async def delete_personal_task(self, task_id: str) -> bool:
        return await self.db.delete_personal_task(task_id)

    async def check_due_personal_tasks(self, *, now: datetime | None = None) -> int:
        ts_iso = (now or utc_now()).isoformat(timespec="seconds")
        due = await self.db.list_due_personal_tasks(ts_iso)
        fired = 0
        for t in due:
            await self.db.mark_personal_task_reminded(str(t["id"]))
            await self.approvals.notify_system_alert(
                f"⏰ <b>JARVIS REMINDER:</b> {_h(t['title'])}\n"
                f"<i>Category: {_h(t.get('category', 'personal'))} · Priority: {_h(t.get('priority', 'normal'))}</i>"
            )
            self.events.publish(
                "followup_nudged",
                {"subject": f"⏰ {t['title']}", "recipient": f"Jarvis ({t.get('category', 'personal')})"},
            )
            fired += 1
        return fired

    async def get_eod_wrapup(self, *, now: datetime | None = None) -> dict[str, Any]:
        metrics = await self.db.get_today_metrics()
        incidents = await self.get_live_incidents(hours=14)
        open_tasks = await self.db.list_personal_tasks(status="open", limit=20)
        done_all = await self.db.list_personal_tasks(status="done", limit=40)
        today_prefix = (now or utc_now()).strftime("%Y-%m-%d")
        done_today = [t for t in done_all if str(t.get("completed_at") or "").startswith(today_prefix)]
        sla = await self.get_sla_radar(now=now)
        return build_eod_wrapup(
            today_metrics=metrics,
            incidents=incidents,
            completed_tasks_today=done_today,
            open_tasks=open_tasks,
            sla_radar=sla,
            tz_name=self.settings.timezone,
            now=now,
        )

    # --- 6. One-Thumb Speed Triage Swipe Deck ---

    async def get_triage_deck(self, *, limit: int = 20) -> list[dict[str, Any]]:
        """Curated high-signal deck of actionable VIP / Act Now / Watch / Owed Reply cards for rapid swipe triage."""
        recent = await self.db.list_processed_messages(limit=80)
        commitments = await self.db.list_open_commitments(limit=15)
        owners = await self.list_tribal_owners()

        cards: list[dict[str, Any]] = []
        seen_ids: set[str] = set()

        def _owner_hint(subj: str, summ: str) -> str:
            low = f"{subj} {summ}".lower()
            for o in owners:
                tk = str(o.get("topic_key") or "").lower()
                if tk and tk in low:
                    return f"{o['owner_name']} ({o['topic_label']})"
            return ""

        # Priority 1: Open Owed Replies / @Mentions
        for c in commitments:
            mid = str(c.get("message_id") or "")
            if not mid or mid in seen_ids:
                continue
            seen_ids.add(mid)
            ghosts = await self.db.get_ghost_drafts(mid)
            top_reply = ((ghosts or {}).get("options") or [{}])[0].get("body", "")
            cards.append(
                {
                    "message_id": mid,
                    "thread_id": str(c.get("thread_id") or ""),
                    "category": "vip",
                    "badge": f"OWED {str(c.get('kind') or 'ASK').upper()}",
                    "sender": str(c.get("sender") or ""),
                    "subject": str(c.get("subject") or ""),
                    "summary": str(c.get("excerpt") or ""),
                    "processed_at": str(c.get("created_at") or ""),
                    "suggested_reply": top_reply,
                    "owner_hint": _owner_hint(str(c.get("subject") or ""), str(c.get("excerpt") or "")),
                    "commitment_id": str(c.get("id") or ""),
                }
            )

        # Priority 2: Recent VIP, 1 NOC Act now, 2 NOC Watch
        for cat_tier in ("vip", "noc_act_now", "noc_watch"):
            for r in recent:
                if r.get("category") != cat_tier:
                    continue
                mid = str(r.get("message_id") or "")
                if not mid or mid in seen_ids:
                    continue
                seen_ids.add(mid)
                ghosts = await self.db.get_ghost_drafts(mid)
                top_reply = ((ghosts or {}).get("options") or [{}])[0].get("body", "")
                cards.append(
                    {
                        "message_id": mid,
                        "thread_id": str(r.get("thread_id") or ""),
                        "category": cat_tier,
                        "badge": "VIP BOSS" if cat_tier == "vip" else ("ACT NOW" if cat_tier == "noc_act_now" else "WATCH"),
                        "sender": str(r.get("sender") or ""),
                        "subject": str(r.get("subject") or ""),
                        "summary": str(r.get("summary") or "") or str(r.get("action_taken") or ""),
                        "processed_at": str(r.get("processed_at") or ""),
                        "suggested_reply": top_reply,
                        "owner_hint": _owner_hint(str(r.get("subject") or ""), str(r.get("summary") or "")),
                        "commitment_id": "",
                    }
                )
                if len(cards) >= limit:
                    return cards
        return cards[:limit]
