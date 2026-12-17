"""Lightweight async pub/sub event bus powering real-time Flutter WebSocket updates."""

from __future__ import annotations

import asyncio
import time
from collections import deque
from datetime import datetime, timezone
from typing import Any

# What a phone that lost its connection can still be told when it is back
KEPT_EVENTS = 200
KEPT_SECONDS = 2 * 3600


class EventBus:
    """In-process broadcast bus with per-subscriber bounded queues."""

    def __init__(self, max_queue_size: int = 100) -> None:
        self._max_queue_size = max_queue_size
        self._subscribers: set[asyncio.Queue[dict[str, Any]]] = set()
        self._recent: deque[dict[str, Any]] = deque(maxlen=KEPT_EVENTS)
        self._last_id = 0

    @property
    def last_id(self) -> int:
        """Ids are clock time, so they keep counting up when the server restarts."""
        return self._last_id or int(time.time() * 1000)

    def subscribe(self) -> asyncio.Queue[dict[str, Any]]:
        q: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=self._max_queue_size)
        self._subscribers.add(q)
        return q

    def since(self, event_id: int) -> list[dict[str, Any]]:
        """What happened after that event, oldest first."""
        oldest = int((time.time() - KEPT_SECONDS) * 1000)
        return [e for e in self._recent if e["id"] > max(event_id, oldest)]

    def unsubscribe(self, q: asyncio.Queue[dict[str, Any]]) -> None:
        self._subscribers.discard(q)

    @property
    def subscriber_count(self) -> int:
        return len(self._subscribers)

    def publish(self, event_type: str, payload: dict[str, Any] | None = None) -> None:
        """Broadcast an event to all subscribers without blocking slow consumers."""
        self._last_id = max(self._last_id + 1, int(time.time() * 1000))
        envelope = {
            "id": self._last_id,
            "type": event_type,
            "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "data": payload or {},
        }
        self._recent.append(envelope)
        for q in list(self._subscribers):
            if q.full():
                try:
                    q.get_nowait()
                except asyncio.QueueEmpty:
                    pass
            try:
                q.put_nowait(envelope)
            except asyncio.QueueFull:
                pass
