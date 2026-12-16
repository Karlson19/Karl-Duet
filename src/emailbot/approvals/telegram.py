"""Telegram long-polling companion bot for NOC alerts, VIP live-cancel, and draft approvals.

Uses Telegram getUpdates long polling (no public domain, HTTPS cert, or webhook port needed)
with a strict single-user chat_id allowlist.
"""

from __future__ import annotations

import html
import re
from typing import TYPE_CHECKING, Any

from telegram import InlineKeyboardButton, InlineKeyboardMarkup, Update
from telegram.constants import ParseMode
from telegram.error import BadRequest
from telegram.ext import (
    Application,
    CallbackQueryHandler,
    CommandHandler,
    ContextTypes,
    MessageHandler,
    filters,
)

from emailbot.config import Settings
from emailbot.db import Database, FollowUpItem, PendingAction
from emailbot.engine.pipeline import RevisionUnavailableError
from emailbot.llm.voice import VoiceTranscriptionError, transcribe_audio
from emailbot.logging_setup import get_logger

if TYPE_CHECKING:
    from emailbot.engine.pipeline import EmailPipeline

log = get_logger(__name__)


def _esc(val: str) -> str:
    return html.escape(str(val or ""), quote=False)


# Tags Telegram's HTML mode understands; stripped (not every <...>) so "Name <a@b.com>" survives
_TG_TAG_RE = re.compile(
    r"</?(?:b|strong|i|em|u|ins|s|strike|del|code|pre|a|span|tg-spoiler|blockquote)(?:\s[^>]*)?>",
    re.IGNORECASE,
)


def html_to_plain(text: str) -> str:
    """Convert Telegram-HTML text to plain text for the parse-error fallback."""
    return html.unescape(_TG_TAG_RE.sub("", text))


def _is_parse_error(exc: BadRequest) -> bool:
    low = str(exc).lower()
    return "parse entities" in low or "unsupported start tag" in low or "can't find end" in low


class TelegramApprovalChannel:
    """Async Telegram bot running inside EmailBot's event loop."""

    def __init__(self, settings: Settings, db: Database) -> None:
        self.settings = settings
        self.db = db
        self.pipeline: EmailPipeline | None = None
        self._app: Application | None = None
        self._started = False

    def bind_pipeline(self, pipeline: EmailPipeline) -> None:
        self.pipeline = pipeline

    @property
    def chat_id(self) -> int:
        if self.settings.telegram_allowed_chat_id is None:
            raise RuntimeError("TELEGRAM_ALLOWED_CHAT_ID is not configured.")
        return self.settings.telegram_allowed_chat_id

    def _is_authorized(self, update: Update) -> bool:
        chat = update.effective_chat
        if chat is None or self.settings.telegram_allowed_chat_id is None:
            return False
        return int(chat.id) == int(self.settings.telegram_allowed_chat_id)

    async def start(self) -> None:
        if not self.settings.telegram_bot_token or self.settings.telegram_allowed_chat_id is None:
            log.warning("telegram_not_configured_skipping_start")
            return

        app = Application.builder().token(self.settings.telegram_bot_token).build()
        app.add_handler(CommandHandler(["start", "help"], self._cmd_help))
        app.add_handler(CommandHandler("status", self._cmd_status))
        app.add_handler(CommandHandler("pause", self._cmd_pause))
        app.add_handler(CommandHandler("resume", self._cmd_resume))
        app.add_handler(CommandHandler("quiet", self._cmd_quiet))
        app.add_handler(CommandHandler("unquiet", self._cmd_unquiet))
        app.add_handler(CommandHandler("pending", self._cmd_pending))
        app.add_handler(CommandHandler("followups", self._cmd_followups))
        app.add_handler(CommandHandler("brief", self._cmd_brief))
        app.add_handler(CommandHandler("markread", self._cmd_markread))
        app.add_handler(CommandHandler("remember", self._cmd_remember))
        app.add_handler(CommandHandler("memories", self._cmd_memories))
        app.add_handler(CommandHandler("remind", self._cmd_remind))
        app.add_handler(CommandHandler("tasks", self._cmd_tasks))
        app.add_handler(CommandHandler("sla", self._cmd_sla))
        app.add_handler(CommandHandler("who", self._cmd_who))
        app.add_handler(CommandHandler("eod", self._cmd_eod))
        app.add_handler(CallbackQueryHandler(self._on_callback, pattern=r"^act:"))
        app.add_handler(CallbackQueryHandler(self._on_followup_callback, pattern=r"^fu:"))
        app.add_handler(MessageHandler(filters.VOICE | filters.AUDIO, self._on_voice_message))
        app.add_handler(MessageHandler(filters.TEXT & ~filters.COMMAND, self._on_text_message))

        await app.initialize()
        await app.start()
        if app.updater is not None:
            await app.updater.start_polling(
                allowed_updates=["message", "callback_query"],
                drop_pending_updates=False,
            )
        self._app = app
        self._started = True
        log.info("telegram_bot_started", chat_id=self.settings.telegram_allowed_chat_id)

    async def stop(self) -> None:
        if self._app is not None and self._started:
            try:
                if self._app.updater is not None:
                    await self._app.updater.stop()
                await self._app.stop()
                await self._app.shutdown()
            except Exception as exc:
                log.warning("telegram_stop_error", error=str(exc))
            finally:
                self._started = False
                self._app = None

    # --- Outbound notifications ---

    async def _send_html(self, text: str, **kwargs: Any) -> Any:
        """Send HTML; if Telegram rejects the markup, resend as plain text so the alert still arrives."""
        assert self._app is not None
        try:
            return await self._app.bot.send_message(
                chat_id=self.chat_id, text=text, parse_mode=ParseMode.HTML, **kwargs
            )
        except BadRequest as exc:
            if not _is_parse_error(exc):
                raise
            log.warning("telegram_html_rejected_resending_plain", error=str(exc))
            return await self._app.bot.send_message(
                chat_id=self.chat_id, text=html_to_plain(text), **kwargs
            )

    async def notify_noc_alert(
        self,
        *,
        tier: str,
        rule_name: str,
        sender: str,
        subject: str,
        snippet: str,
        suppressed_count: int = 0,
    ) -> None:
        if not self._app:
            return
        badge = "🚨 <b>[ACT NOW]</b>" if tier == "act_now" else "⚠️ <b>[WATCH]</b>"
        sup_line = f"\n<i>(+{suppressed_count} similar alerts grouped since last ping)</i>" if suppressed_count > 0 else ""
        text = (
            f"{badge} <code>{_esc(rule_name)}</code>\n"
            f"<b>From:</b> {_esc(sender)}\n"
            f"<b>Subject:</b> {_esc(subject)}\n"
            f"<b>Preview:</b> {_esc(snippet[:260])}"
            f"{sup_line}"
        )
        await self._send_html(
            text,
            disable_web_page_preview=True,
            disable_notification=(tier != "act_now"),
        )

    async def notify_vip_delayed_ack(
        self, action: PendingAction, delay_seconds: int
    ) -> tuple[int, int] | None:
        if not self._app:
            return None
        mins, secs = divmod(delay_seconds, 60)
        eta = f"{mins}m {secs}s" if mins else f"{secs}s"
        text = (
            f"🚨 <b>VIP Email — Auto-Ack Queued ({eta})</b>\n"
            f"<b>From:</b> {_esc(action.recipient)} ({_esc(action.rule_name)})\n"
            f"<b>Subject:</b> {_esc(action.subject)}\n"
            f"<b>Summary:</b> {_esc(action.original_summary)}\n\n"
            f"<b>Proposed Ack:</b>\n<pre>{_esc(action.draft_body)}</pre>\n"
            f"<i>Will auto-cancel if you reply in Gmail first.</i>"
        )
        kb = InlineKeyboardMarkup(
            [
                [
                    InlineKeyboardButton("❌ Cancel Auto-Ack", callback_data=f"act:{action.id}:cancel"),
                    InlineKeyboardButton("🚀 Send Now", callback_data=f"act:{action.id}:send"),
                ],
                [
                    InlineKeyboardButton("✏️ Edit Reply", callback_data=f"act:{action.id}:edit"),
                    InlineKeyboardButton("🗑️ Discard Draft", callback_data=f"act:{action.id}:discard"),
                ],
            ]
        )
        msg = await self._send_html(
            text,
            reply_markup=kb,
            disable_web_page_preview=True,
        )
        return int(msg.chat_id), int(msg.message_id)

    async def notify_approval_card(
        self, action: PendingAction, *, urgency: str = "act_now", notes: str = ""
    ) -> tuple[int, int] | None:
        if not self._app:
            return None
        icon = "🚨" if urgency == "act_now" else "✉️"
        notes_line = f"\n<i>{_esc(notes)}</i>" if notes else ""
        text = (
            f"{icon} <b>Draft Ready for Approval</b> (<code>{_esc(action.rule_name)}</code>)\n"
            f"<b>To:</b> {_esc(action.recipient)}\n"
            f"<b>Subject:</b> {_esc(action.subject)}\n"
            f"<b>Summary:</b> {_esc(action.original_summary)}\n\n"
            f"<b>Draft (saved in Gmail):</b>\n<pre>{_esc(action.draft_body)}</pre>"
            f"{notes_line}"
        )
        kb = InlineKeyboardMarkup(
            [
                [
                    InlineKeyboardButton("✅ Send", callback_data=f"act:{action.id}:send"),
                    InlineKeyboardButton("✏️ Revise", callback_data=f"act:{action.id}:edit"),
                ],
                [
                    InlineKeyboardButton("📝 Keep Draft", callback_data=f"act:{action.id}:keep"),
                    InlineKeyboardButton("🗑️ Discard", callback_data=f"act:{action.id}:discard"),
                ],
            ]
        )
        msg = await self._send_html(
            text,
            reply_markup=kb,
            disable_web_page_preview=True,
            disable_notification=(urgency != "act_now"),
        )
        return int(msg.chat_id), int(msg.message_id)

    async def update_action_card(self, action: PendingAction, status_banner: str) -> None:
        if not self._app or not action.telegram_chat_id or not action.telegram_message_id:
            return
        text = (
            f"<b>{_esc(status_banner)}</b>\n"
            f"<b>To:</b> {_esc(action.recipient)}\n"
            f"<b>Subject:</b> {_esc(action.subject)}\n"
            f"<pre>{_esc(action.draft_body[:800])}</pre>"
        )
        try:
            await self._app.bot.edit_message_text(
                chat_id=action.telegram_chat_id,
                message_id=action.telegram_message_id,
                text=text,
                parse_mode=ParseMode.HTML,
                reply_markup=None,
                disable_web_page_preview=True,
            )
        except Exception as exc:
            log.debug("telegram_edit_message_skipped", action_id=action.id, error=str(exc))

    async def notify_followup_nudge(self, item: FollowUpItem) -> None:
        if not self._app:
            return
        text = (
            f"⏰ <b>Follow-Up Reminder</b>\n"
            f"You auto-acked <b>{_esc(item.recipient)}</b> earlier (<code>{_esc(item.acked_at)}</code>), "
            f"and no real follow-up reply has been sent in Gmail yet.\n\n"
            f"<b>Subject:</b> {_esc(item.subject)}\n"
            f"<b>Summary:</b> {_esc(item.summary)}"
        )
        kb = InlineKeyboardMarkup(
            [
                [
                    InlineKeyboardButton("✅ Mark Done", callback_data=f"fu:{item.id}:done"),
                    InlineKeyboardButton("⏰ Snooze 1h", callback_data=f"fu:{item.id}:snooze"),
                ]
            ]
        )
        await self._send_html(
            text,
            reply_markup=kb,
            disable_web_page_preview=True,
        )

    async def notify_morning_brief(self, html_text: str) -> None:
        if not self._app:
            return
        await self._send_html(
            html_text,
            disable_web_page_preview=True,
        )

    async def notify_system_alert(self, text: str) -> None:
        if not self._app:
            return
        await self._send_html(
            text,
            disable_web_page_preview=True,
        )

    # --- Inbound commands & interactive callbacks ---

    async def _cmd_help(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message:
            return
        await update.message.reply_text(
            "<b>EmailBot Commands</b>\n"
            "/status — health, LLM cooldowns & daily counts\n"
            "/pause [hours] — pause VIP auto-acks (e.g. PTO / weekend)\n"
            "/resume — resume VIP auto-acks\n"
            "/quiet [hours] — mute '2 NOC Watch' pings (never mutes Act now)\n"
            "/unquiet — restore '2 NOC Watch' pings\n"
            "/pending — list open drafts & queued acks\n"
            "/followups — list acked VIP threads awaiting your real update\n"
            "/brief — generate an on-demand NOC brief\n"
            "/markread [inbox|fyi|watch|all] — clear Gmail unread counts",
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_status(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        paused = await self.pipeline.is_paused()
        quiet = await self.pipeline.is_watch_quiet()
        metrics = await self.db.get_today_metrics()
        cooldowns = await self.db.list_active_cooldowns()
        open_actions = await self.db.list_open_pending_actions()

        cd_lines = (
            "\n".join(f"  • {c['provider_model']} until {c['cooldown_until']}" for c in cooldowns[:5])
            or "  • None"
        )
        m_lines = (
            "\n".join(f"  • {k}: {v}" for k, v in sorted(metrics.items())) or "  • (no traffic today)"
        )
        await update.message.reply_text(
            f"<b>EmailBot Status</b>\n"
            f"• VIP Auto-Ack master: <code>{self.settings.vip_auto_ack_enabled}</code>\n"
            f"• Paused: <code>{paused}</code> | Watch Quiet: <code>{quiet}</code>\n"
            f"• Dry Run: <code>{self.settings.dry_run}</code>\n"
            f"• Pending actions: <code>{len(open_actions)}</code>\n\n"
            f"<b>Today's Metrics (UTC):</b>\n{m_lines}\n\n"
            f"<b>Active LLM Cooldowns:</b>\n{_esc(cd_lines)}",
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_pause(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        hours: float | None = None
        if ctx.args:
            try:
                hours = float(ctx.args[0])
            except ValueError:
                await update.message.reply_text("Usage: /pause or /pause 12")
                return
        desc = await self.pipeline.set_paused(hours)
        await update.message.reply_text(f"⏸️ VIP auto-acks paused {desc}. Alerts & drafts continue.")

    async def _cmd_resume(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        await self.pipeline.resume()
        await update.message.reply_text("▶️ VIP auto-acks resumed.")

    async def _cmd_quiet(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        hours: float | None = None
        if ctx.args:
            try:
                hours = float(ctx.args[0])
            except ValueError:
                await update.message.reply_text("Usage: /quiet or /quiet 4")
                return
        desc = await self.pipeline.set_watch_quiet(hours)
        await update.message.reply_text(
            f"🔕 '2 NOC Watch' pings muted {desc}. ('1 NOC Act now' & VIP alerts stay active.)"
        )

    async def _cmd_unquiet(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        await self.pipeline.unquiet_watch()
        await update.message.reply_text("🔔 '2 NOC Watch' pings restored.")

    async def _cmd_pending(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message:
            return
        items = await self.db.list_open_pending_actions()
        if not items:
            await update.message.reply_text("No pending acks or drafts.")
            return
        lines = [
            f"• <code>{a.id}</code> [{_esc(a.kind)}/{_esc(a.status)}] To: {_esc(a.recipient)} — {_esc(a.subject[:50])}"
            for a in items[:10]
        ]
        await update.message.reply_text(
            "<b>Open Pending Actions</b>\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_followups(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message:
            return
        items = await self.db.list_open_followups()
        if not items:
            await update.message.reply_text("✅ No VIP threads awaiting your follow-up.")
            return
        lines = [
            f"• <code>{f.id}</code> [{_esc(f.status)}] <b>{_esc(f.recipient)}</b> — {_esc(f.subject[:55])}"
            for f in items[:10]
        ]
        await update.message.reply_text(
            "<b>Awaiting Your Real Follow-Up</b>\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_brief(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        brief = await self.pipeline.generate_morning_brief()
        await update.message.reply_text(
            brief.html_text,
            parse_mode=ParseMode.HTML,
            disable_web_page_preview=True,
        )

    async def _cmd_markread(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        arg = (ctx.args[0].lower() if ctx.args else "inbox").strip()
        scope_map = {
            "inbox": "all_inbox",
            "fyi": "fyi_only",
            "watch": "fyi_and_watch",
            "all": "all_unread",
        }
        scope = scope_map.get(arg)
        if scope is None:
            await update.message.reply_text("Usage: /markread [inbox|fyi|watch|all]")
            return
        count = await self.pipeline.mark_inbox_read(scope=scope)
        await update.message.reply_text(f"✅ Marked {count} unread email(s) as read (scope: {scope}).")

    async def _on_followup_callback(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        q = update.callback_query
        if q is None:
            return
        if not self._is_authorized(update) or not self.pipeline:
            await q.answer("Unauthorized", show_alert=True)
            return
        parts = str(q.data or "").split(":")
        if len(parts) != 3 or parts[0] != "fu":
            await q.answer("Invalid callback")
            return
        _, fid, verb = parts
        if verb == "done":
            note = await self.pipeline.mark_followup_done(fid)
            if q.message:
                try:
                    await q.edit_message_reply_markup(reply_markup=None)
                except Exception:
                    pass
        elif verb == "snooze":
            note = await self.pipeline.snooze_followup(fid, minutes=60)
        else:
            note = "Unknown action"
        await q.answer(note[:180])

    async def _on_callback(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        q = update.callback_query
        if q is None:
            return
        if not self._is_authorized(update) or not self.pipeline:
            await q.answer("Unauthorized", show_alert=True)
            return

        parts = str(q.data or "").split(":")
        if len(parts) != 3 or parts[0] != "act":
            await q.answer("Invalid callback")
            return

        _, action_id, verb = parts
        try:
            if verb == "send":
                note = await self.pipeline.approve_and_send(action_id)
            elif verb in {"cancel", "keep"}:
                note = await self.pipeline.cancel_or_keep_draft(action_id)
            elif verb == "discard":
                note = await self.pipeline.discard_action(action_id)
            elif verb == "edit":
                _, note = await self.pipeline.begin_edit(action_id)
            else:
                note = "Unknown action"
        except Exception as exc:
            log.error("telegram_callback_error", action_id=action_id, verb=verb, error=str(exc))
            note = f"Error: {exc}"

        await q.answer(note[:180])

    async def _cmd_remember(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        fact = " ".join(ctx.args or []).strip()
        if len(fact) < 3:
            await update.message.reply_text("Usage: /remember Bash owns the testbed server")
            return
        mem = await self.pipeline.add_memory(fact, source="telegram")
        await update.message.reply_text(
            f"🧠 Saved [{_esc(mem['category'].upper())} · {_esc(mem['subject_key'])}]: {_esc(mem['content'])}",
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_memories(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        items = await self.pipeline.list_memories()
        if not items:
            await update.message.reply_text("Memory Vault is empty. Use /remember <fact> or tell me directly!")
            return
        lines = [
            f"• <b>[{_esc(m['category'].upper())} · {_esc(m['subject_key'])}]</b> {_esc(m['content'][:120])}"
            for m in items[:12]
        ]
        await update.message.reply_text(
            f"🧠 <b>Jarvis Memory Vault ({len(items)})</b>\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_remind(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        raw = " ".join(ctx.args or []).strip()
        if len(raw) < 3:
            await update.message.reply_text("Usage: /remind in 30 minutes check Ecobank blast")
            return
        task = await self.pipeline.add_personal_task(raw)
        due = f"\n⏰ Due: <code>{task['remind_at'][:16].replace('T', ' ')} UTC</code>" if task.get("remind_at") else ""
        await update.message.reply_text(
            f"✅ <b>Task Saved:</b> {_esc(task['title'])}{due}",
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_tasks(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        items = await self.pipeline.list_personal_tasks(status="open")
        if not items:
            await update.message.reply_text("✅ Zero open personal tasks! Use /remind <task> to add one.")
            return
        lines = [
            f"• [{_esc(t['category'])}] <b>{_esc(t['title'][:80])}</b>"
            + (f" (⏰ {t['remind_at'][:16].replace('T', ' ')})" if t.get("remind_at") else "")
            for t in items[:12]
        ]
        await update.message.reply_text(
            f"📋 <b>Open Tasks ({len(items)})</b>\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_sla(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        radar = await self.pipeline.get_sla_radar()
        items = radar.get("items") or []
        if not items:
            await update.message.reply_text("🟢 Boss SLA Radar is ALL CLEAR — zero unanswered threads at risk!")
            return
        lines = [
            f"• {'🔴' if x['risk'] == 'critical' else ('🟡' if x['risk'] == 'elevated' else '🟢')} "
            f"<b>{_esc(x['person'])}</b> ({x['minutes_waiting']}m) — {_esc(x['subject'][:55])}"
            for x in items[:8]
        ]
        await update.message.reply_text(
            f"🔥 <b>Boss SLA & Silence Radar</b> ({radar['critical_count']} critical)\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_who(self, update: Update, ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        q = " ".join(ctx.args or []).strip()
        items = await self.pipeline.list_tribal_owners(query=q)
        if not items:
            await update.message.reply_text(f"No tribal knowledge match for '{q or 'anything'}' yet.")
            return
        lines = [
            f"• <b>{_esc(o['topic_label'])}</b> → {_esc(o['owner_name'])} (<code>{_esc(o['owner_email'])}</code>, {o['mention_count']}×)"
            for o in items[:10]
        ]
        await update.message.reply_text(
            f"🧭 <b>NALO Tribal Knowledge</b>{f' ({_esc(q)})' if q else ''}\n" + "\n".join(lines),
            parse_mode=ParseMode.HTML,
        )

    async def _cmd_eod(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        wrap = await self.pipeline.get_eod_wrapup()
        await update.message.reply_text(wrap["whatsapp_text"])

    async def _reply_with_jarvis(self, update: Update, user_text: str, *, prefix: str = "") -> None:
        if not update.message or not self.pipeline:
            return
        try:
            low = user_text.lower().strip()
            if low.startswith("watch "):
                m = await self.pipeline.create_watch_mission_from_text(user_text)
                await update.message.reply_text(f"{prefix}🎯 Watch Mission Active: {m['title']}")
                return
            res = await self.pipeline.chat_with_agent(user_text)
            ans = str(res.get("answer") or "Done.").strip()
            hl = res.get("highlights") or []
            if res.get("device_action"):  # only the phone app can do these; don't claim it happened
                ans, hl = "That one needs your phone's hands. Ask me again in the Karl Duet app.", []
            hl_block = ("\n\n" + "\n".join(f"• {h}" for h in hl[:4])) if hl else ""
            await update.message.reply_text(f"{prefix}{ans}{hl_block}"[:3900])
        except Exception as exc:
            log.warning("telegram_jarvis_reply_error", error=str(exc))
            await update.message.reply_text(f"{prefix}⚠️ Jarvis hit a temporary snag: {str(exc)[:180]}")

    async def _on_voice_message(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        """2-Way Telegram Voice Jarvis: voice note -> local faster-whisper -> executes via Karl Duet."""
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        voice = update.message.voice or update.message.audio
        if not voice:
            return
        await update.message.reply_text("🎙️ Transcribing on your server (local Whisper)...")
        try:
            tg_file = await voice.get_file()
            raw_bytes = bytes(await tg_file.download_as_bytearray())
            tr = await transcribe_audio(
                raw_bytes, filename="telegram_voice.ogg", vocabulary=await self.pipeline.speech_vocabulary()
            )
            transcript = str(tr.get("text") or "").strip()
            if not transcript:
                await update.message.reply_text("Could not hear clear speech — try again!")
                return
            await self._reply_with_jarvis(update, transcript, prefix=f"🎙️ \"{transcript}\"\n\n")
        except VoiceTranscriptionError as exc:
            await update.message.reply_text(f"⚠️ Voice transcription error: {exc}")
        except Exception as exc:
            log.warning("telegram_voice_error", error=str(exc))
            await update.message.reply_text(f"⚠️ Could not process voice note: {str(exc)[:160]}")

    async def _on_text_message(self, update: Update, _ctx: ContextTypes.DEFAULT_TYPE) -> None:
        if not self._is_authorized(update) or not update.message or not self.pipeline:
            return
        instruction = (update.message.text or "").strip()
        if not instruction:
            return
        editing = await self.db.find_editing_action_for_chat(self.chat_id)
        if editing is not None:
            await update.message.reply_text("✏️ Revising draft...")
            try:
                await self.pipeline.apply_edit_instruction(editing.id, instruction)
            except RevisionUnavailableError as exc:
                await update.message.reply_text(f"⚠️ {exc}")
            return
        # Full 2-Way Pocket Jarvis mode!
        await self._reply_with_jarvis(update, instruction)
