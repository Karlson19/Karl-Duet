"""Unit tests for Telegram approval channel authorization and callback routing."""

from __future__ import annotations

from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from emailbot.approvals.telegram import TelegramApprovalChannel
from emailbot.config import Settings
from emailbot.db import Database


@pytest.mark.asyncio
async def test_telegram_rejects_unauthorized_chat_and_routes_authorized_callbacks() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = Settings(
            telegram_bot_token="123:fake",
            telegram_allowed_chat_id=555000,
        )
        tg = TelegramApprovalChannel(settings, db)

        fake_pipeline = SimpleNamespace(
            approve_and_send=AsyncMock(return_value="✅ Reply sent!"),
            cancel_or_keep_draft=AsyncMock(return_value="✖️ Cancelled"),
            discard_action=AsyncMock(return_value="🗑️ Discarded"),
            begin_edit=AsyncMock(return_value=(True, "✏️ Editing")),
        )
        tg.bind_pipeline(fake_pipeline)  # type: ignore[arg-type]

        # Unauthorized user pressing a callback button must be blocked
        unauth_q = SimpleNamespace(data="act:abc123:send", answer=AsyncMock())
        unauth_update = SimpleNamespace(
            effective_chat=SimpleNamespace(id=999999),
            callback_query=unauth_q,
        )
        await tg._on_callback(unauth_update, None)  # type: ignore[arg-type]
        fake_pipeline.approve_and_send.assert_not_awaited()
        unauth_q.answer.assert_awaited_with("Unauthorized", show_alert=True)

        # Authorized user pressing Send must invoke pipeline.approve_and_send
        auth_q = SimpleNamespace(data="act:abc123:send", answer=AsyncMock())
        auth_update = SimpleNamespace(
            effective_chat=SimpleNamespace(id=555000),
            callback_query=auth_q,
        )
        await tg._on_callback(auth_update, None)  # type: ignore[arg-type]
        fake_pipeline.approve_and_send.assert_awaited_once_with("abc123")
        auth_q.answer.assert_awaited_with("✅ Reply sent!")

        # Authorized user pressing Cancel must invoke cancel_or_keep_draft
        cancel_q = SimpleNamespace(data="act:abc123:cancel", answer=AsyncMock())
        cancel_update = SimpleNamespace(
            effective_chat=SimpleNamespace(id=555000),
            callback_query=cancel_q,
        )
        await tg._on_callback(cancel_update, None)  # type: ignore[arg-type]
        fake_pipeline.cancel_or_keep_draft.assert_awaited_once_with("abc123")
    finally:
        await db.close()
