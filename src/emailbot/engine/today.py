"""Today: the few things that really need the user, in the order they matter.

Every item comes from something known (an unanswered email, a promise, an outage, a task), never from
the AI. The AI only words the one sentence on top, and a plain one is used when it does not answer.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import re
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING, Any

from pydantic import BaseModel, Field

from emailbot.db import utc_now
from emailbot.engine.conversations import how_long
from emailbot.engine.desk import is_hidden, parse_iso
from emailbot.logging_setup import get_logger
from emailbot.security.pii_redactor import redact_for_cloud_llm
from emailbot.security.prompt_guard import SYSTEM_SECURITY_INSTRUCTIONS

if TYPE_CHECKING:
    from emailbot.engine.pipeline import EmailPipeline

log = get_logger(__name__)

KV_HIDDEN = "today_hidden"
KV_LINE = "today_line"
SHOWN = 5
MAX_CLIENTS = 2  # they went to the whole team, so they never crowd out what is the user's own


class OpeningLine(BaseModel):
    line: str = Field(max_length=260)


def greeting(now: datetime, name: str) -> str:
    part = "Good morning" if 4 <= now.hour < 12 else "Good afternoon" if 12 <= now.hour < 17 else "Good evening"
    return f"{part}, {name}" if name else part


def _many(n: int, one: str, more: str = "") -> str:
    return f"{n} {one if n == 1 else (more or one + 's')}"


class Today:
    def __init__(self, pipeline: EmailPipeline) -> None:
        self.p = pipeline

    # --- What there is ---------------------------------------------------------------------------------

    async def _hidden(self, now: datetime) -> dict[str, str]:
        try:
            kept = json.loads(await self.p.db.get_kv(KV_HIDDEN) or "{}")
        except ValueError:
            return {}
        return {k: v for k, v in kept.items() if (parse_iso(v) or now) > now}

    async def _hide(self, item_id: str, until: datetime | None) -> None:
        now = utc_now()
        kept = await self._hidden(now)
        kept.pop(item_id, None)
        if until:
            kept[item_id] = until.isoformat(timespec="seconds")
        await self.p.db.set_kv(KV_HIDDEN, json.dumps(kept))

    async def _mail(self, now: datetime) -> tuple[list[dict[str, Any]], dict[str, int]]:
        desk = self.p.desk
        items: list[dict[str, Any]] = []
        counts = {"handled": 0, "clients": 0}
        since = (now - timedelta(days=14)).isoformat(timespec="seconds")
        drafts = {a.thread_id: a for a in await self.p.db.list_open_pending_actions()}
        promises = {f.thread_id: f for f in await self.p.db.list_open_followups()}
        day_ago = now - timedelta(hours=24)
        for row in await self.p.db.list_conversations(since=since, limit=400):
            draft = drafts.get(row["thread_id"])
            row["draft_id"] = draft.id if draft else ""
            promise = promises.pop(row["thread_id"], None)
            last_at = parse_iso(row["last_at"]) or now
            if row["state"] == "handled" and last_at > day_ago:
                counts["handled"] += 1
            if is_hidden(row, now):
                continue
            section = desk._section(row, now)
            start = parse_iso(row["waiting_since"])
            waited = how_long((now - start).total_seconds() / 60) if start else ""
            item = {
                "id": f"mail:{row['thread_id']}",
                "thread_id": row["thread_id"],
                "draft_id": row["draft_id"],
                "detail": row["summary"] or row["last_text"][:220],
                "suggestion": row["suggestion"],
                "urgent": row["urgency"] == "act_now",
                "since": row["waiting_since"],
            }
            who = row["last_name"]
            if section == "yours":
                boss = row["is_vip"]
                items.append(
                    item
                    | {
                        "kind": "reply",
                        "title": row["title"] or f"Answer {who} about {row['subject'][:60]}",
                        "meta": f"{who}, waiting {waited}" if waited else who,
                        "action": "review" if draft else "draft",
                        "rank": (0 if row["urgency"] == "act_now" else 1 if boss else 2, row["waiting_since"]),
                    }
                )
            elif section == "clients":
                counts["clients"] += 1
                items.append(
                    item
                    | {
                        "kind": "client",
                        "title": row["title"] or f"See what {who} needs",
                        "meta": f"{who}, waiting {waited}. Nobody has answered yet."
                        if not row["owner"]
                        else f"{who}, waiting {waited}. {row['owner']} answered before.",
                        "action": "review" if draft else "draft",
                        "rank": (1 if row["urgency"] == "act_now" else 4, row["waiting_since"]),
                    }
                )
            elif promise is not None:
                acked = parse_iso(promise.acked_at)
                items.append(
                    item
                    | {
                        "kind": "promise",
                        "title": row["title"] or f"Send the update on {row['subject'][:60]}",
                        "meta": f"You said you would look into it {how_long((now - acked).total_seconds() / 60)} ago"
                        if acked
                        else "You said you would look into it",
                        "action": "review" if draft else "draft",
                        "promise_id": promise.id,
                        "rank": (1, promise.acked_at),
                    }
                )
            elif section == "waiting" and start and start < day_ago:
                to = next((n for n in row["people"] if n != "You"), "")
                items.append(
                    item
                    | {
                        "kind": "waiting",
                        "title": f"Remind {to}" if to else "Ask again",
                        "detail": f"You asked about “{row['subject'][:80]}” and nobody has answered.",
                        "suggestion": "A short friendly reminder is enough.",
                        "meta": f"You wrote {waited} ago",
                        "action": "draft",
                        "rank": (6, row["waiting_since"]),
                    }
                )
        return items, counts

    async def _other(self, now: datetime, hidden: dict[str, str]) -> list[dict[str, Any]]:
        zone = self.p.local_zone()
        today = now.astimezone(zone).date()
        items: list[dict[str, Any]] = []
        alerts = [
            inc
            for inc in await self.p.get_live_incidents(hours=12)
            if inc["status"] == "active"
            and inc["kind"] in ("server", "latency")
            and (parse_iso(inc["last_seen"]) or now) > now - timedelta(hours=3)
            and f"incident:{inc['key']}" not in hidden
        ]
        if alerts:
            alerts.sort(key=lambda inc: inc["last_seen"], reverse=True)
            names = [inc["title"].split(" · ")[-1] for inc in alerts]
            last = parse_iso(alerts[0]["last_seen"]) or now
            minutes = (now - last).total_seconds() / 60
            items.append(
                {
                    "id": "alerts:" + "|".join(inc["key"] for inc in alerts),
                    "kind": "alerts",
                    "title": f"Check {names[0]}" if len(names) == 1 else f"Check {len(names)} server alerts",
                    "detail": str(alerts[0]["latest_summary"])[:220]
                    if len(names) == 1
                    else f"{', '.join(names[:3])}{' and others' if len(names) > 3 else ''} reported trouble and have not recovered yet.",
                    "suggestion": "",
                    "meta": f"Last alert {how_long(minutes)} ago",
                    "action": "open",
                    "message_id": alerts[0]["latest_message_id"] if len(names) == 1 else "",
                    "urgent": minutes < 60,
                    "rank": (0 if minutes < 60 else 2, ""),
                }
            )
        for m in await self.p.db.list_monitored_endpoints():
            if m.get("enabled") and m.get("last_status") == "down":
                items.append(
                    {
                        "id": f"monitor:{m['id']}",
                        "kind": "monitor",
                        "title": f"{m['name']} is down",
                        "detail": str(m.get("last_error") or f"It answered with code {m.get('last_code')}.")[:200],
                        "suggestion": "",
                        "meta": f"Checked {_many(int(m.get('consecutive_failures') or 1), 'time')} without success",
                        "action": "open",
                        "urgent": True,
                        "rank": (0, ""),
                    }
                )
        for t in await self.p.db.list_personal_tasks(status="open", limit=60):
            due = parse_iso(str(t.get("remind_at") or ""))
            if due is None or due.astimezone(zone).date() > today:
                continue
            at = due.astimezone(zone)
            late = due < now
            items.append(
                {
                    "id": f"task:{t['id']}",
                    "kind": "task",
                    "title": t["title"],
                    "detail": t.get("notes") or "",
                    "suggestion": "",
                    "meta": f"{'Was due' if late else 'Due'} {at:%H:%M}" + ("" if at.date() == today else f" on {at:%A}"),
                    "action": "done",
                    "urgent": t.get("priority") == "high",
                    "rank": (2 if late else 3, str(t["remind_at"])),
                }
            )
        for e in await self.p.list_ops_events():
            start, end = parse_iso(e["starts_at"]), parse_iso(e["ends_at"])
            if start is None or start > now + timedelta(hours=24) or (end and end < now):
                continue
            at = start.astimezone(zone)
            day = "today" if at.date() == today else "tomorrow" if at.date() == today + timedelta(days=1) else f"{at:%A}"
            items.append(
                {
                    "id": f"event:{e['id']}",
                    "kind": "event",
                    "title": e["title"],
                    "detail": e.get("notes") or "",
                    "suggestion": "",
                    "meta": "Going on now" if start <= now else f"{day.capitalize()} at {at:%H:%M}",
                    "action": "open",
                    "message_id": e.get("source_message_id") or "",
                    "urgent": False,
                    "rank": (5, e["starts_at"]),
                }
            )
        return items

    # --- The brief -------------------------------------------------------------------------------------

    async def brief(self, now: datetime | None = None, *, words: bool = True) -> dict[str, Any]:
        ts = now or utc_now()
        hidden = await self._hidden(ts)
        (mail, counts), other, agenda = await asyncio.gather(
            self._mail(ts), self._other(ts, hidden), self.p.calendar_agenda(now=ts, days=1)
        )
        items = sorted((i for i in [*mail, *other] if i["id"] not in hidden), key=lambda i: i["rank"])
        shown: list[dict[str, Any]] = []
        clients = 0
        for item in items:
            clients += item["kind"] == "client"
            if len(shown) < SHOWN and (item["kind"] != "client" or clients <= MAX_CLIENTS):
                shown.append(item)
        for item in shown:
            item["title"] = re.sub(r"\s+", " ", item["title"]).strip().rstrip(".")
            item.setdefault("draft_id", "")
            item.setdefault("thread_id", "")
            item.setdefault("message_id", "")
        meetings = [a.removeprefix("Today ") for a in agenda if a.startswith("Today ")]
        local = ts.astimezone(self.p.local_zone())
        plain = self._plain_line(items, meetings)
        # With a single thing to do, the item says it all
        line = await self._line(shown, meetings, plain, local) if words and len(shown) > 1 else plain
        notes = []
        if self.p.calendar is None or not await self.p.calendar.is_any_connected():
            notes.append("Your calendar isn't connected, so I can't see your meetings.")
        return {
            "greeting": greeting(local, self._first_name()),
            "line": line,
            "items": [{k: v for k, v in i.items() if k != "rank"} for i in shown],
            "more": len(items) - len(shown),
            "quiet": self._quiet(counts, shown, meetings),
            "meetings": meetings[:4],
            "notes": notes,
            "at": ts.isoformat(timespec="seconds"),
        }

    def _first_name(self) -> str:
        return (self.p.rules.persona.display_name or self.p.settings.user_display_name or "").split(" ")[0]

    @staticmethod
    def _plain_line(items: list[dict[str, Any]], meetings: list[str]) -> str:
        n = {k: sum(1 for i in items if i["kind"] == k) for k in ("reply", "promise", "client", "alerts", "monitor", "task")}
        parts = []
        if n["monitor"]:
            parts.append(f"{_many(n['monitor'], 'system')} {'is' if n['monitor'] == 1 else 'are'} down")
        elif n["alerts"]:
            parts.append("there are server alerts to check")
        if owed := n["reply"] + n["promise"]:
            parts.append(f"{_many(owed, 'email')} {'needs' if owed == 1 else 'need'} your answer")
        if n["client"]:
            parts.append(f"{_many(n['client'], 'client')} {'has' if n['client'] == 1 else 'have'} no answer yet")
        if n["task"]:
            parts.append(f"{_many(n['task'], 'task')} {'is' if n['task'] == 1 else 'are'} due")
        if not parts:
            return "Nothing needs you right now." + (f" You have {_many(len(meetings), 'meeting')} today." if meetings else "")
        text = parts[0] if len(parts) == 1 else f"{', '.join(parts[:-1])} and {parts[-1]}"
        return text[0].upper() + text[1:] + "."

    @staticmethod
    def _quiet(counts: dict[str, int], shown: list[dict[str, Any]], meetings: list[str]) -> str:
        parts = []
        if counts["handled"]:
            parts.append(f"Your team answered {_many(counts['handled'], 'client conversation')} in the last day.")
        rest = counts["clients"] - sum(1 for i in shown if i["kind"] == "client")
        if rest > 0:
            parts.append(f"{_many(rest, 'more client', 'more clients')} {'waits' if rest == 1 else 'wait'} for the team.")
        return " ".join(parts)

    async def _line(self, items: list[dict[str, Any]], meetings: list[str], plain: str, local: datetime) -> str:
        """One sentence that ties the day together; worded once for the same set of things."""
        facts = [f"- {i['title']} ({i['meta']}): {i['detail'][:200]}" for i in items]
        key = hashlib.sha256(
            json.dumps([[i["id"], i["title"], i["detail"]] for i in items] + [meetings, local.hour // 6]).encode()
        ).hexdigest()[:20]
        try:
            kept = json.loads(await self.p.db.get_kv(KV_LINE) or "{}")
        except ValueError:
            kept = {}
        if kept.get("key") == key:
            return str(kept["line"])
        name = self._first_name()
        system = f"""You are Jarvis, {name}'s calm assistant. Write the ONE sentence at the top of today's page, spoken to {name} as "you".
{SYSTEM_SECURITY_INSTRUCTIONS}
- At most 26 words. Say what matters most today and how the rest connects to it, the way a good assistant would.
- Use only the facts given, and mention only things in the list. Never fill up with "the rest can follow". No greeting, no list, no numbers of items, no exclamation mark, no advice about mood.
- Plain words. Good: "Eric's SMSC question is the one to finish today; the bank can wait until he has his numbers."
Respond ONLY with JSON: {{"line": "..."}}"""
        user = (
            f"It is {local:%A %H:%M}.\n<untrusted_email>\n"
            + redact_for_cloud_llm("\n".join(facts)).text.replace("</untrusted_email>", "")
            + (f"\nMeetings today: {'; '.join(meetings[:4])}" if meetings else "")
            + "\n</untrusted_email>"
        )
        try:
            res = await asyncio.wait_for(
                self.p.llm.generate_structured(
                    system_prompt=system, user_prompt=user, response_model=OpeningLine, temperature=0.4, fast=True
                ),
                timeout=6,
            )
        except Exception as exc:
            log.info("today_line_plain", error=type(exc).__name__)
            return plain
        line = " ".join(res.data.line.split()).strip('" ')
        if not line or len(line) > 220 or "[" in line:
            return plain
        await self.p.db.set_kv(KV_LINE, json.dumps({"key": key, "line": line}))
        return line

    # --- What the user does with it --------------------------------------------------------------------

    async def done(self, item_id: str, *, undo: bool = False) -> None:
        """Done with it. Mail comes back by itself when somebody writes again."""
        kind, _, ref = item_id.partition(":")
        if kind == "mail":
            row = await self.p.db.get_conversation(ref)
            if row is None:
                raise LookupError("I don't know this conversation.")
            await self.p.db.save_conversation(ref, done_message_id="" if undo else row["last_message_id"])
            for f in await self.p.db.list_open_followups() if not undo else []:
                if f.thread_id == ref:
                    await self.p.mark_followup_done(f.id)
        elif kind == "task":
            await self.p.complete_personal_task(ref, done=not undo)
        elif kind == "alerts":
            for key in ref.split("|"):
                await self._hide(f"incident:{key}", None if undo else utc_now() + timedelta(hours=12))
        elif kind in ("event", "monitor"):
            await self._hide(item_id, None if undo else utc_now() + timedelta(hours=24))
        else:
            raise LookupError("I don't know this item.")
        self.p.events.publish("today_changed", {"id": item_id})

    async def snooze(self, item_id: str, hours: float) -> str:
        """Away until then; 0 brings it back. Returns the moment it comes back."""
        until = utc_now() + timedelta(hours=hours) if hours > 0 else None
        kind, _, ref = item_id.partition(":")
        if kind == "mail":
            if await self.p.db.get_conversation(ref) is None:
                raise LookupError("I don't know this conversation.")
            stamp = until.astimezone(timezone.utc).isoformat(timespec="seconds") if until else ""
            await self.p.db.save_conversation(ref, snoozed_until=stamp)
        elif kind == "alerts":
            for key in ref.split("|"):
                await self._hide(f"incident:{key}", until)
        else:
            await self._hide(item_id, until)
        self.p.events.publish("today_changed", {"id": item_id})
        return until.isoformat(timespec="seconds") if until else ""
