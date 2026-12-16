"""True Personal Jarvis Live-World Tools (100% Free, Zero API Keys).

Handles real-time questions directly inside Duet Chat, Jarvis Voice Mode, Wake-Word Mode,
and 2-Way Telegram Jarvis:
  1. Exact live Ghana time & world clocks
  2. Live Accra / Ghana weather & rain probability (Open-Meteo live API)
  3. Live trending news in Ghana right now (Google News GH / Citi / Joy RSS)
  4. Smart personal day/week schedule planner (combining user input + tasks + NOC commitments)
"""

from __future__ import annotations

import html
import re
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from typing import Any
from urllib.parse import quote_plus
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

import httpx
from pydantic import BaseModel, Field

from emailbot.db import utc_now
from emailbot.llm.router import FreeLLMRouter

# Major Ghana cities -> (lat, lon, display_name)
GHANA_CITIES: dict[str, tuple[float, float, str]] = {
    "accra": (5.6037, -0.1870, "Accra"),
    "dansoman": (5.5560, -0.2640, "Dansoman, Accra"),
    "east legon": (5.6358, -0.1614, "East Legon, Accra"),
    "legon": (5.6506, -0.1870, "Legon, Accra"),
    "tema": (5.6698, -0.0166, "Tema"),
    "kasoa": (5.5345, -0.4168, "Kasoa"),
    "kumasi": (6.6885, -1.6244, "Kumasi"),
    "takoradi": (4.8986, -1.7554, "Takoradi"),
    "tamale": (9.4034, -0.8424, "Tamale"),
    "cape coast": (5.1315, -1.2795, "Cape Coast"),
    "ho": (6.6008, 0.4713, "Ho"),
    "sunyani": (7.3349, -2.3123, "Sunyani"),
    "koforidua": (6.0941, -0.2591, "Koforidua"),
}

WORLD_ZONES: dict[str, tuple[str, str]] = {
    "accra": ("Africa/Accra", "Accra (GMT)"),
    "ghana": ("Africa/Accra", "Accra, Ghana (GMT)"),
    "london": ("Europe/London", "London"),
    "uk": ("Europe/London", "London (UK)"),
    "new york": ("America/New_York", "New York"),
    "usa": ("America/New_York", "New York (EST)"),
    "dubai": ("Asia/Dubai", "Dubai"),
    "lagos": ("Africa/Lagos", "Lagos (WAT)"),
    "nigeria": ("Africa/Lagos", "Lagos, Nigeria"),
    "nairobi": ("Africa/Nairobi", "Nairobi (EAT)"),
    "johannesburg": ("Africa/Johannesburg", "Johannesburg"),
}

WMO_CODES: dict[int, str] = {
    0: "clear sky",
    1: "mainly clear",
    2: "partly cloudy",
    3: "overcast",
    45: "foggy",
    48: "misty",
    51: "light drizzle",
    53: "moderate drizzle",
    55: "heavy drizzle",
    61: "light rain",
    63: "moderate rain",
    65: "heavy rain",
    80: "light rain showers",
    81: "moderate rain showers",
    82: "heavy rain showers",
    95: "thunderstorm",
    96: "thunderstorm with heavy rain",
    99: "severe thunderstorm",
}


class ScheduleBlock(BaseModel):
    time: str
    title: str
    category: str = "work"  # work | personal | break


class PlannedScheduleResult(BaseModel):
    summary: str
    blocks: list[ScheduleBlock] = Field(default_factory=list)


# --- Intent Detectors ---

_WAKE_PREFIX_RE = re.compile(r"^(?:(?:hey|ok|okay|yo)\s+)?(?:jarvis|karl\s+duet)\b[\s,:.!?-]*")
_TIME_CORE = (
    r"(?:what(?:'?s|\s+is)\s+the\s+(?:current\s+|exact\s+|local\s+)?time"
    r"|what\s+time\s+(?:is\s+it|it\s+is)"
    r"|(?:can|could)\s+you\s+(?:tell\s+me|check)\s+(?:what\s+)?the\s+time(?:\s+is)?"
    r"|(?:tell|give)\s+me\s+the\s+time"
    r"|(?:do\s+you\s+)?(?:know|have|got)\s+(?:what\s+)?the\s+time(?:\s+is)?"
    r"|check\s+the\s+time|time\s+check|(?:the\s+)?current\s+time|(?:the\s+)?time\s+please|time\s+now"
    r"|what(?:'?s|\s+is)\s+(?:the\s+|today'?s\s+)?date|what\s+date\s+is\s+(?:it|today)"
    r"|what\s+day\s+is\s+(?:it|today)|what(?:'?s|\s+is)\s+the\s+day\s+today)"
)
_TIME_SUFFIX = r"(?:\s+(?:right\s+)?now|\s+today|\s+please|\s+in\s+[a-z][a-z .'-]{1,30})*"
# The question must END the sentence, so "what time is the meeting?" or "what time did Eric
# email?" still go to the LLM instead of getting the clock.
_TIME_QUERY_RE = re.compile(rf"(?:^|[,.!?;]\s*|\bjarvis\s+|\b(?:so|ok|okay|hey|um|uh|please)\s+){_TIME_CORE}{_TIME_SUFFIX}$")


def _normalize_spoken(text: str) -> str:
    low = (text or "").lower().replace("\u2019", "'").replace("\u2018", "'").strip()
    low = _WAKE_PREFIX_RE.sub("", low)
    low = re.sub(r"[\s?!.]+$", "", low)
    return re.sub(r"\s+", " ", low)


def is_time_query(text: str) -> bool:
    return bool(_TIME_QUERY_RE.search(_normalize_spoken(text)))


def is_weather_query(text: str) -> bool:
    low = (text or "").lower().strip()
    return bool(
        re.search(
            r"\b(rain|raining|rainy|umbrella|weather|forecast|temperature|hot\s+today|cloudy|storm\s+outside)\b",
            low,
        )
    ) and not any(noc in low for noc in ("outage storm", "alert storm", "blast", "smsc", "kannel"))


def is_news_query(text: str) -> bool:
    low = (text or "").lower().strip()
    return bool(
        re.search(
            r"\b(trending\s+news|latest\s+news|news\s+in\s+ghana|ghana\s+news|headlines|what(?:'s|\s+is)\s+trending|breaking\s+news)\b",
            low,
        )
    )


def is_schedule_plan_query(text: str) -> bool:
    low = (text or "").lower().strip()
    return bool(
        re.search(
            r"\b(plan\s+(?:my|this|a|the)\s+(?:day|schedule|week|shift|tomorrow|today)|build\s+(?:my|a)\s+schedule|organize\s+my\s+day)\b",
            low,
        )
    )


# --- 1. Live Exact Time & Date ---

def answer_live_time(query: str, *, default_tz: str = "Africa/Accra", now: datetime | None = None) -> dict[str, Any]:
    utc_dt = now or utc_now()
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=timezone.utc)
    low = query.lower()

    tz_name = default_tz
    place_label = "Accra (GMT)"
    for key, (zname, lbl) in WORLD_ZONES.items():
        if re.search(rf"\b{re.escape(key)}\b", low):  # whole words: 'uk' must not match 'kumasi'-style words
            tz_name = zname
            place_label = lbl
            break

    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        tz = timezone.utc

    local_dt = utc_dt.astimezone(tz)
    time_str = local_dt.strftime("%I:%M %p").lstrip("0")
    date_str = local_dt.strftime("%A, %B %d, %Y")
    answer = f"It's {time_str} in {place_label} — {date_str}."
    return {
        "answer": answer,
        "suggested_action": "none",
        "suggested_action_label": "",
        "highlights": [f"{time_str} · {place_label}", date_str],
        "provider": "jarvis_clock",
        "model": "local",
        "latency_ms": 1,
    }


# --- 2. Live Ghana Weather & Rain Forecast (Open-Meteo — 100% Free) ---

async def answer_live_weather(query: str) -> dict[str, Any]:
    low = (query or "").lower()
    lat, lon, city = GHANA_CITIES["accra"]
    for key, coords in GHANA_CITIES.items():
        if key in low:
            lat, lon, city = coords
            break

    url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={lat}&longitude={lon}"
        "&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,precipitation"
        "&hourly=precipitation_probability,precipitation"
        "&forecast_days=2&timezone=Africa%2FAccra"
    )
    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            resp = await client.get(url)
            resp.raise_for_status()
            data = resp.json()
    except Exception as exc:
        return {
            "answer": f"I couldn't reach Open-Meteo weather right now ({str(exc)[:80]}). Try again in a moment.",
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": [],
            "provider": "jarvis_weather",
            "model": "offline",
            "latency_ms": 50,
        }

    cur = data.get("current") or {}
    temp = cur.get("temperature_2m", 0)
    feels = cur.get("apparent_temperature", temp)
    hum = cur.get("relative_humidity_2m", 0)
    wind = cur.get("wind_speed_10m", 0)
    wcode = int(cur.get("weather_code") or 0)
    cond = WMO_CODES.get(wcode, "partly cloudy")
    cur_rain = float(cur.get("precipitation") or 0.0)

    hourly = data.get("hourly") or {}
    times = hourly.get("time") or []
    probs = hourly.get("precipitation_probability") or []

    # Check next 12 hours from current Accra hour
    now_accra = utc_now().astimezone(ZoneInfo("Africa/Accra"))
    now_prefix = now_accra.strftime("%Y-%m-%dT%H")
    start_idx = 0
    for idx, t in enumerate(times):
        if str(t).startswith(now_prefix):
            start_idx = idx
            break

    next_12 = list(zip(times[start_idx : start_idx + 12], probs[start_idx : start_idx + 12]))
    max_prob = max((int(p or 0) for _, p in next_12), default=0)
    rain_hours = [str(t)[11:16] for t, p in next_12 if int(p or 0) >= 45]

    if cur_rain > 0.1:
        rain_verdict = f"Yes, it is raining right now in {city} ({cur_rain:.1f}mm/h, up to {max_prob}% chance over the next 12 hours)."
    elif max_prob >= 50:
        hrs_str = ", ".join(rain_hours[:4])
        rain_verdict = f"Yes — {max_prob}% chance of rain in {city} (likely around {hrs_str}). Carry an umbrella."
    elif max_prob >= 25:
        rain_verdict = f"Slight chance of light showers in {city} ({max_prob}% max probability in the next 12 hours), mostly dry."
    else:
        rain_verdict = f"No rain expected in {city} over the next 12 hours (only {max_prob}% max chance)."

    answer = (
        f"{rain_verdict} Currently {temp:.0f}°C (feels like {feels:.0f}°C), {cond}, "
        f"humidity {hum}%, wind {wind:.0f} km/h."
    )
    return {
        "answer": answer,
        "suggested_action": "none",
        "suggested_action_label": "",
        "highlights": [
            f"{city}: {temp:.0f}°C · {cond}",
            f"Rain chance (12h max): {max_prob}%",
            f"Humidity {hum}% · Wind {wind:.0f} km/h",
        ],
        "provider": "jarvis_weather",
        "model": "open-meteo",
        "latency_ms": 120,
    }


# --- 3. Live Trending News in Ghana (Free Public RSS) ---

async def answer_ghana_news(query: str) -> dict[str, Any]:
    low = (query or "").lower()
    topic = ""
    for t in ("tech", "technology", "sports", "football", "business", "finance", "crypto", "forex", "politics"):
        if t in low:
            topic = t
            break

    feeds: list[str] = []
    if topic:
        q = quote_plus(f"Ghana {topic}")
        feeds.append(f"https://news.google.com/rss/search?q={q}&hl=en-GH&gl=GH&ceid=GH:en")
    feeds.extend(
        [
            "https://news.google.com/rss?hl=en-GH&gl=GH&ceid=GH:en",
            "https://citinewsroom.com/feed/",
            "https://www.myjoyonline.com/feed/",
        ]
    )

    headlines: list[tuple[str, str]] = []
    seen_titles: set[str] = set()
    async with httpx.AsyncClient(
        timeout=10.0,
        follow_redirects=True,
        headers={"User-Agent": "KarlDuetJarvis/5.0"},
    ) as client:
        for url in feeds:
            try:
                resp = await client.get(url)
                if resp.status_code >= 400:
                    continue
                root = ET.fromstring(resp.text)
                for item in root.findall(".//item")[:10]:
                    raw_title = html.unescape((item.findtext("title") or "").strip())
                    if not raw_title:
                        continue
                    # Google News appends " - Source Name"
                    source = (item.findtext("source") or "").strip()
                    clean_title = raw_title
                    if " - " in raw_title and not source:
                        parts = raw_title.rsplit(" - ", 1)
                        clean_title, source = parts[0].strip(), parts[1].strip()
                    elif source and raw_title.endswith(f" - {source}"):
                        clean_title = raw_title[: -(len(source) + 3)].strip()

                    key = clean_title.lower()[:45]
                    if key in seen_titles:
                        continue
                    seen_titles.add(key)
                    headlines.append((clean_title, source or "Ghana News"))
                    if len(headlines) >= 5:
                        break
                if len(headlines) >= 5:
                    break
            except Exception:
                continue

    if not headlines:
        return {
            "answer": "I couldn't fetch live Ghana news feeds right now — check internet connectivity on Oracle and retry.",
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": [],
            "provider": "jarvis_news",
            "model": "rss",
            "latency_ms": 100,
        }

    lbl = f"Ghana {topic.title()} News" if topic else "Trending News in Ghana right now"
    spoken_lines = [f"{i}. {title} ({src})." for i, (title, src) in enumerate(headlines, start=1)]
    answer = f"Here's the top {lbl}:\n" + "\n".join(spoken_lines)
    return {
        "answer": answer,
        "suggested_action": "none",
        "suggested_action_label": "",
        "highlights": [f"{t} — {s}" for t, s in headlines[:5]],
        "provider": "jarvis_news",
        "model": "ghana-rss",
        "latency_ms": 180,
    }


# --- 4. Smart Personal Schedule Planner ---

async def answer_schedule_planner(
    *,
    llm: FreeLLMRouter,
    user_request: str,
    open_tasks: list[dict[str, Any]],
    sla_items: list[dict[str, Any]],
    ops_events: list[dict[str, Any]],
    calendar_events: list[str] | None = None,
    tz_name: str = "Africa/Accra",
) -> dict[str, Any]:
    local_dt = utc_now().astimezone(ZoneInfo(tz_name))
    tasks_txt = "\n".join(f"- {t['title']} ({t.get('category', 'personal')})" for t in open_tasks[:8]) or "(none)"
    sla_txt = "\n".join(f"- Reply to {s['person']}: {s['subject'][:55]}" for s in sla_items[:4]) or "(none)"
    ops_txt = "\n".join(f"- [{e['kind']}] {e['title']}" for e in ops_events[:4]) or "(none)"
    cal_txt = "\n".join(f"- {c}" for c in (calendar_events or [])[:10]) or "(none)"

    sys_prompt = """You are Karl Duet (Jarvis), planning a realistic, sharp time-blocked daily schedule for an Application Support / NOC Engineer.
Combine their explicit request with their open tasks, boss SLA items, and maintenance windows.
Keep blocks practical (5-8 blocks total, clear HH:MM times, short crisp titles, include short breaks).

Respond ONLY with valid JSON:
{
  "summary": "1-sentence energetic overview of the plan",
  "blocks": [
    {"time": "07:00 - 07:30", "title": "07:00 NOC Morning Check-In & Boss Status", "category": "work"},
    {"time": "09:00 - 10:30", "title": "Deep Focus Block", "category": "work"}
  ]
}"""
    user_prompt = (
        f"Current local time: {local_dt.strftime('%A %d %b %Y, %H:%M %Z')}\n"
        f"Schedule request: {user_request}\n\n"
        f"Open Personal Tasks:\n{tasks_txt}\n\n"
        f"Open Boss/Client Replies:\n{sla_txt}\n\n"
        f"Calendar Meetings:\n{cal_txt}\n\n"
        f"Maintenance / Deadlines:\n{ops_txt}"
    )

    try:
        res = await llm.generate_structured(
            system_prompt=sys_prompt,
            user_prompt=user_prompt,
            response_model=PlannedScheduleResult,
            temperature=0.3,
            fast=True,
        )
        blocks = res.data.blocks[:8]
        lines = [f"• {b.time} — {b.title}" for b in blocks]
        return {
            "answer": f"{res.data.summary}\n\n" + "\n".join(lines),
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": lines[:5],
            "blocks": [b.model_dump() for b in blocks],
            "provider": f"{res.provider}:{res.model}",
            "model": res.model,
            "latency_ms": res.latency_ms,
        }
    except Exception:
        fallback_blocks = [
            {"time": "06:45 - 07:15", "title": "Pre-Shift NOC Check-In & Boss Update", "category": "work"},
            {"time": "08:00 - 10:00", "title": "Deep Investigation & Pending Tickets", "category": "work"},
            {"time": "12:30 - 13:30", "title": "Lunch & Recharge", "category": "break"},
            {"time": "14:00 - 16:30", "title": "Route Monitoring & Follow-Ups", "category": "work"},
            {"time": "17:30 - 18:00", "title": "End-of-Day Wrap-Up & Shift Handover", "category": "work"},
        ]
        lines = [f"• {b['time']} — {b['title']}" for b in fallback_blocks]
        return {
            "answer": "Here's a clean time-blocked plan for your day:\n\n" + "\n".join(lines),
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": lines,
            "blocks": fallback_blocks,
            "provider": "jarvis_planner",
            "model": "template",
            "latency_ms": 2,
        }
