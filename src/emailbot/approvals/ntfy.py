"""Optional ntfy.sh / self-hosted ntfy high-priority push notification channel.

Ideal for critical NOC alerts and early-morning boss emails because ntfy Priority 5
notifications can break through Android/iOS Do Not Disturb mode.
"""

from __future__ import annotations

import re

import httpx

from emailbot.config import Settings
from emailbot.db import FollowUpItem, PendingAction
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

HTML_TAG_RE = re.compile(r"<[^>]+>")


def _strip_html(text: str) -> str:
    return HTML_TAG_RE.sub("", text).strip()


class NtfyNotificationChannel:
    """Push-only ApprovalChannel forwarding high-priority alerts to ntfy."""

    def __init__(self, settings: Settings) -> None:
        self.settings = settings
        self._client: httpx.AsyncClient | None = None

    async def start(self) -> None:
        if self.settings.ntfy_url:
            self._client = httpx.AsyncClient(timeout=10.0)
            log.info("ntfy_channel_started", min_tier=self.settings.ntfy_min_tier)

    async def stop(self) -> None:
        if self._client is not None:
            await self._client.aclose()
            self._client = None

    async def _publish(self, *, title: str, message: str, priority: str = "4", tags: str = "email") -> None:
        if not self.settings.ntfy_url:
            return
        client = self._client or httpx.AsyncClient(timeout=10.0)
        close_after = self._client is None
        headers = {
            "Title": title[:120],
            "Priority": priority,
            "Tags": tags,
        }
        if self.settings.ntfy_token:
            headers["Authorization"] = f"Bearer {self.settings.ntfy_token}"
        try:
            resp = await client.post(
                self.settings.ntfy_url,
                content=message.encode("utf-8"),
                headers=headers,
            )
            resp.raise_for_status()
        except Exception as exc:
            log.warning("ntfy_publish_failed", error=str(exc))
        finally:
            if close_after:
                await client.aclose()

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
        if tier == "fyi":
            return
        if tier == "watch" and self.settings.ntfy_min_tier == "act_now":
            return
        prio = "5" if tier == "act_now" else "3"
        tags = "rotating_light,warning" if tier == "act_now" else "warning"
        suffix = f" (+{suppressed_count} grouped)" if suppressed_count > 0 else ""
        await self._publish(
            title=f"[{tier.upper()}] {subject[:80]}",
            message=f"From: {sender}\nRule: {rule_name}{suffix}\n{snippet[:240]}",
            priority=prio,
            tags=tags,
        )

    async def notify_vip_delayed_ack(
        self, action: PendingAction, delay_seconds: int
    ) -> tuple[int, int] | None:
        await self._publish(
            title=f"VIP Auto-Ack Queued ({delay_seconds}s): {action.subject[:60]}",
            message=(
                f"From: {action.recipient}\n"
                f"Summary: {action.original_summary}\n"
                f"Proposed ack: {action.draft_body}\n"
                "Open Telegram or Gmail to cancel if needed."
            ),
            priority="5",
            tags="rotating_light,email",
        )
        return None

    async def notify_approval_card(
        self, action: PendingAction, *, urgency: str = "act_now", notes: str = ""
    ) -> tuple[int, int] | None:
        if urgency != "act_now" and self.settings.ntfy_min_tier == "act_now":
            return None
        await self._publish(
            title=f"Approval Needed: {action.subject[:70]}",
            message=f"To: {action.recipient}\nSummary: {action.original_summary}\n{notes}",
            priority="5" if urgency == "act_now" else "3",
            tags="email,bell",
        )
        return None

    async def update_action_card(self, action: PendingAction, status_banner: str) -> None:
        return None

    async def notify_followup_nudge(self, item: FollowUpItem) -> None:
        await self._publish(
            title=f"Follow-Up Due: {item.subject[:70]}",
            message=(
                f"You acked {item.recipient} earlier ({item.acked_at}) — "
                f"no real follow-up sent yet.\nSummary: {item.summary}"
            ),
            priority="4",
            tags="alarm_clock,email",
        )

    async def notify_morning_brief(self, html_text: str) -> None:
        await self._publish(
            title="NOC Morning Brief",
            message=_strip_html(html_text)[:1200],
            priority="3",
            tags="sun_with_face,bar_chart",
        )

    async def notify_system_alert(self, text: str) -> None:
        await self._publish(
            title="EmailBot System Alert",
            message=_strip_html(text)[:500],
            priority="5",
            tags="sos",
        )
