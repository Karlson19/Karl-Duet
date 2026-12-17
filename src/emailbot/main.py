"""Main async runtime for EmailBot: Gmail poller, delayed ack/follow-up ticker, Telegram/ntfy, and optional Flutter API."""

from __future__ import annotations

import argparse
import asyncio
import html
import json
import signal
import sys
import time
from pathlib import Path
from typing import Any

import uvicorn

from emailbot.api import create_api_app
from emailbot.approvals.base import ApprovalChannel, CompositeApprovalChannel, NullApprovalChannel
from emailbot.approvals.ntfy import NtfyNotificationChannel
from emailbot.approvals.telegram import TelegramApprovalChannel
from emailbot.config import Settings, load_rules
from emailbot.connections.calendar import GoogleCalendar
from emailbot.db import Database, utc_now_iso
from emailbot.engine.pipeline import EmailPipeline
from emailbot.events import EventBus
from emailbot.llm.router import FreeLLMRouter
from emailbot.llm.voice import warm_up_local_whisper
from emailbot.logging_setup import configure_logging, get_logger
from emailbot.mail.base import EmailMessage, MailAuthError
from emailbot.mail.gmail import GmailProvider

log = get_logger(__name__)

KV_GMAIL_CURSOR = "gmail_history_id"
KV_RETRY_QUEUE = "message_retry_queue"
DRAFT_CLEANUP_INTERVAL_SECONDS = 1800.0
# A message that keeps failing is retried on the next polls, then surfaced to you as an alert.
MAX_MESSAGE_ATTEMPTS = 3
MAX_RETRY_QUEUE = 50


def _touch_heartbeat(path: Path) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(utc_now_iso() + "\n", encoding="utf-8")
    except OSError:
        pass


class EmailBotRunner:
    """Coordinates polling, delayed VIP auto-ack execution, follow-ups, morning briefs, Telegram/ntfy, and API."""

    def __init__(self, settings: Settings, *, run_once: bool = False) -> None:
        self.settings = settings
        self.run_once = run_once
        self.rules = load_rules(settings.rules_path)
        self.db = Database(settings.db_path)
        self.events = EventBus()
        self.mail = GmailProvider(settings.gmail_token_path, settings.gmail_credentials_path)
        self.llm = FreeLLMRouter(settings, self.db)

        channels: list[ApprovalChannel] = []
        tg_channel: TelegramApprovalChannel | None = None
        if settings.telegram_bot_token and settings.telegram_allowed_chat_id is not None:
            tg_channel = TelegramApprovalChannel(settings, self.db)
            channels.append(tg_channel)
        if settings.ntfy_url:
            channels.append(NtfyNotificationChannel(settings))

        if channels:
            # Always fan out through the composite, even for a single channel: it isolates
            # channel errors so a Telegram outage or rejected message can never abort an email.
            self.approvals: ApprovalChannel = CompositeApprovalChannel(channels)
        else:
            self.approvals = NullApprovalChannel()

        self.pipeline = EmailPipeline(
            settings=settings,
            rules=self.rules,
            db=self.db,
            mail=self.mail,
            llm=self.llm,
            approvals=self.approvals,
            events=self.events,
        )
        self.pipeline.calendar = GoogleCalendar(settings.gmail_token_path, settings.timezone, db=self.db)
        if tg_channel is not None:
            tg_channel.bind_pipeline(self.pipeline)

        self._stop_event = asyncio.Event()
        self._auth_alert_sent = False
        self._uvicorn_server: uvicorn.Server | None = None
        # Serializes the background poller and app-triggered /api/poll so they never overlap.
        self._poll_lock = asyncio.Lock()

    def request_stop(self) -> None:
        self._stop_event.set()
        if self._uvicorn_server is not None:
            self._uvicorn_server.should_exit = True

    async def poll_once(self) -> int:
        """Run one incremental Gmail poll cycle and process all new messages.

        Safe to call from the background loop and the API at the same time: callers queue
        behind one lock, so the same new email is never handled twice.
        """
        async with self._poll_lock:
            return await self._poll_once_locked()

    async def _poll_once_locked(self) -> int:
        cursor = await self.db.get_kv(KV_GMAIL_CURSOR)
        is_bootstrap = cursor is None

        try:
            messages, new_cursor = await self.mail.fetch_new_messages(
                cursor=cursor,
                lookback_minutes=self.settings.initial_lookback_minutes,
            )
            self._auth_alert_sent = False
        except MailAuthError as exc:
            log.error("gmail_auth_failure", error=str(exc))
            if not self._auth_alert_sent:
                await self.approvals.notify_system_alert(
                    f"🔐 <b>Gmail OAuth Error</b>\n{html.escape(str(exc), quote=False)}\n\n"
                    "Please re-run <code>python scripts/auth_gmail.py</code>."
                )
                self._auth_alert_sent = True
            return 0

        # Emails that failed on earlier polls go first; the history cursor has already moved past them.
        retry_queue = await self._load_retry_queue()
        retry_msgs: list[EmailMessage] = []
        for mid in list(retry_queue):
            try:
                retry_msg = await self.mail.get_message(mid)
            except Exception as exc:
                log.warning("message_retry_fetch_failed", message_id=mid, error=str(exc))
                continue  # stays queued; try again next poll
            if retry_msg is None:
                retry_queue.pop(mid, None)  # gone from the mailbox
                continue
            retry_msgs.append(retry_msg)
        new_msgs = [m for m in messages if m.id not in retry_queue]

        processed_count = 0
        for msg in [*retry_msgs, *new_msgs]:
            entry = retry_queue.get(msg.id)
            backlog = bool(entry["bootstrap"]) if entry else is_bootstrap
            try:
                outcome = await self.pipeline.process_message(msg, is_bootstrap_backlog=backlog)
                retry_queue.pop(msg.id, None)
                if outcome != "already_processed":
                    processed_count += 1
                    log.info(
                        "message_processed",
                        message_id=msg.id,
                        sender=msg.from_email,
                        subject=msg.subject[:80],
                        outcome=outcome,
                        retried=entry is not None,
                    )
            except Exception as exc:
                log.exception("message_processing_error", message_id=msg.id, error=str(exc))
                await self._record_processing_failure(retry_queue, msg, exc, bootstrap=backlog)

        await self._save_retry_queue(retry_queue)
        if new_cursor:
            await self.db.set_kv(KV_GMAIL_CURSOR, new_cursor)

        _touch_heartbeat(self.settings.health_file_path)
        return processed_count

    async def _load_retry_queue(self) -> dict[str, dict[str, Any]]:
        raw = await self.db.get_kv(KV_RETRY_QUEUE)
        if not raw:
            return {}
        try:
            data = json.loads(raw)
        except ValueError:
            return {}
        return data if isinstance(data, dict) else {}

    async def _save_retry_queue(self, queue: dict[str, dict[str, Any]]) -> None:
        if queue:
            await self.db.set_kv(KV_RETRY_QUEUE, json.dumps(queue))
        elif await self.db.get_kv(KV_RETRY_QUEUE) is not None:
            await self.db.delete_kv(KV_RETRY_QUEUE)

    async def _record_processing_failure(
        self,
        queue: dict[str, dict[str, Any]],
        msg: EmailMessage,
        exc: Exception,
        *,
        bootstrap: bool,
    ) -> None:
        """Queue a failed email for retry; after MAX_MESSAGE_ATTEMPTS (or a full queue) alert the user."""
        entry = queue.get(msg.id) or {"attempts": 0, "bootstrap": bootstrap}
        entry["attempts"] = int(entry.get("attempts", 0)) + 1
        give_up = entry["attempts"] >= MAX_MESSAGE_ATTEMPTS or (
            msg.id not in queue and len(queue) >= MAX_RETRY_QUEUE
        )
        if not give_up:
            queue[msg.id] = entry
            return
        queue.pop(msg.id, None)
        await self.approvals.notify_system_alert(
            f"⚠️ <b>EmailBot couldn't process an email</b> (tried {entry['attempts']}×)\n"
            f"<b>From:</b> {html.escape(msg.from_name or msg.from_email, quote=False)}\n"
            f"<b>Subject:</b> {html.escape(msg.subject[:120], quote=False)}\n"
            f"<b>Error:</b> {html.escape(f'{type(exc).__name__}: {exc}'[:200], quote=False)}\n\n"
            "Please handle it directly in Gmail."
        )
        await self.db.record_audit(
            "message_processing_gave_up",
            msg.id,
            msg.thread_id,
            {"attempts": entry["attempts"], "error": str(exc)[:300]},
        )

    async def _poll_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                await self.poll_once()
            except Exception as exc:
                log.exception("poll_loop_error", error=str(exc))

            if self.run_once:
                self.request_stop()
                break

            try:
                await asyncio.wait_for(
                    self._stop_event.wait(),
                    timeout=float(self.settings.poll_interval_seconds),
                )
            except asyncio.TimeoutError:
                pass

    async def _action_ticker_loop(self) -> None:
        last_cleanup = 0.0
        last_monitor_check = 0.0
        last_commitment_check = 0.0
        while not self._stop_event.is_set():
            try:
                await self.pipeline.execute_due_delayed_acks()
                await self.pipeline.expire_stale_actions()
                await self.pipeline.check_due_followups()
                await self.pipeline.maybe_send_scheduled_morning_brief()
                await self.pipeline.maybe_send_scheduled_preshift_brief()
                await self.pipeline.maybe_send_scheduled_weekly_digest()

                now_mono = time.monotonic()
                if now_mono - last_monitor_check >= 60.0:
                    await self.pipeline.run_endpoint_monitors_once()
                    await self.pipeline.tick_watch_missions()
                    await self.pipeline.check_due_ops_deadlines()
                    await self.pipeline.check_due_personal_tasks()
                    await self.pipeline.check_sla_silence_escalations()
                    await self.pipeline.desk.check_waiting_clients()
                    last_monitor_check = now_mono

                if now_mono - last_commitment_check >= 180.0:
                    await self.pipeline.reconcile_open_commitments()
                    last_commitment_check = now_mono

                if now_mono - last_cleanup >= DRAFT_CLEANUP_INTERVAL_SECONDS:
                    cleaned = await self.pipeline.cleanup_stale_drafts()
                    if cleaned:
                        log.info("stale_drafts_cleaned", count=len(cleaned), items=cleaned)
                    last_cleanup = now_mono
            except Exception as exc:
                log.exception("action_ticker_error", error=str(exc))

            try:
                await asyncio.wait_for(self._stop_event.wait(), timeout=10.0)
            except asyncio.TimeoutError:
                pass

    async def _api_loop(self) -> None:
        if not self.settings.api_auth_token:
            log.warning(
                "api_auth_token_missing",
                message="API_ENABLED=true but API_AUTH_TOKEN is empty; API will reject requests with 503.",
            )
        app = create_api_app(self.settings, self.pipeline, poll_callback=self.poll_once)
        cfg = uvicorn.Config(
            app=app,
            host=self.settings.api_host,
            port=self.settings.api_port,
            log_level="warning",
            access_log=False,
            # The event stream sends its own signs of life, as often as the phone asks for. Uvicorn's
            # would come every 20 seconds on top and keep a phone's mobile radio awake day and night.
            ws_ping_interval=None,
        )
        server = uvicorn.Server(cfg)
        # Prevent uvicorn from overriding our main signal handlers
        server.install_signal_handlers = lambda: None  # type: ignore[method-assign]
        self._uvicorn_server = server
        log.info("api_server_starting", host=self.settings.api_host, port=self.settings.api_port)
        await server.serve()

    async def run(self) -> None:
        await self.db.connect()
        try:
            await self.db.ensure_default_escalation_routes()
            await self.pipeline.load_runtime_overrides()
            if not self.settings.user_email:
                try:
                    self.settings.user_email = await self.mail.get_profile_email()
                    log.info("user_email_detected_from_gmail", user_email=self.settings.user_email)
                except MailAuthError as exc:
                    log.error("startup_gmail_auth_error", error=str(exc))

            if "gemini" in self.settings.provider_order_list() and self.settings.gemini_api_key:
                log.warning(
                    "gemini_privacy_notice",
                    message=(
                        "Gemini API is enabled in LLM_PROVIDER_ORDER. Note that unpaid Gemini Free Tier "
                        "prompts outside EEA/UK/CH may be used for training/review."
                    ),
                )

            log.info(
                "emailbot_starting",
                user_email=self.settings.user_email,
                providers=self.settings.provider_order_list(),
                vip_auto_ack_enabled=self.settings.vip_auto_ack_enabled,
                dry_run=self.settings.dry_run,
                api_enabled=self.settings.api_enabled,
                ntfy_enabled=bool(self.settings.ntfy_url),
                poll_seconds=self.settings.poll_interval_seconds,
                noc_rules=len(self.rules.noc_rules),
                vip_rules=len(self.rules.vip_senders),
                human_rules=len(self.rules.human_rules),
            )

            await self.approvals.start()
            await self.pipeline.recover_interrupted_sends()
            if not self.run_once and (self.settings.api_enabled or self.settings.telegram_bot_token):
                # Load the local Whisper model in the background so the first voice note is fast
                self._whisper_warmup = asyncio.create_task(warm_up_local_whisper(), name="whisper-warmup")

            if self.run_once:
                await self.poll_once()
                await self.pipeline.execute_due_delayed_acks()
                await self.pipeline.expire_stale_actions()
                await self.pipeline.check_due_followups()
                await self.pipeline.maybe_send_scheduled_morning_brief()
                await self.pipeline.maybe_send_scheduled_weekly_digest()
                return

            # Once, after an upgrade: read the conversations from before the mail desk existed
            self._catch_up = asyncio.create_task(self.pipeline.desk.catch_up(), name="mail-catch-up")

            tasks = [
                asyncio.create_task(self._poll_loop(), name="gmail-poller"),
                asyncio.create_task(self._action_ticker_loop(), name="action-ticker"),
            ]
            if self.settings.api_enabled:
                tasks.append(asyncio.create_task(self._api_loop(), name="flutter-api"))
            await asyncio.gather(*tasks)
        finally:
            await self.approvals.stop()
            await self.db.close()
            log.info("emailbot_stopped")


def cli(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="EmailBot 24/7 NOC Triage & VIP Auto-Ack Assistant")
    parser.add_argument("--once", action="store_true", help="Run one poll cycle and exit")
    parser.add_argument("--dry-run", action="store_true", help="Never label, draft, or send mail")
    args = parser.parse_args(argv)

    settings = Settings()
    if args.dry_run:
        settings.dry_run = True
    configure_logging(settings.log_level)

    runner = EmailBotRunner(settings, run_once=args.once)

    async def _main() -> None:
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, runner.request_stop)
            except NotImplementedError:
                pass
        await runner.run()

    try:
        asyncio.run(_main())
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(cli())
