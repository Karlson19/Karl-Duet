"""Async SQLite (WAL) persistence for idempotency, pending acks, dedup, cooldowns, and audit logs."""

from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import aiosqlite


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def utc_now_iso() -> str:
    return utc_now().isoformat(timespec="seconds")


@dataclass
class PendingAction:
    id: str
    kind: str  # "vip_delayed_ack" | "approval_draft"
    message_id: str
    thread_id: str
    recipient: str
    cc: str
    subject: str
    draft_id: str
    draft_body: str
    original_summary: str
    rule_name: str
    status: str  # pending | editing | sent | cancelled | kept_draft | discarded | expired | aborted_user_replied | cleaned_user_replied | cleaned_stale | failed
    send_after: str | None
    expires_at: str | None
    telegram_chat_id: int | None
    telegram_message_id: int | None
    rfc_message_id: str
    references: str
    vip_email: str
    created_at: str
    updated_at: str


@dataclass
class FollowUpItem:
    id: str
    thread_id: str
    ack_message_id: str
    original_message_id: str
    recipient: str
    subject: str
    summary: str
    acked_at: str
    remind_at: str
    status: str  # open | reminded | resolved | dismissed
    reminded_count: int
    updated_at: str


SCHEMA_SQL = """
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA busy_timeout=5000;
PRAGMA foreign_keys=ON;

CREATE TABLE IF NOT EXISTS kv_state (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS processed_messages (
    message_id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL,
    sender TEXT NOT NULL,
    subject TEXT NOT NULL,
    category TEXT NOT NULL,
    label_applied TEXT NOT NULL DEFAULT '',
    action_taken TEXT NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    processed_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS thread_acks (
    thread_id TEXT NOT NULL,
    vip_email TEXT NOT NULL,
    ack_count INTEGER NOT NULL DEFAULT 0,
    last_acked_at TEXT NOT NULL,
    PRIMARY KEY (thread_id, vip_email)
);

CREATE TABLE IF NOT EXISTS pending_actions (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    message_id TEXT NOT NULL,
    thread_id TEXT NOT NULL,
    recipient TEXT NOT NULL,
    cc TEXT NOT NULL DEFAULT '',
    subject TEXT NOT NULL,
    draft_id TEXT NOT NULL DEFAULT '',
    draft_body TEXT NOT NULL,
    original_summary TEXT NOT NULL DEFAULT '',
    rule_name TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL,
    send_after TEXT,
    expires_at TEXT,
    telegram_chat_id INTEGER,
    telegram_message_id INTEGER,
    rfc_message_id TEXT NOT NULL DEFAULT '',
    references_hdr TEXT NOT NULL DEFAULT '',
    vip_email TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_pending_status_send ON pending_actions(status, send_after);
CREATE INDEX IF NOT EXISTS idx_pending_status_exp ON pending_actions(status, expires_at);

CREATE TABLE IF NOT EXISTS alert_dedup (
    dedup_key TEXT PRIMARY KEY,
    last_sent_at TEXT NOT NULL,
    suppressed_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS provider_cooldowns (
    provider_model TEXT PRIMARY KEY,
    cooldown_until TEXT NOT NULL,
    reason TEXT NOT NULL DEFAULT '',
    error_count INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS daily_counters (
    day_utc TEXT NOT NULL,
    metric TEXT NOT NULL,
    count INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (day_utc, metric)
);

CREATE TABLE IF NOT EXISTS audit_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    event_type TEXT NOT NULL,
    message_id TEXT NOT NULL DEFAULT '',
    thread_id TEXT NOT NULL DEFAULT '',
    details_json TEXT NOT NULL DEFAULT '{}'
);

CREATE TABLE IF NOT EXISTS followups (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL,
    ack_message_id TEXT NOT NULL,
    original_message_id TEXT NOT NULL,
    recipient TEXT NOT NULL,
    subject TEXT NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    acked_at TEXT NOT NULL,
    remind_at TEXT NOT NULL,
    status TEXT NOT NULL,
    reminded_count INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_followups_status_remind ON followups(status, remind_at);
CREATE INDEX IF NOT EXISTS idx_processed_time ON processed_messages(processed_at);

CREATE TABLE IF NOT EXISTS incident_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    entity TEXT NOT NULL,
    created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_incident_time ON incident_events(created_at);

CREATE TABLE IF NOT EXISTS runbook_notes (
    id TEXT PRIMARY KEY,
    keyword TEXT NOT NULL,
    title TEXT NOT NULL,
    steps TEXT NOT NULL,
    reply_template TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_runbook_keyword ON runbook_notes(keyword);

CREATE TABLE IF NOT EXISTS blast_snapshots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_key TEXT NOT NULL,
    job_id TEXT NOT NULL DEFAULT '',
    account TEXT NOT NULL,
    message_id TEXT NOT NULL DEFAULT '',
    total INTEGER NOT NULL DEFAULT 0,
    delivered INTEGER NOT NULL DEFAULT 0,
    delivered_pct REAL NOT NULL DEFAULT 0.0,
    acknowledged INTEGER NOT NULL DEFAULT 0,
    ack_pct REAL NOT NULL DEFAULT 0.0,
    failed_pct REAL NOT NULL DEFAULT 0.0,
    recorded_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_blast_job_time ON blast_snapshots(job_key, recorded_at);

CREATE TABLE IF NOT EXISTS escalation_routes (
    id TEXT PRIMARY KEY,
    team_name TEXT NOT NULL,
    keywords TEXT NOT NULL,
    email TEXT NOT NULL DEFAULT '',
    whatsapp_group TEXT NOT NULL DEFAULT '',
    note_template TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS commitments (
    id TEXT PRIMARY KEY,
    message_id TEXT NOT NULL,
    thread_id TEXT NOT NULL,
    sender TEXT NOT NULL,
    subject TEXT NOT NULL,
    excerpt TEXT NOT NULL,
    kind TEXT NOT NULL,
    due_hint TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'open',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_commitments_status ON commitments(status, created_at);

CREATE TABLE IF NOT EXISTS monitored_endpoints (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    method TEXT NOT NULL DEFAULT 'GET',
    expected_status INTEGER NOT NULL DEFAULT 200,
    enabled INTEGER NOT NULL DEFAULT 1,
    last_status TEXT NOT NULL DEFAULT 'unknown',
    last_code INTEGER NOT NULL DEFAULT 0,
    last_latency_ms INTEGER NOT NULL DEFAULT 0,
    last_error TEXT NOT NULL DEFAULT '',
    last_checked_at TEXT NOT NULL DEFAULT '',
    total_checks INTEGER NOT NULL DEFAULT 0,
    ok_checks INTEGER NOT NULL DEFAULT 0,
    consecutive_failures INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS message_playbooks (
    message_id TEXT PRIMARY KEY,
    playbook_json TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS watch_missions (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    natural_instruction TEXT NOT NULL,
    trigger_type TEXT NOT NULL,
    target_thread_id TEXT NOT NULL DEFAULT '',
    target_sender TEXT NOT NULL DEFAULT '',
    target_keyword TEXT NOT NULL DEFAULT '',
    metric_entity TEXT NOT NULL DEFAULT '',
    metric_op TEXT NOT NULL DEFAULT '<',
    metric_value REAL NOT NULL DEFAULT 0,
    min_hits INTEGER NOT NULL DEFAULT 1,
    hit_count INTEGER NOT NULL DEFAULT 0,
    action_mode TEXT NOT NULL DEFAULT 'alert_vip',
    escalation_to TEXT NOT NULL DEFAULT '',
    expires_at TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'active',
    last_match_summary TEXT NOT NULL DEFAULT '',
    last_message_id TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    triggered_at TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_missions_status ON watch_missions(status, expires_at);

CREATE TABLE IF NOT EXISTS ops_events (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    title TEXT NOT NULL,
    entity TEXT NOT NULL DEFAULT 'General',
    starts_at TEXT NOT NULL,
    ends_at TEXT NOT NULL,
    silence_alerts INTEGER NOT NULL DEFAULT 1,
    source_message_id TEXT NOT NULL DEFAULT '',
    sender TEXT NOT NULL DEFAULT '',
    notes TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'scheduled',
    reminded INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_ops_events_window ON ops_events(status, starts_at, ends_at);

CREATE TABLE IF NOT EXISTS ghost_drafts (
    message_id TEXT PRIMARY KEY,
    drafts_json TEXT NOT NULL,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS attachment_analyses (
    cache_key TEXT PRIMARY KEY,
    message_id TEXT NOT NULL,
    filename TEXT NOT NULL,
    mime_type TEXT NOT NULL DEFAULT '',
    size_bytes INTEGER NOT NULL DEFAULT 0,
    analysis_json TEXT NOT NULL,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS jarvis_memories (
    id TEXT PRIMARY KEY,
    category TEXT NOT NULL DEFAULT 'fact',
    subject_key TEXT NOT NULL DEFAULT '',
    content TEXT NOT NULL,
    source TEXT NOT NULL DEFAULT 'user',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_memories_cat ON jarvis_memories(category, updated_at);

CREATE TABLE IF NOT EXISTS tribal_owners (
    id TEXT PRIMARY KEY,
    topic_key TEXT NOT NULL,
    topic_label TEXT NOT NULL,
    owner_name TEXT NOT NULL,
    owner_email TEXT NOT NULL,
    mention_count INTEGER NOT NULL DEFAULT 1,
    last_message_id TEXT NOT NULL DEFAULT '',
    last_subject TEXT NOT NULL DEFAULT '',
    sample_snippet TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tribal_topic ON tribal_owners(topic_key, mention_count);

CREATE TABLE IF NOT EXISTS conversations (
    thread_id TEXT PRIMARY KEY,
    subject TEXT NOT NULL DEFAULT '',
    state TEXT NOT NULL DEFAULT 'team',
    needs_answer INTEGER NOT NULL DEFAULT 0,
    owner TEXT NOT NULL DEFAULT '',
    client TEXT NOT NULL DEFAULT '',
    via_group TEXT NOT NULL DEFAULT '',
    people TEXT NOT NULL DEFAULT '[]',
    last_name TEXT NOT NULL DEFAULT '',
    last_role TEXT NOT NULL DEFAULT '',
    last_text TEXT NOT NULL DEFAULT '',
    last_message_id TEXT NOT NULL DEFAULT '',
    last_at TEXT NOT NULL DEFAULT '',
    open_message_id TEXT NOT NULL DEFAULT '',
    waiting_since TEXT NOT NULL DEFAULT '',
    message_count INTEGER NOT NULL DEFAULT 0,
    title TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    suggestion TEXT NOT NULL DEFAULT '',
    urgency TEXT NOT NULL DEFAULT 'fyi',
    is_vip INTEGER NOT NULL DEFAULT 0,
    done_message_id TEXT NOT NULL DEFAULT '',
    snoozed_until TEXT NOT NULL DEFAULT '',
    alerted_message_id TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_conversations_last ON conversations(last_at);

CREATE TABLE IF NOT EXISTS personal_tasks (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    notes TEXT NOT NULL DEFAULT '',
    priority TEXT NOT NULL DEFAULT 'normal',
    category TEXT NOT NULL DEFAULT 'personal',
    remind_at TEXT NOT NULL DEFAULT '',
    reminded INTEGER NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'open',
    created_at TEXT NOT NULL,
    completed_at TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_tasks_status ON personal_tasks(status, remind_at);
"""


class Database:
    """Thin async SQLite store with WAL durability."""

    def __init__(self, db_path: Path | str) -> None:
        self.db_path = Path(db_path)
        self._conn: aiosqlite.Connection | None = None

    @property
    def conn(self) -> aiosqlite.Connection:
        if self._conn is None:
            raise RuntimeError("Database not connected; call connect() first.")
        return self._conn

    async def connect(self) -> None:
        if str(self.db_path) != ":memory:":
            self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._conn = await aiosqlite.connect(str(self.db_path))
        self._conn.row_factory = aiosqlite.Row
        await self._conn.executescript(SCHEMA_SQL)
        # Safe forward migration for existing SQLite databases created before summary column
        async with self._conn.execute("PRAGMA table_info(processed_messages)") as cur:
            cols = {row["name"] for row in await cur.fetchall()}
        if "summary" not in cols:
            await self._conn.execute(
                "ALTER TABLE processed_messages ADD COLUMN summary TEXT NOT NULL DEFAULT ''"
            )
        await self._conn.commit()

    async def close(self) -> None:
        if self._conn is not None:
            await self._conn.close()
            self._conn = None

    # --- KV state ---

    async def get_kv(self, key: str) -> str | None:
        async with self.conn.execute("SELECT value FROM kv_state WHERE key = ?", (key,)) as cur:
            row = await cur.fetchone()
            return row["value"] if row else None

    async def set_kv(self, key: str, value: str) -> None:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO kv_state (key, value, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
            """,
            (key, value, now),
        )
        await self.conn.commit()

    async def delete_kv(self, key: str) -> None:
        await self.conn.execute("DELETE FROM kv_state WHERE key = ?", (key,))
        await self.conn.commit()

    # --- Processed message idempotency ---

    async def is_processed(self, message_id: str) -> bool:
        async with self.conn.execute(
            "SELECT 1 FROM processed_messages WHERE message_id = ?", (message_id,)
        ) as cur:
            return (await cur.fetchone()) is not None

    async def mark_processed(
        self,
        message_id: str,
        thread_id: str,
        sender: str,
        subject: str,
        category: str,
        label_applied: str,
        action_taken: str,
        summary: str = "",
    ) -> None:
        await self.conn.execute(
            """
            INSERT OR IGNORE INTO processed_messages
            (message_id, thread_id, sender, subject, category, label_applied, action_taken, summary, processed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                message_id,
                thread_id,
                sender,
                subject,
                category,
                label_applied,
                action_taken,
                summary[:400],
                utc_now_iso(),
            ),
        )
        await self.conn.commit()

    # --- Thread ack locks ---

    async def get_thread_ack_count(self, thread_id: str, vip_email: str) -> int:
        async with self.conn.execute(
            "SELECT ack_count FROM thread_acks WHERE thread_id = ? AND vip_email = ?",
            (thread_id, vip_email.lower()),
        ) as cur:
            row = await cur.fetchone()
            return int(row["ack_count"]) if row else 0

    async def increment_thread_ack(self, thread_id: str, vip_email: str) -> int:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO thread_acks (thread_id, vip_email, ack_count, last_acked_at)
            VALUES (?, ?, 1, ?)
            ON CONFLICT(thread_id, vip_email)
            DO UPDATE SET ack_count = ack_count + 1, last_acked_at = excluded.last_acked_at
            """,
            (thread_id, vip_email.lower(), now),
        )
        await self.conn.commit()
        return await self.get_thread_ack_count(thread_id, vip_email)

    # --- Alert deduplication ---

    async def check_and_record_alert_dedup(
        self,
        dedup_key: str,
        window_minutes: int,
        now: datetime | None = None,
    ) -> tuple[bool, int]:
        """Return (should_send, suppressed_count_since_last_send).

        If window_minutes <= 0, always returns (True, 0).
        """
        if window_minutes <= 0:
            return True, 0

        ts = now or utc_now()
        async with self.conn.execute(
            "SELECT last_sent_at, suppressed_count FROM alert_dedup WHERE dedup_key = ?",
            (dedup_key,),
        ) as cur:
            row = await cur.fetchone()

        if row is None:
            await self.conn.execute(
                "INSERT INTO alert_dedup (dedup_key, last_sent_at, suppressed_count) VALUES (?, ?, 0)",
                (dedup_key, ts.isoformat(timespec="seconds")),
            )
            await self.conn.commit()
            return True, 0

        last_sent = datetime.fromisoformat(row["last_sent_at"])
        if last_sent.tzinfo is None:
            last_sent = last_sent.replace(tzinfo=timezone.utc)

        if ts - last_sent < timedelta(minutes=window_minutes):
            await self.conn.execute(
                "UPDATE alert_dedup SET suppressed_count = suppressed_count + 1 WHERE dedup_key = ?",
                (dedup_key,),
            )
            await self.conn.commit()
            return False, int(row["suppressed_count"]) + 1

        suppressed = int(row["suppressed_count"])
        await self.conn.execute(
            "UPDATE alert_dedup SET last_sent_at = ?, suppressed_count = 0 WHERE dedup_key = ?",
            (ts.isoformat(timespec="seconds"), dedup_key),
        )
        await self.conn.commit()
        return True, suppressed

    # --- Provider cooldown circuit breakers ---

    async def get_provider_cooldown(
        self, provider_model: str, now: datetime | None = None
    ) -> datetime | None:
        ts = now or utc_now()
        async with self.conn.execute(
            "SELECT cooldown_until FROM provider_cooldowns WHERE provider_model = ?",
            (provider_model,),
        ) as cur:
            row = await cur.fetchone()
        if not row:
            return None
        until = datetime.fromisoformat(row["cooldown_until"])
        if until.tzinfo is None:
            until = until.replace(tzinfo=timezone.utc)
        if until <= ts:
            await self.clear_provider_cooldown(provider_model)
            return None
        return until

    async def set_provider_cooldown(
        self,
        provider_model: str,
        seconds: int,
        reason: str = "",
        now: datetime | None = None,
    ) -> datetime:
        ts = now or utc_now()
        until = ts + timedelta(seconds=max(1, seconds))
        await self.conn.execute(
            """
            INSERT INTO provider_cooldowns (provider_model, cooldown_until, reason, error_count)
            VALUES (?, ?, ?, 1)
            ON CONFLICT(provider_model) DO UPDATE SET
                cooldown_until = excluded.cooldown_until,
                reason = excluded.reason,
                error_count = error_count + 1
            """,
            (provider_model, until.isoformat(timespec="seconds"), reason[:300]),
        )
        await self.conn.commit()
        return until

    async def clear_provider_cooldown(self, provider_model: str) -> None:
        await self.conn.execute(
            "DELETE FROM provider_cooldowns WHERE provider_model = ?",
            (provider_model,),
        )
        await self.conn.commit()

    async def list_active_cooldowns(self, now: datetime | None = None) -> list[dict[str, Any]]:
        ts = (now or utc_now()).isoformat(timespec="seconds")
        async with self.conn.execute(
            "SELECT provider_model, cooldown_until, reason, error_count "
            "FROM provider_cooldowns WHERE cooldown_until > ? ORDER BY cooldown_until ASC",
            (ts,),
        ) as cur:
            rows = await cur.fetchall()
            return [dict(r) for r in rows]

    # --- Daily counters ---

    async def increment_daily_counter(
        self, metric: str, amount: int = 1, day_utc: str | None = None
    ) -> int:
        day = day_utc or utc_now().strftime("%Y-%m-%d")
        await self.conn.execute(
            """
            INSERT INTO daily_counters (day_utc, metric, count) VALUES (?, ?, ?)
            ON CONFLICT(day_utc, metric) DO UPDATE SET count = count + excluded.count
            """,
            (day, metric, amount),
        )
        await self.conn.commit()
        return await self.get_daily_counter(metric, day_utc=day)

    async def get_daily_counter(self, metric: str, day_utc: str | None = None) -> int:
        day = day_utc or utc_now().strftime("%Y-%m-%d")
        async with self.conn.execute(
            "SELECT count FROM daily_counters WHERE day_utc = ? AND metric = ?",
            (day, metric),
        ) as cur:
            row = await cur.fetchone()
            return int(row["count"]) if row else 0

    async def get_today_metrics(self, day_utc: str | None = None) -> dict[str, int]:
        day = day_utc or utc_now().strftime("%Y-%m-%d")
        async with self.conn.execute(
            "SELECT metric, count FROM daily_counters WHERE day_utc = ?",
            (day,),
        ) as cur:
            rows = await cur.fetchall()
            return {r["metric"]: int(r["count"]) for r in rows}

    # --- Pending actions (delayed VIP acks & Telegram draft approvals) ---

    def _row_to_pending(self, row: aiosqlite.Row) -> PendingAction:
        return PendingAction(
            id=row["id"],
            kind=row["kind"],
            message_id=row["message_id"],
            thread_id=row["thread_id"],
            recipient=row["recipient"],
            cc=row["cc"],
            subject=row["subject"],
            draft_id=row["draft_id"],
            draft_body=row["draft_body"],
            original_summary=row["original_summary"],
            rule_name=row["rule_name"],
            status=row["status"],
            send_after=row["send_after"],
            expires_at=row["expires_at"],
            telegram_chat_id=row["telegram_chat_id"],
            telegram_message_id=row["telegram_message_id"],
            rfc_message_id=row["rfc_message_id"],
            references=row["references_hdr"],
            vip_email=row["vip_email"],
            created_at=row["created_at"],
            updated_at=row["updated_at"],
        )

    async def create_pending_action(self, action: PendingAction) -> None:
        await self.conn.execute(
            """
            INSERT INTO pending_actions (
                id, kind, message_id, thread_id, recipient, cc, subject,
                draft_id, draft_body, original_summary, rule_name, status,
                send_after, expires_at, telegram_chat_id, telegram_message_id,
                rfc_message_id, references_hdr, vip_email, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                action.id,
                action.kind,
                action.message_id,
                action.thread_id,
                action.recipient,
                action.cc,
                action.subject,
                action.draft_id,
                action.draft_body,
                action.original_summary,
                action.rule_name,
                action.status,
                action.send_after,
                action.expires_at,
                action.telegram_chat_id,
                action.telegram_message_id,
                action.rfc_message_id,
                action.references,
                action.vip_email,
                action.created_at,
                action.updated_at,
            ),
        )
        await self.conn.commit()

    async def get_pending_action(self, action_id: str) -> PendingAction | None:
        async with self.conn.execute(
            "SELECT * FROM pending_actions WHERE id = ?", (action_id,)
        ) as cur:
            row = await cur.fetchone()
            return self._row_to_pending(row) if row else None

    async def update_pending_action(self, action_id: str, **fields: Any) -> None:
        allowed = {
            "draft_id",
            "draft_body",
            "status",
            "send_after",
            "expires_at",
            "telegram_chat_id",
            "telegram_message_id",
            "kind",
        }
        updates = {k: v for k, v in fields.items() if k in allowed}
        if not updates:
            return
        updates["updated_at"] = utc_now_iso()
        cols = ", ".join(f"{k} = ?" for k in updates)
        params = list(updates.values()) + [action_id]
        await self.conn.execute(f"UPDATE pending_actions SET {cols} WHERE id = ?", params)
        await self.conn.commit()

    async def transition_pending_action(
        self,
        action_id: str,
        *,
        from_statuses: set[str] | frozenset[str] | tuple[str, ...],
        to_status: str,
        **fields: Any,
    ) -> bool:
        """Atomically move an action to ``to_status`` only if it is still in ``from_statuses``.

        Returns True if this caller won the transition. Use it before any side effect
        (sending, deleting a draft) so a Telegram tap, the Flutter app, and the delayed-ack
        ticker can never act on the same action twice.
        """
        allowed = {"draft_id", "draft_body", "send_after", "expires_at", "kind"}
        updates = {k: v for k, v in fields.items() if k in allowed}
        updates["status"] = to_status
        updates["updated_at"] = utc_now_iso()
        statuses = list(from_statuses)
        if not statuses:
            return False
        cols = ", ".join(f"{k} = ?" for k in updates)
        placeholders = ",".join("?" for _ in statuses)
        cur = await self.conn.execute(
            f"UPDATE pending_actions SET {cols} WHERE id = ? AND status IN ({placeholders})",
            [*updates.values(), action_id, *statuses],
        )
        won = cur.rowcount == 1
        await cur.close()
        await self.conn.commit()
        return won

    async def recover_interrupted_sends(self) -> list[PendingAction]:
        """Flag actions left in 'sending' by a crash/restart as 'failed' (we can't know if Gmail sent them)."""
        async with self.conn.execute(
            "SELECT * FROM pending_actions WHERE status = 'sending'"
        ) as cur:
            stuck = [self._row_to_pending(r) for r in await cur.fetchall()]
        if stuck:
            await self.conn.execute(
                "UPDATE pending_actions SET status = 'failed', updated_at = ? WHERE status = 'sending'",
                (utc_now_iso(),),
            )
            await self.conn.commit()
        return stuck

    async def list_due_delayed_acks(self, now: datetime | None = None) -> list[PendingAction]:
        ts = (now or utc_now()).isoformat(timespec="seconds")
        async with self.conn.execute(
            """
            SELECT * FROM pending_actions
            WHERE kind = 'vip_delayed_ack' AND status = 'pending' AND send_after <= ?
            ORDER BY send_after ASC
            """,
            (ts,),
        ) as cur:
            rows = await cur.fetchall()
            return [self._row_to_pending(r) for r in rows]

    async def list_open_pending_actions(self, kind: str | None = None) -> list[PendingAction]:
        if kind:
            sql = "SELECT * FROM pending_actions WHERE status IN ('pending', 'editing') AND kind = ? ORDER BY created_at DESC"
            params: tuple[Any, ...] = (kind,)
        else:
            sql = "SELECT * FROM pending_actions WHERE status IN ('pending', 'editing') ORDER BY created_at DESC"
            params = ()
        async with self.conn.execute(sql, params) as cur:
            rows = await cur.fetchall()
            return [self._row_to_pending(r) for r in rows]

    async def find_editing_action_for_chat(self, chat_id: int) -> PendingAction | None:
        async with self.conn.execute(
            """
            SELECT * FROM pending_actions
            WHERE status = 'editing' AND telegram_chat_id = ?
            ORDER BY updated_at DESC LIMIT 1
            """,
            (chat_id,),
        ) as cur:
            row = await cur.fetchone()
            return self._row_to_pending(row) if row else None

    async def expire_stale_pending_actions(
        self, now: datetime | None = None
    ) -> list[PendingAction]:
        ts = (now or utc_now()).isoformat(timespec="seconds")
        async with self.conn.execute(
            """
            SELECT * FROM pending_actions
            WHERE status IN ('pending', 'editing') AND expires_at IS NOT NULL AND expires_at <= ?
            """,
            (ts,),
        ) as cur:
            rows = await cur.fetchall()
            expired = [self._row_to_pending(r) for r in rows]
        if expired:
            ids = [a.id for a in expired]
            placeholders = ",".join("?" for _ in ids)
            # Re-check status in the UPDATE so an action claimed for sending in the meantime is never overwritten
            await self.conn.execute(
                f"UPDATE pending_actions SET status = 'expired', updated_at = ? "
                f"WHERE id IN ({placeholders}) AND status IN ('pending', 'editing')",
                [ts, *ids],
            )
            await self.conn.commit()
            async with self.conn.execute(
                f"SELECT id FROM pending_actions WHERE id IN ({placeholders}) AND status = 'expired'",
                ids,
            ) as cur:
                really_expired = {r["id"] for r in await cur.fetchall()}
            expired = [a for a in expired if a.id in really_expired]
        return expired

    async def list_actions_with_active_drafts(self) -> list[PendingAction]:
        """Return non-sent actions that still reference a Gmail draft ID for cleanup checks."""
        async with self.conn.execute(
            """
            SELECT * FROM pending_actions
            WHERE draft_id != ''
              AND status IN ('pending', 'kept_draft', 'cancelled', 'expired')
            ORDER BY created_at ASC
            """
        ) as cur:
            rows = await cur.fetchall()
            return [self._row_to_pending(r) for r in rows]

    # --- Processed message queries (for Morning Brief & Flutter API) ---

    async def list_processed_messages(
        self, *, category: str | None = None, limit: int = 50
    ) -> list[dict[str, Any]]:
        if category:
            sql = (
                "SELECT * FROM processed_messages WHERE category = ? "
                "ORDER BY processed_at DESC LIMIT ?"
            )
            params: tuple[Any, ...] = (category, limit)
        else:
            sql = "SELECT * FROM processed_messages ORDER BY processed_at DESC LIMIT ?"
            params = (limit,)
        async with self.conn.execute(sql, params) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def list_processed_since(self, since_iso: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM processed_messages WHERE processed_at >= ? ORDER BY processed_at DESC",
            (since_iso,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def search_processed(
        self,
        *,
        patterns: list[str] | None = None,
        start: datetime | None = None,
        end: datetime | None = None,
        categories: tuple[str, ...] = (),
        limit: int = 300,
    ) -> list[dict[str, Any]]:
        """Processed emails matching any LIKE pattern (subject, sender or summary) in a time range, newest first."""
        where: list[str] = []
        params: list[Any] = []
        for moment, op in ((start, ">="), (end, "<")):
            if moment is not None:
                where.append(f"processed_at {op} ?")
                params.append(moment.astimezone(timezone.utc).isoformat(timespec="seconds"))
        if categories:
            where.append(f"category IN ({','.join('?' * len(categories))})")
            params += categories
        if patterns:
            one = "(subject LIKE ? ESCAPE '\\' OR sender LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\')"
            where.append("(" + " OR ".join([one] * len(patterns)) + ")")
            params += [p for pat in patterns for p in (pat, pat, pat)]
        sql = (
            "SELECT * FROM processed_messages"
            + (f" WHERE {' AND '.join(where)}" if where else "")
            + " ORDER BY processed_at DESC LIMIT ?"
        )
        async with self.conn.execute(sql, (*params, limit)) as cur:
            return [dict(r) for r in await cur.fetchall()]

    # --- Follow-up tracker (Awaiting Your Update after VIP Auto-Ack) ---

    def _row_to_followup(self, row: aiosqlite.Row) -> FollowUpItem:
        return FollowUpItem(
            id=row["id"],
            thread_id=row["thread_id"],
            ack_message_id=row["ack_message_id"],
            original_message_id=row["original_message_id"],
            recipient=row["recipient"],
            subject=row["subject"],
            summary=row["summary"],
            acked_at=row["acked_at"],
            remind_at=row["remind_at"],
            status=row["status"],
            reminded_count=int(row["reminded_count"]),
            updated_at=row["updated_at"],
        )

    async def create_followup(self, item: FollowUpItem) -> None:
        await self.conn.execute(
            """
            INSERT INTO followups (
                id, thread_id, ack_message_id, original_message_id, recipient,
                subject, summary, acked_at, remind_at, status, reminded_count, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                item.id,
                item.thread_id,
                item.ack_message_id,
                item.original_message_id,
                item.recipient,
                item.subject,
                item.summary,
                item.acked_at,
                item.remind_at,
                item.status,
                item.reminded_count,
                item.updated_at,
            ),
        )
        await self.conn.commit()

    async def get_followup(self, followup_id: str) -> FollowUpItem | None:
        async with self.conn.execute(
            "SELECT * FROM followups WHERE id = ?", (followup_id,)
        ) as cur:
            row = await cur.fetchone()
            return self._row_to_followup(row) if row else None

    async def list_open_followups(self) -> list[FollowUpItem]:
        async with self.conn.execute(
            "SELECT * FROM followups WHERE status IN ('open', 'reminded') ORDER BY remind_at ASC"
        ) as cur:
            return [self._row_to_followup(r) for r in await cur.fetchall()]

    async def list_due_followups(self, now: datetime | None = None) -> list[FollowUpItem]:
        ts = (now or utc_now()).isoformat(timespec="seconds")
        async with self.conn.execute(
            """
            SELECT * FROM followups
            WHERE status = 'open' AND remind_at <= ?
            ORDER BY remind_at ASC
            """,
            (ts,),
        ) as cur:
            return [self._row_to_followup(r) for r in await cur.fetchall()]

    async def update_followup(
        self,
        followup_id: str,
        *,
        status: str | None = None,
        remind_at: str | None = None,
        increment_reminded: bool = False,
    ) -> None:
        parts: list[str] = []
        params: list[Any] = []
        if status is not None:
            parts.append("status = ?")
            params.append(status)
        if remind_at is not None:
            parts.append("remind_at = ?")
            params.append(remind_at)
        if increment_reminded:
            parts.append("reminded_count = reminded_count + 1")
        if not parts:
            return
        parts.append("updated_at = ?")
        params.append(utc_now_iso())
        params.append(followup_id)
        await self.conn.execute(f"UPDATE followups SET {', '.join(parts)} WHERE id = ?", params)
        await self.conn.commit()

    # --- Incident storm correlator (detects multi-server/multi-service outages within 10m) ---

    async def record_and_check_incident_storm(
        self,
        entity: str,
        *,
        window_minutes: int = 10,
        now: datetime | None = None,
    ) -> list[str]:
        """Record a critical incident entity and return distinct active entities in the rolling window."""
        if not entity:
            return []
        ts = now or utc_now()
        cutoff = (ts - timedelta(minutes=window_minutes)).isoformat(timespec="seconds")
        await self.conn.execute(
            "INSERT INTO incident_events (entity, created_at) VALUES (?, ?)",
            (entity, ts.isoformat(timespec="seconds")),
        )
        # Prune old events > 2 hours to keep SQLite tiny
        prune_cutoff = (ts - timedelta(hours=2)).isoformat(timespec="seconds")
        await self.conn.execute("DELETE FROM incident_events WHERE created_at < ?", (prune_cutoff,))
        await self.conn.commit()

        async with self.conn.execute(
            "SELECT DISTINCT entity FROM incident_events WHERE created_at >= ? ORDER BY entity ASC",
            (cutoff,),
        ) as cur:
            return [str(r["entity"]) for r in await cur.fetchall()]

    # --- Runbook & Past-Fix Memory ---

    async def list_runbook_notes(self) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM runbook_notes ORDER BY updated_at DESC"
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def upsert_runbook_note(
        self,
        *,
        note_id: str,
        keyword: str,
        title: str,
        steps: str,
        reply_template: str = "",
    ) -> dict[str, Any]:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO runbook_notes (id, keyword, title, steps, reply_template, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                keyword = excluded.keyword,
                title = excluded.title,
                steps = excluded.steps,
                reply_template = excluded.reply_template,
                updated_at = excluded.updated_at
            """,
            (note_id, keyword.strip().lower(), title.strip(), steps.strip(), reply_template.strip(), now, now),
        )
        await self.conn.commit()
        async with self.conn.execute("SELECT * FROM runbook_notes WHERE id = ?", (note_id,)) as cur:
            row = await cur.fetchone()
            return dict(row) if row else {}

    async def delete_runbook_note(self, note_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM runbook_notes WHERE id = ?", (note_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    async def find_matching_runbooks(self, text: str) -> list[dict[str, Any]]:
        hay = (text or "").lower()
        if not hay:
            return []
        notes = await self.list_runbook_notes()
        matched: list[dict[str, Any]] = []
        for n in notes:
            kw = str(n.get("keyword") or "").strip().lower()
            if kw and (kw in hay or any(tok and tok in hay for tok in kw.split(","))):
                matched.append(n)
        return matched[:5]

    async def list_similar_processed(
        self,
        keywords: list[str],
        *,
        exclude_message_id: str = "",
        limit: int = 6,
    ) -> list[dict[str, Any]]:
        clean_kws = [k.strip().lower() for k in keywords if len(k.strip()) >= 3][:6]
        if not clean_kws:
            return []
        clauses = " OR ".join(["LOWER(subject) LIKE ? OR LOWER(summary) LIKE ?" for _ in clean_kws])
        params: list[Any] = []
        for kw in clean_kws:
            pat = f"%{kw}%"
            params.extend([pat, pat])
        params.extend([exclude_message_id, limit])
        async with self.conn.execute(
            f"""
            SELECT * FROM processed_messages
            WHERE ({clauses}) AND message_id != ?
            ORDER BY processed_at DESC
            LIMIT ?
            """,
            params,
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def list_pending_since(self, since_iso: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM pending_actions WHERE created_at >= ? ORDER BY created_at DESC",
            (since_iso,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def list_followups_since(self, since_iso: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM followups WHERE acked_at >= ? ORDER BY acked_at DESC",
            (since_iso,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    # --- Live Blast Velocity & Stall Snapshots ---

    async def record_blast_snapshot(
        self,
        *,
        job_key: str,
        job_id: str,
        account: str,
        message_id: str,
        total: int,
        delivered: int,
        delivered_pct: float,
        acknowledged: int,
        ack_pct: float,
        failed_pct: float,
        recorded_at: str | None = None,
    ) -> None:
        ts = recorded_at or utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO blast_snapshots (
                job_key, job_id, account, message_id, total, delivered,
                delivered_pct, acknowledged, ack_pct, failed_pct, recorded_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                job_key,
                job_id,
                account,
                message_id,
                total,
                delivered,
                delivered_pct,
                acknowledged,
                ack_pct,
                failed_pct,
                ts,
            ),
        )
        await self.conn.commit()

    async def list_blast_snapshots_for_job(self, job_key: str, limit: int = 20) -> list[dict[str, Any]]:
        async with self.conn.execute(
            """
            SELECT * FROM blast_snapshots
            WHERE job_key = ?
            ORDER BY recorded_at ASC
            LIMIT ?
            """,
            (job_key, limit),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def list_blast_snapshots_since(self, since_iso: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            """
            SELECT * FROM blast_snapshots
            WHERE recorded_at >= ?
            ORDER BY recorded_at ASC
            """,
            (since_iso,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    # --- Smart Escalation Directory ---

    async def list_escalation_routes(self) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM escalation_routes ORDER BY team_name ASC"
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def upsert_escalation_route(
        self,
        *,
        route_id: str,
        team_name: str,
        keywords: str,
        email: str = "",
        whatsapp_group: str = "",
        note_template: str = "",
    ) -> dict[str, Any]:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO escalation_routes (id, team_name, keywords, email, whatsapp_group, note_template, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                team_name = excluded.team_name,
                keywords = excluded.keywords,
                email = excluded.email,
                whatsapp_group = excluded.whatsapp_group,
                note_template = excluded.note_template,
                updated_at = excluded.updated_at
            """,
            (route_id, team_name.strip(), keywords.strip().lower(), email.strip(), whatsapp_group.strip(), note_template.strip(), now),
        )
        await self.conn.commit()
        async with self.conn.execute("SELECT * FROM escalation_routes WHERE id = ?", (route_id,)) as cur:
            row = await cur.fetchone()
            return dict(row) if row else {}

    async def delete_escalation_route(self, route_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM escalation_routes WHERE id = ?", (route_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    async def ensure_default_escalation_routes(self) -> None:
        existing = await self.list_escalation_routes()
        if existing:
            return
        defaults = [
            (
                "esc_infra",
                "Infra & Servers",
                "servicemonitor,critical,load balancer,gekpenya,bulksms,zanmareka,kannel",
                "noc@nalosolutions.com",
                "NOC Infra Ops",
                "Escalating critical server/infrastructure alert for urgent check:",
            ),
            (
                "esc_routes",
                "Telco & SMS Routes",
                "low submit,high submit,blast,smpp,pending delivery,firstbank,fidelity,gtbank,ecobank,calbank,route performance",
                "noc@nalosolutions.com",
                "SMS Routes & Telco",
                "Escalating SMS route / delivery anomaly for investigation:",
            ),
            (
                "esc_nalopay",
                "NaloPay Risk & Fraud",
                "nalopay,case opened,review,collection,high velocity,merchant",
                "noc@nalosolutions.com",
                "NaloPay Monitoring",
                "Flagging NaloPay monitoring review case for verification:",
            ),
            (
                "esc_ussd",
                "USSD & Account Support",
                "ussd,threshold,balance,extension,spam detection",
                "noc@nalosolutions.com",
                "Account Support",
                "Escalating USSD / account threshold alert:",
            ),
        ]
        for rid, name, kws, email, wg, tmpl in defaults:
            await self.upsert_escalation_route(
                route_id=rid,
                team_name=name,
                keywords=kws,
                email=email,
                whatsapp_group=wg,
                note_template=tmpl,
            )

    # --- Owed Replies & Commitment Radar ---

    async def upsert_commitment(
        self,
        *,
        commitment_id: str,
        message_id: str,
        thread_id: str,
        sender: str,
        subject: str,
        excerpt: str,
        kind: str,
        due_hint: str = "",
    ) -> dict[str, Any]:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO commitments (
                id, message_id, thread_id, sender, subject, excerpt, kind, due_hint, status, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'open', ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                excerpt = excluded.excerpt,
                due_hint = excluded.due_hint,
                updated_at = excluded.updated_at
            """,
            (commitment_id, message_id, thread_id, sender, subject, excerpt[:300], kind, due_hint[:80], now, now),
        )
        await self.conn.commit()
        async with self.conn.execute("SELECT * FROM commitments WHERE id = ?", (commitment_id,)) as cur:
            row = await cur.fetchone()
            return dict(row) if row else {}

    # --- Conversations: one row per email thread, as the user sees it ---

    _CONVERSATION_FIELDS = frozenset(
        "subject state needs_answer owner client via_group people last_name last_role last_text last_message_id last_at "
        "open_message_id waiting_since message_count title summary suggestion urgency is_vip done_message_id "
        "snoozed_until alerted_message_id".split()
    )

    async def save_conversation(self, thread_id: str, **fields: Any) -> None:
        """Creates the row or changes only the given fields."""
        unknown = set(fields) - self._CONVERSATION_FIELDS
        if unknown:
            raise ValueError(f"unknown conversation fields: {sorted(unknown)}")
        if isinstance(fields.get("people"), list):
            fields["people"] = json.dumps(fields["people"], ensure_ascii=False)
        fields["updated_at"] = utc_now_iso()
        cols = list(fields)
        await self.conn.execute(
            f"INSERT INTO conversations (thread_id, {', '.join(cols)}) VALUES (?{', ?' * len(cols)}) "
            f"ON CONFLICT(thread_id) DO UPDATE SET {', '.join(f'{c} = excluded.{c}' for c in cols)}",
            (thread_id, *fields.values()),
        )
        await self.conn.commit()

    @staticmethod
    def _conversation(row: Any) -> dict[str, Any]:
        item = dict(row)
        item["people"] = json.loads(item["people"] or "[]")
        item["needs_answer"] = bool(item["needs_answer"])
        item["is_vip"] = bool(item["is_vip"])
        return item

    async def get_conversation(self, thread_id: str) -> dict[str, Any] | None:
        async with self.conn.execute("SELECT * FROM conversations WHERE thread_id = ?", (thread_id,)) as cur:
            row = await cur.fetchone()
            return self._conversation(row) if row else None

    async def list_conversations(
        self, *, states: tuple[str, ...] = (), since: str = "", search: str = "", limit: int = 60
    ) -> list[dict[str, Any]]:
        where, params = ["1 = 1"], []
        if states:
            where.append(f"state IN ({', '.join('?' * len(states))})")
            params += states
        if since:
            where.append("last_at >= ?")
            params.append(since)
        for word in search.split()[:6]:
            where.append("(subject || ' ' || people || ' ' || summary || ' ' || last_text) LIKE ?")
            params.append(f"%{word}%")
        async with self.conn.execute(
            f"SELECT * FROM conversations WHERE {' AND '.join(where)} ORDER BY last_at DESC LIMIT ?", (*params, limit)
        ) as cur:
            return [self._conversation(r) for r in await cur.fetchall()]

    async def list_open_commitments(self, limit: int = 40) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM commitments WHERE status = 'open' ORDER BY created_at DESC LIMIT ?",
            (limit,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def resolve_commitment(self, commitment_id: str, *, status: str = "done") -> bool:
        cur = await self.conn.execute(
            "UPDATE commitments SET status = ?, updated_at = ? WHERE id = ?",
            (status, utc_now_iso(), commitment_id),
        )
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    # --- Live HTTP Endpoint Health Monitors ---

    async def list_monitored_endpoints(self) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM monitored_endpoints ORDER BY name ASC"
        ) as cur:
            rows = [dict(r) for r in await cur.fetchall()]
            for r in rows:
                tot = int(r.get("total_checks") or 0)
                ok = int(r.get("ok_checks") or 0)
                r["uptime_pct"] = round((ok / tot) * 100.0, 2) if tot > 0 else 100.0
                r["enabled"] = bool(r.get("enabled", 1))
            return rows

    async def upsert_monitored_endpoint(
        self,
        *,
        endpoint_id: str,
        name: str,
        url: str,
        method: str = "GET",
        expected_status: int = 200,
        enabled: bool = True,
    ) -> dict[str, Any]:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO monitored_endpoints (
                id, name, url, method, expected_status, enabled, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                url = excluded.url,
                method = excluded.method,
                expected_status = excluded.expected_status,
                enabled = excluded.enabled
            """,
            (endpoint_id, name.strip(), url.strip(), method.strip().upper(), expected_status, 1 if enabled else 0, now),
        )
        await self.conn.commit()
        async with self.conn.execute("SELECT * FROM monitored_endpoints WHERE id = ?", (endpoint_id,)) as cur:
            row = dict(await cur.fetchone())
            row["enabled"] = bool(row.get("enabled", 1))
            row["uptime_pct"] = 100.0
            return row

    async def record_endpoint_probe(
        self,
        endpoint_id: str,
        *,
        ok: bool,
        status_code: int,
        latency_ms: int,
        error: str = "",
    ) -> tuple[str, int]:
        """Persist probe result; returns (prev_status, new_consecutive_failures)."""
        async with self.conn.execute(
            "SELECT last_status, consecutive_failures FROM monitored_endpoints WHERE id = ?",
            (endpoint_id,),
        ) as cur:
            row = await cur.fetchone()
        prev_status = str(row["last_status"]) if row else "unknown"
        prev_fail = int(row["consecutive_failures"]) if row else 0
        new_fail = 0 if ok else (prev_fail + 1)
        new_status = "up" if ok else "down"

        await self.conn.execute(
            """
            UPDATE monitored_endpoints
            SET last_status = ?, last_code = ?, last_latency_ms = ?, last_error = ?,
                last_checked_at = ?, total_checks = total_checks + 1,
                ok_checks = ok_checks + ?, consecutive_failures = ?
            WHERE id = ?
            """,
            (
                new_status,
                status_code,
                latency_ms,
                error[:240],
                utc_now_iso(),
                1 if ok else 0,
                new_fail,
                endpoint_id,
            ),
        )
        await self.conn.commit()
        return prev_status, new_fail

    async def delete_monitored_endpoint(self, endpoint_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM monitored_endpoints WHERE id = ?", (endpoint_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    # --- Action Playbooks ('What Do I Do Next?') ---

    async def get_message_playbook(self, message_id: str) -> dict[str, Any] | None:
        async with self.conn.execute(
            "SELECT playbook_json, updated_at FROM message_playbooks WHERE message_id = ?",
            (message_id,),
        ) as cur:
            row = await cur.fetchone()
            if not row:
                return None
            try:
                data = json.loads(row["playbook_json"])
                data["updated_at"] = row["updated_at"]
                return data
            except json.JSONDecodeError:
                return None

    async def save_message_playbook(self, message_id: str, playbook: dict[str, Any]) -> None:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO message_playbooks (message_id, playbook_json, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(message_id) DO UPDATE SET
                playbook_json = excluded.playbook_json,
                updated_at = excluded.updated_at
            """,
            (message_id, json.dumps(playbook, default=str), now),
        )
        await self.conn.commit()

    # --- Autonomous Watch Missions ---

    async def create_watch_mission(self, mission: dict[str, Any]) -> dict[str, Any]:
        now = mission.get("created_at") or utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO watch_missions (
                id, title, natural_instruction, trigger_type, target_thread_id,
                target_sender, target_keyword, metric_entity, metric_op, metric_value,
                min_hits, hit_count, action_mode, escalation_to, expires_at,
                status, last_match_summary, last_message_id, created_at, triggered_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                mission["id"],
                mission["title"],
                mission["natural_instruction"],
                mission["trigger_type"],
                mission.get("target_thread_id", ""),
                mission.get("target_sender", ""),
                mission.get("target_keyword", ""),
                mission.get("metric_entity", ""),
                mission.get("metric_op", "<"),
                float(mission.get("metric_value") or 0.0),
                int(mission.get("min_hits") or 1),
                int(mission.get("hit_count") or 0),
                mission.get("action_mode", "alert_vip"),
                mission.get("escalation_to", ""),
                mission["expires_at"],
                mission.get("status", "active"),
                mission.get("last_match_summary", ""),
                mission.get("last_message_id", ""),
                now,
                mission.get("triggered_at", ""),
            ),
        )
        await self.conn.commit()
        return await self.get_watch_mission(mission["id"]) or mission

    async def get_watch_mission(self, mission_id: str) -> dict[str, Any] | None:
        async with self.conn.execute("SELECT * FROM watch_missions WHERE id = ?", (mission_id,)) as cur:
            row = await cur.fetchone()
            return dict(row) if row else None

    async def list_watch_missions(self, *, status: str | None = None, limit: int = 40) -> list[dict[str, Any]]:
        if status:
            sql = "SELECT * FROM watch_missions WHERE status = ? ORDER BY created_at DESC LIMIT ?"
            params: tuple[Any, ...] = (status, limit)
        else:
            sql = (
                "SELECT * FROM watch_missions "
                "ORDER BY CASE status WHEN 'active' THEN 0 WHEN 'triggered' THEN 1 ELSE 2 END, "
                "created_at DESC LIMIT ?"
            )
            params = (limit,)
        async with self.conn.execute(sql, params) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def record_mission_hit(
        self,
        mission_id: str,
        *,
        summary: str,
        message_id: str,
    ) -> tuple[int, int, bool]:
        """Increment hit_count; returns (new_hits, min_hits, triggered_now)."""
        m = await self.get_watch_mission(mission_id)
        if not m or m.get("status") != "active":
            return 0, 1, False
        new_hits = int(m.get("hit_count") or 0) + 1
        min_hits = max(1, int(m.get("min_hits") or 1))
        triggered = new_hits >= min_hits
        new_status = "triggered" if triggered else "active"
        trig_at = utc_now_iso() if triggered else ""
        await self.conn.execute(
            """
            UPDATE watch_missions
            SET hit_count = ?, status = ?, last_match_summary = ?, last_message_id = ?, triggered_at = ?
            WHERE id = ?
            """,
            (new_hits, new_status, summary[:280], message_id, trig_at, mission_id),
        )
        await self.conn.commit()
        return new_hits, min_hits, triggered

    async def cancel_watch_mission(self, mission_id: str) -> bool:
        cur = await self.conn.execute(
            "UPDATE watch_missions SET status = 'cancelled' WHERE id = ?", (mission_id,)
        )
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    async def expire_due_watch_missions(self) -> int:
        now = utc_now_iso()
        cur = await self.conn.execute(
            "UPDATE watch_missions SET status = 'expired' WHERE status = 'active' AND expires_at <= ?",
            (now,),
        )
        await self.conn.commit()
        return int(cur.rowcount or 0)

    # --- Maintenance Shield & Ops Events ---

    async def upsert_ops_event(self, ev: dict[str, Any]) -> dict[str, Any]:
        now = utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO ops_events (
                id, kind, title, entity, starts_at, ends_at, silence_alerts,
                source_message_id, sender, notes, status, reminded, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                entity = excluded.entity,
                starts_at = excluded.starts_at,
                ends_at = excluded.ends_at,
                silence_alerts = excluded.silence_alerts,
                notes = excluded.notes,
                status = excluded.status
            """,
            (
                ev["id"],
                ev.get("kind", "maintenance"),
                ev["title"],
                ev.get("entity", "General"),
                ev["starts_at"],
                ev["ends_at"],
                1 if ev.get("silence_alerts", True) else 0,
                ev.get("source_message_id", ""),
                ev.get("sender", ""),
                ev.get("notes", "")[:400],
                ev.get("status", "scheduled"),
                int(ev.get("reminded") or 0),
                now,
            ),
        )
        await self.conn.commit()
        async with self.conn.execute("SELECT * FROM ops_events WHERE id = ?", (ev["id"],)) as cur:
            row = dict(await cur.fetchone())
            row["silence_alerts"] = bool(row.get("silence_alerts"))
            row["reminded"] = bool(row.get("reminded"))
            return row

    async def list_ops_events(self, *, include_past: bool = False, limit: int = 30) -> list[dict[str, Any]]:
        if include_past:
            sql = "SELECT * FROM ops_events WHERE status != 'cancelled' ORDER BY starts_at ASC LIMIT ?"
            params: tuple[Any, ...] = (limit,)
        else:
            cutoff = (utc_now() - timedelta(hours=2)).isoformat(timespec="seconds")
            sql = (
                "SELECT * FROM ops_events "
                "WHERE status != 'cancelled' AND ends_at >= ? "
                "ORDER BY starts_at ASC LIMIT ?"
            )
            params = (cutoff, limit)
        async with self.conn.execute(sql, params) as cur:
            rows = [dict(r) for r in await cur.fetchall()]
            for r in rows:
                r["silence_alerts"] = bool(r.get("silence_alerts"))
                r["reminded"] = bool(r.get("reminded"))
            return rows

    async def mark_ops_event_reminded(self, event_id: str) -> None:
        await self.conn.execute("UPDATE ops_events SET reminded = 1 WHERE id = ?", (event_id,))
        await self.conn.commit()

    async def delete_ops_event(self, event_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM ops_events WHERE id = ?", (event_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    # --- Pre-Warmed Ghost Drafts ---

    async def get_ghost_drafts(self, message_id: str) -> dict[str, Any] | None:
        async with self.conn.execute(
            "SELECT drafts_json, created_at FROM ghost_drafts WHERE message_id = ?",
            (message_id,),
        ) as cur:
            row = await cur.fetchone()
            if not row:
                return None
            try:
                data = json.loads(row["drafts_json"])
                data["created_at"] = row["created_at"]
                return data
            except json.JSONDecodeError:
                return None

    async def save_ghost_drafts(self, message_id: str, drafts: dict[str, Any]) -> None:
        await self.conn.execute(
            """
            INSERT INTO ghost_drafts (message_id, drafts_json, created_at)
            VALUES (?, ?, ?)
            ON CONFLICT(message_id) DO UPDATE SET
                drafts_json = excluded.drafts_json,
                created_at = excluded.created_at
            """,
            (message_id, json.dumps(drafts, default=str), utc_now_iso()),
        )
        await self.conn.commit()

    # --- Attachment Analysis Cache ---

    async def get_attachment_analysis(self, cache_key: str) -> dict[str, Any] | None:
        async with self.conn.execute(
            "SELECT analysis_json, created_at FROM attachment_analyses WHERE cache_key = ?",
            (cache_key,),
        ) as cur:
            row = await cur.fetchone()
            if not row:
                return None
            try:
                data = json.loads(row["analysis_json"])
                data["cached_at"] = row["created_at"]
                return data
            except json.JSONDecodeError:
                return None

    async def save_attachment_analysis(
        self,
        *,
        cache_key: str,
        message_id: str,
        filename: str,
        mime_type: str,
        size_bytes: int,
        analysis: dict[str, Any],
    ) -> None:
        await self.conn.execute(
            """
            INSERT INTO attachment_analyses (cache_key, message_id, filename, mime_type, size_bytes, analysis_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(cache_key) DO UPDATE SET
                analysis_json = excluded.analysis_json,
                created_at = excluded.created_at
            """,
            (
                cache_key,
                message_id,
                filename,
                mime_type,
                size_bytes,
                json.dumps(analysis, default=str),
                utc_now_iso(),
            ),
        )
        await self.conn.commit()

    # --- v5.0 Jarvis Long-Term Memory Vault ---

    async def save_memory(self, mem: dict[str, Any]) -> dict[str, Any]:
        now = mem.get("updated_at") or utc_now_iso()
        await self.conn.execute(
            """
            INSERT INTO jarvis_memories (id, category, subject_key, content, source, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                category = excluded.category,
                subject_key = excluded.subject_key,
                content = excluded.content,
                updated_at = excluded.updated_at
            """,
            (
                mem["id"],
                mem.get("category", "fact"),
                mem.get("subject_key", ""),
                mem["content"],
                mem.get("source", "user"),
                mem.get("created_at") or now,
                now,
            ),
        )
        await self.conn.commit()
        return mem

    async def list_memories(self, *, category: str | None = None, limit: int = 80) -> list[dict[str, Any]]:
        if category:
            sql = "SELECT * FROM jarvis_memories WHERE category = ? ORDER BY updated_at DESC LIMIT ?"
            params: tuple[Any, ...] = (category, limit)
        else:
            sql = "SELECT * FROM jarvis_memories ORDER BY updated_at DESC LIMIT ?"
            params = (limit,)
        async with self.conn.execute(sql, params) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def delete_memory(self, memory_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM jarvis_memories WHERE id = ?", (memory_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    # --- v5.0 Tribal Knowledge Graph (Who Owns What) ---

    async def upsert_tribal_owner(self, rec: dict[str, Any]) -> None:
        await self.conn.execute(
            """
            INSERT INTO tribal_owners (
                id, topic_key, topic_label, owner_name, owner_email,
                mention_count, last_message_id, last_subject, sample_snippet, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                owner_name = excluded.owner_name,
                mention_count = excluded.mention_count,
                last_message_id = excluded.last_message_id,
                last_subject = excluded.last_subject,
                sample_snippet = excluded.sample_snippet,
                updated_at = excluded.updated_at
            """,
            (
                rec["id"],
                rec["topic_key"],
                rec["topic_label"],
                rec["owner_name"],
                rec["owner_email"],
                int(rec.get("mention_count") or 1),
                rec.get("last_message_id", ""),
                rec.get("last_subject", ""),
                rec.get("sample_snippet", ""),
                rec.get("updated_at") or utc_now_iso(),
            ),
        )
        await self.conn.commit()

    async def list_tribal_owners(self, *, topic_query: str = "", limit: int = 60) -> list[dict[str, Any]]:
        if topic_query.strip():
            like = f"%{topic_query.strip().lower()}%"
            sql = (
                "SELECT * FROM tribal_owners "
                "WHERE lower(topic_key) LIKE ? OR lower(topic_label) LIKE ? OR lower(owner_name) LIKE ? "
                "ORDER BY mention_count DESC, updated_at DESC LIMIT ?"
            )
            params: tuple[Any, ...] = (like, like, like, limit)
        else:
            sql = "SELECT * FROM tribal_owners ORDER BY mention_count DESC, updated_at DESC LIMIT ?"
            params = (limit,)
        async with self.conn.execute(sql, params) as cur:
            return [dict(r) for r in await cur.fetchall()]

    # --- v5.0 Personal Brain Dump & Timed Reminders ---

    async def create_personal_task(self, task: dict[str, Any]) -> dict[str, Any]:
        await self.conn.execute(
            """
            INSERT INTO personal_tasks (
                id, title, notes, priority, category, remind_at, reminded, status, created_at, completed_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                task["id"],
                task["title"],
                task.get("notes", ""),
                task.get("priority", "normal"),
                task.get("category", "personal"),
                task.get("remind_at", ""),
                int(task.get("reminded") or 0),
                task.get("status", "open"),
                task.get("created_at") or utc_now_iso(),
                task.get("completed_at", ""),
            ),
        )
        await self.conn.commit()
        return task

    async def list_personal_tasks(self, *, status: str | None = "open", limit: int = 50) -> list[dict[str, Any]]:
        if status:
            sql = (
                "SELECT * FROM personal_tasks WHERE status = ? "
                "ORDER BY CASE priority WHEN 'high' THEN 0 WHEN 'normal' THEN 1 ELSE 2 END, "
                "CASE WHEN remind_at = '' THEN 1 ELSE 0 END, remind_at ASC, created_at DESC LIMIT ?"
            )
            params: tuple[Any, ...] = (status, limit)
        else:
            sql = "SELECT * FROM personal_tasks ORDER BY created_at DESC LIMIT ?"
            params = (limit,)
        async with self.conn.execute(sql, params) as cur:
            rows = [dict(r) for r in await cur.fetchall()]
            for r in rows:
                r["reminded"] = bool(r.get("reminded"))
            return rows

    async def list_due_personal_tasks(self, now_iso: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            """
            SELECT * FROM personal_tasks
            WHERE status = 'open' AND reminded = 0 AND remind_at != '' AND remind_at <= ?
            ORDER BY remind_at ASC LIMIT 20
            """,
            (now_iso,),
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def mark_personal_task_reminded(self, task_id: str) -> None:
        await self.conn.execute("UPDATE personal_tasks SET reminded = 1 WHERE id = ?", (task_id,))
        await self.conn.commit()

    async def complete_personal_task(self, task_id: str, *, done: bool = True) -> bool:
        status = "done" if done else "open"
        comp = utc_now_iso() if done else ""
        cur = await self.conn.execute(
            "UPDATE personal_tasks SET status = ?, completed_at = ? WHERE id = ?",
            (status, comp, task_id),
        )
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    async def delete_personal_task(self, task_id: str) -> bool:
        cur = await self.conn.execute("DELETE FROM personal_tasks WHERE id = ?", (task_id,))
        await self.conn.commit()
        return (cur.rowcount or 0) > 0

    # --- Audit log ---

    async def list_recent_audit(self, limit: int = 50) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM audit_log ORDER BY id DESC LIMIT ?", (limit,)
        ) as cur:
            return [dict(r) for r in await cur.fetchall()]

    async def record_audit(
        self,
        event_type: str,
        message_id: str = "",
        thread_id: str = "",
        details: dict[str, Any] | None = None,
    ) -> None:
        await self.conn.execute(
            """
            INSERT INTO audit_log (created_at, event_type, message_id, thread_id, details_json)
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                utc_now_iso(),
                event_type,
                message_id,
                thread_id,
                json.dumps(details or {}, default=str),
            ),
        )
        await self.conn.commit()
