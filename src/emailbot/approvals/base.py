"""Approval and notification channel protocol (Telegram, ntfy, composite, Slack-pluggable)."""

from __future__ import annotations

from typing import Protocol, runtime_checkable

from emailbot.db import FollowUpItem, PendingAction
from emailbot.logging_setup import get_logger

log = get_logger(__name__)


@runtime_checkable
class ApprovalChannel(Protocol):
    async def start(self) -> None: ...

    async def stop(self) -> None: ...

    async def notify_noc_alert(
        self,
        *,
        tier: str,
        rule_name: str,
        sender: str,
        subject: str,
        snippet: str,
        suppressed_count: int = 0,
    ) -> None: ...

    async def notify_vip_delayed_ack(
        self, action: PendingAction, delay_seconds: int
    ) -> tuple[int, int] | None: ...

    async def notify_approval_card(
        self, action: PendingAction, *, urgency: str = "act_now", notes: str = ""
    ) -> tuple[int, int] | None: ...

    async def update_action_card(self, action: PendingAction, status_banner: str) -> None: ...

    async def notify_followup_nudge(self, item: FollowUpItem) -> None: ...

    async def notify_morning_brief(self, html_text: str) -> None: ...

    async def notify_system_alert(self, text: str) -> None: ...


class NullApprovalChannel:
    """No-op approval channel used when Telegram/ntfy are not configured (Draft-only mode)."""

    async def start(self) -> None:
        log.info("approval_channel_disabled", mode="draft_only")

    async def stop(self) -> None:
        return None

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
        log.info(
            "noc_alert_logged_only",
            tier=tier,
            rule=rule_name,
            subject=subject,
            suppressed=suppressed_count,
        )

    async def notify_vip_delayed_ack(
        self, action: PendingAction, delay_seconds: int
    ) -> tuple[int, int] | None:
        log.info(
            "vip_delayed_ack_queued_no_channel",
            action_id=action.id,
            delay_seconds=delay_seconds,
        )
        return None

    async def notify_approval_card(
        self, action: PendingAction, *, urgency: str = "act_now", notes: str = ""
    ) -> tuple[int, int] | None:
        log.info(
            "approval_draft_saved_no_channel",
            action_id=action.id,
            urgency=urgency,
            notes=notes,
        )
        return None

    async def update_action_card(self, action: PendingAction, status_banner: str) -> None:
        log.info("action_status_updated", action_id=action.id, status=status_banner)

    async def notify_followup_nudge(self, item: FollowUpItem) -> None:
        log.info("followup_nudge_logged_only", followup_id=item.id, recipient=item.recipient)

    async def notify_morning_brief(self, html_text: str) -> None:
        log.info("morning_brief_logged_only", length=len(html_text))

    async def notify_system_alert(self, text: str) -> None:
        log.warning("system_alert_no_channel", text=text)


class CompositeApprovalChannel:
    """Fan-out wrapper combining interactive channels (Telegram) with push channels (ntfy)."""

    def __init__(self, channels: list[ApprovalChannel]) -> None:
        self.channels = channels

    async def start(self) -> None:
        for ch in self.channels:
            await ch.start()

    async def stop(self) -> None:
        for ch in self.channels:
            await ch.stop()

    async def notify_noc_alert(self, **kwargs) -> None:  # type: ignore[override]
        for ch in self.channels:
            try:
                await ch.notify_noc_alert(**kwargs)
            except Exception as exc:
                log.warning("channel_noc_alert_error", channel=type(ch).__name__, error=str(exc))

    async def notify_vip_delayed_ack(
        self, action: PendingAction, delay_seconds: int
    ) -> tuple[int, int] | None:
        ref: tuple[int, int] | None = None
        for ch in self.channels:
            try:
                res = await ch.notify_vip_delayed_ack(action, delay_seconds)
                if res is not None and ref is None:
                    ref = res
            except Exception as exc:
                log.warning("channel_vip_notify_error", channel=type(ch).__name__, error=str(exc))
        return ref

    async def notify_approval_card(
        self, action: PendingAction, *, urgency: str = "act_now", notes: str = ""
    ) -> tuple[int, int] | None:
        ref: tuple[int, int] | None = None
        for ch in self.channels:
            try:
                res = await ch.notify_approval_card(action, urgency=urgency, notes=notes)
                if res is not None and ref is None:
                    ref = res
            except Exception as exc:
                log.warning("channel_approval_error", channel=type(ch).__name__, error=str(exc))
        return ref

    async def update_action_card(self, action: PendingAction, status_banner: str) -> None:
        for ch in self.channels:
            try:
                await ch.update_action_card(action, status_banner)
            except Exception as exc:
                log.warning("channel_update_error", channel=type(ch).__name__, error=str(exc))

    async def notify_followup_nudge(self, item: FollowUpItem) -> None:
        for ch in self.channels:
            try:
                await ch.notify_followup_nudge(item)
            except Exception as exc:
                log.warning("channel_followup_error", channel=type(ch).__name__, error=str(exc))

    async def notify_morning_brief(self, html_text: str) -> None:
        for ch in self.channels:
            try:
                await ch.notify_morning_brief(html_text)
            except Exception as exc:
                log.warning("channel_brief_error", channel=type(ch).__name__, error=str(exc))

    async def notify_system_alert(self, text: str) -> None:
        for ch in self.channels:
            try:
                await ch.notify_system_alert(text)
            except Exception as exc:
                log.warning("channel_system_alert_error", channel=type(ch).__name__, error=str(exc))
