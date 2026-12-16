"""Iron Man Jarvis Superpowers: Native Phone Device Actions, Live FX/Gold/Crypto, and Live Web Search.

All tools run with ZERO extra API keys and ZERO extra Python packages:
1. Device Action Router: Spotify playback, media keys, Google Maps navigation & nearby search,
   Ghana food ordering (Bolt Food / Glovo / Hubtel / Chowdeck / Uber Eats), alarms, timers,
   flashlight, WhatsApp pre-filled draft, phone dialer, and launching any installed Android app.
2. Live Market & FX Ticker: Real-time USD/GHS, GBP/GHS, EUR/GHS, currency conversion math,
   Gold (XAU/USD) spot price, and BTC/ETH/SOL crypto rates.
3. Live Web Search: DuckDuckGo + Wikipedia live lookup synthesized by the free LLM router.
"""

from __future__ import annotations

import html
import re
import xml.etree.ElementTree as ET
from typing import Any
from urllib.parse import quote_plus

import httpx
from bs4 import BeautifulSoup

from emailbot.llm.models import AgentChatResult
from emailbot.llm.router import FreeLLMRouter

# --- 1. Native Android Device Action Detection (0ms, 0 LLM tokens) ---

_FOOD_APPS: dict[str, str] = {
    "bolt food": "bolt_food",
    "boltfood": "bolt_food",
    "glovo": "glovo",
    "hubtel": "hubtel",
    "chowdeck": "chowdeck",
    "uber eats": "uber_eats",
    "ubereats": "uber_eats",
    "jumia food": "glovo",
}

_RIDE_APPS: dict[str, str] = {
    "bolt": "bolt",
    "uber": "uber",
    "yango": "yango",
}

_KNOWN_APP_ALIASES: dict[str, str] = {
    "spotify": "spotify",
    "maps": "google maps",
    "google maps": "google maps",
    "bolt food": "bolt food",
    "glovo": "glovo",
    "hubtel": "hubtel",
    "chowdeck": "chowdeck",
    "uber eats": "uber eats",
    "uber": "uber",
    "bolt": "bolt",
    "yango": "yango",
    "whatsapp": "whatsapp",
    "youtube": "youtube",
    "youtube music": "youtube music",
    "chrome": "chrome",
    "gmail": "gmail",
    "telegram": "telegram",
    "calendar": "calendar",
    "google calendar": "calendar",
    "camera": "camera",
    "settings": "settings",
    "instagram": "instagram",
    "tiktok": "tiktok",
    "twitter": "x",
    "x": "x",
    "clock": "clock",
    "calculator": "calculator",
    "notes": "notes",
    "slack": "slack",
    "teams": "teams",
    "zoom": "zoom",
}


def _strip_conversational_prefix(text: str) -> str:
    """Strip polite/voice lead-ins ('Hey Jarvis, can you please ...', 'I want to ...') so commands match naturally."""
    s = (text or "").strip()
    prefix_re = re.compile(
        r"^(?:(?:hey|ok|okay|yo)\s+)?(?:jarvis|karl\s+duet)[,:.!?\s]*"
        r"|^(?:please\s+|kindly\s+|just\s+|go\s+ahead\s+and\s+)"
        r"|^(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?)"
        r"|^(?:i\s+(?:want|would\s+like|need)\s+(?:you\s+)?to\s+)"
        r"|^(?:help\s+me\s+(?:to\s+)?)",
        re.IGNORECASE,
    )
    for _ in range(4):
        nxt = prefix_re.sub("", s).strip()
        if nxt == s or not nxt:
            break
        s = nxt
    return s


def _clean_tail(text: str) -> str:
    return re.sub(r"[\s.?!,;:]+$", "", (text or "").strip())


def _extract_sim_preference(text: str) -> tuple[str, str]:
    """Extract Dual-SIM carrier/slot preference (e.g. 'on MTN', 'using Telecel', 'on SIM 2') from a call command."""
    s = (text or "").strip()
    sim_re = re.compile(
        r"\b(?:on|using|via|with|from)\s+(?:my\s+)?"
        r"(mtn|telecel|vodafone|voda|airteltigo|airtel\s*tigo|at|tigo|airtel|glo|"
        r"sim\s*1|sim\s*one|first\s+sim|sim\s*2|sim\s*two|second\s+sim)"
        r"(?:\s+(?:sim|line|network|card|number))?\b",
        re.IGNORECASE,
    )
    m = sim_re.search(s)
    if not m:
        return s, ""
    raw_sim = re.sub(r"\s+", " ", (m.group(1) or "").strip().lower())
    sim_map = {
        "mtn": "mtn",
        "telecel": "telecel",
        "vodafone": "telecel",
        "voda": "telecel",
        "airteltigo": "airteltigo",
        "airtel tigo": "airteltigo",
        "at": "airteltigo",
        "tigo": "airteltigo",
        "airtel": "airteltigo",
        "glo": "glo",
        "sim 1": "sim1",
        "sim1": "sim1",
        "sim one": "sim1",
        "first sim": "sim1",
        "sim 2": "sim2",
        "sim2": "sim2",
        "sim two": "sim2",
        "second sim": "sim2",
    }
    norm_sim = sim_map.get(raw_sim, raw_sim)
    cleaned = (s[: m.start()] + " " + s[m.end() :]).strip()
    cleaned = re.sub(r"\s{2,}", " ", cleaned)
    return _clean_tail(cleaned), norm_sim


def lookup_memory_default_sim(memories: list[dict[str, Any]]) -> str:
    """Check Jarvis Memory Vault for a saved default calling SIM (e.g. 'my default SIM is MTN')."""
    for mem in memories:
        blob = f"{mem.get('subject_key', '')} {mem.get('content', '')}".lower()
        if any(kw in blob for kw in ("default sim", "primary sim", "calling sim", "calls on", "call on", "sim for calls")):
            for needle, tag in (
                ("mtn", "mtn"),
                ("telecel", "telecel"),
                ("vodafone", "telecel"),
                ("airteltigo", "airteltigo"),
                ("sim 1", "sim1"),
                ("sim1", "sim1"),
                ("sim 2", "sim2"),
                ("sim2", "sim2"),
            ):
                if needle in blob:
                    return tag
    return ""


def _parse_clock_time(hour_s: str, min_s: str | None, ampm: str | None) -> tuple[int, int] | None:
    try:
        hr = int(hour_s)
        mi = int(min_s) if min_s else 0
    except ValueError:
        return None
    if not (0 <= mi <= 59):
        return None
    if ampm:
        ap = ampm.lower().replace(".", "")
        if not (1 <= hr <= 12):
            return None
        if ap == "pm" and hr != 12:
            hr += 12
        elif ap == "am" and hr == 12:
            hr = 0
    elif not (0 <= hr <= 23):
        return None
    return hr, mi


def detect_device_action(
    text: str,
    *,
    food_app_hint: str = "auto",
    ride_app_hint: str = "auto",
) -> dict[str, Any] | None:
    """Detect direct device-control intents and return a full /api/chat response with `device_action`."""
    orig_raw = (text or "").strip()
    if not orig_raw or len(orig_raw) > 280:
        return None
    raw = _strip_conversational_prefix(orig_raw) or orig_raw
    low = raw.lower().strip()

    def _resp(answer: str, action: dict[str, Any], label: str = "") -> dict[str, Any]:
        return {
            "answer": answer,
            "suggested_action": "none",
            "suggested_action_label": label,
            "highlights": [label] if label else [],
            "device_action": action,
            "provider": "jarvis_device",
            "model": "android-intent",
            "latency_ms": 1,
        }

    # --- A. Flashlight / Torch ---
    m_flash = re.search(
        r"\b(?:turn|switch)\s+(on|off)\s+(?:my\s+|the\s+)?(?:flashlight|torch)\b"
        r"|\b(?:flashlight|torch)\s+(on|off)\b",
        low,
    )
    if m_flash:
        state = (m_flash.group(1) or m_flash.group(2) or "on") == "on"
        return _resp(
            "Flashlight turned on." if state else "Flashlight turned off.",
            {"type": "flashlight", "on": state},
            "Flashlight ON" if state else "Flashlight OFF",
        )

    # --- B. Media Transport & Volume Controls ---
    if re.search(r"\b(?:pause|stop)\s+(?:the\s+)?(?:music|spotify|song|track|playback|audio)\b", low) or low in {
        "pause music",
        "pause spotify",
        "stop music",
    }:
        return _resp("Pausing playback.", {"type": "media_control", "command": "pause"}, "Media: Pause")
    if re.search(r"\b(?:resume|unpause|continue)\s+(?:the\s+)?(?:music|spotify|song|track|playback)\b", low):
        return _resp("Resuming playback.", {"type": "media_control", "command": "play"}, "Media: Play")
    if re.search(r"\b(?:next|skip)\s+(?:this\s+)?(?:song|track|music)\b", low) or low in {"next song", "next track", "skip"}:
        return _resp("Skipping to the next track.", {"type": "media_control", "command": "next"}, "Media: Next")
    if re.search(r"\b(?:previous|last|go\s+back\s+a)\s+(?:song|track)\b", low) or low in {"previous song", "previous track"}:
        return _resp("Going back to the previous track.", {"type": "media_control", "command": "previous"}, "Media: Previous")
    if re.search(r"\b(?:turn\s+up|increase|raise|louder)\b.*\b(?:volume|sound)\b|\bvolume\s+up\b", low):
        return _resp("Turning volume up.", {"type": "media_control", "command": "volume_up"}, "Volume Up")
    if re.search(r"\b(?:turn\s+down|decrease|lower|quieter)\b.*\b(?:volume|sound)\b|\bvolume\s+down\b", low):
        return _resp("Turning volume down.", {"type": "media_control", "command": "volume_down"}, "Volume Down")
    if re.search(r"\b(?:mute|unmute)\s+(?:the\s+)?(?:volume|music|media|sound)\b", low):
        return _resp("Toggling media mute.", {"type": "media_control", "command": "mute"}, "Media Mute")

    # --- B2. YouTube Video Search & Play ---
    m_yt = re.search(
        r"^(?:play|watch|search\s+youtube\s+for|youtube\s+search|look\s+up)\s+(.+?)\s+(?:on|in)\s+youtube[.?!]*$"
        r"|^(?:search\s+youtube\s+for|youtube)\s+(.+?)[.?!]*$",
        raw,
        re.IGNORECASE,
    )
    if m_yt:
        yt_q = _clean_tail(m_yt.group(1) or m_yt.group(2) or "")
        if yt_q and len(yt_q) >= 2:
            return _resp(
                f"Opening YouTube for {yt_q}.",
                {"type": "youtube_search", "query": yt_q},
                f"YouTube: {yt_q}",
            )

    # --- C. Spotify / Play Music (handles "play Burna Boy", "can you play a song on Spotify", "listen to Afrobeats") ---
    # Guard against "play morning brief" / "play audio brief"
    if not re.search(r"\b(?:brief|briefing|summary|voicemail|recording)\b", low):
        m_spot = re.match(
            r"^(?:(?:spotify\s+)?(?:play(?:\s+me)?|put\s+on)|listen\s+to)\s+(.+?)(?:\s+(?:on|in|from)\s+spotify)?[.?!]*$",
            raw,
            re.IGNORECASE,
        )
        if m_spot:
            q = _clean_tail(m_spot.group(1))
            q = re.sub(r"\s+(?:on|in|from)\s+spotify$", "", q, flags=re.IGNORECASE).strip()
            q = re.sub(r"^(?:me\s+)?(?:some|a|an|the|any)\s+", "", q, flags=re.IGNORECASE).strip()
            q = re.sub(r"^(?:song|songs|track|tracks|music)\s+(?:by|from|called)\s+", "", q, flags=re.IGNORECASE).strip()
            if q.lower() in {"song", "songs", "track", "tracks", "good song", "nice song", "something", "good music"}:
                q = "music"
            if q and len(q) >= 2 and q.lower() not in {"it", "that", "this"}:
                if q.lower() == "spotify":
                    return _resp(
                        "Opening Spotify.",
                        {"type": "open_app", "app": "spotify"},
                        "Open Spotify",
                    )
                return _resp(
                    f"Playing {q} on Spotify.",
                    {"type": "spotify_play", "query": q},
                    f"Spotify: {q}",
                )

    # --- C2. Book a Ride (Bolt / Uber / Yango) ---
    # Checked BEFORE food ordering and phone calls so "book a ride to Tema on Bolt" / "call me an Uber to Airport" work!
    m_ride_to = re.search(
        r"\b(?:book|order|get|request|call|hail|take|schedule)\s+(?:me\s+)?(?:a\s+|an\s+)?"
        r"(?:(bolt|uber|yango)(?:\s+(?:ride|car|cab|taxi))?|(?:ride|cab|taxi|car))\s+to\s+(.+?)"
        r"(?:\s+(?:on|with|via|using)\s+(bolt|uber|yango))?[.?!]*$",
        raw,
        re.IGNORECASE,
    )
    if m_ride_to and "bolt food" not in low and "uber eats" not in low:
        dest = _clean_tail(m_ride_to.group(2) or "")
        dest = re.sub(r"\s+(?:on|with|via|using)\s+(?:bolt|uber|yango)$", "", dest, flags=re.IGNORECASE).strip()
        app_raw = (m_ride_to.group(1) or m_ride_to.group(3) or "").lower().strip()
        chosen_ride = _RIDE_APPS.get(app_raw, ride_app_hint or "auto")
        if dest and len(dest) >= 2:
            app_label = chosen_ride.title() if chosen_ride != "auto" else "your ride app"
            return _resp(
                f"Opening {app_label} to book a ride to {dest}. Confirm pickup and fare when ready.",
                {"type": "book_ride", "destination": dest, "app": chosen_ride},
                f"Ride to {dest}",
            )
    m_ride_bare = re.match(
        r"^(?:book|order|get|request|call|hail)\s+(?:me\s+)?(?:a\s+|an\s+)?(bolt|uber|yango)(?:\s+ride)?[.?!]*$",
        raw,
        re.IGNORECASE,
    )
    if m_ride_bare and "bolt food" not in low and "uber eats" not in low:
        chosen_ride = _RIDE_APPS.get(m_ride_bare.group(1).lower(), "bolt")
        return _resp(
            f"Opening {chosen_ride.title()} to book your ride.",
            {"type": "book_ride", "destination": "", "app": chosen_ride},
            f"Open {chosen_ride.title()}",
        )

    # --- D. Google Maps Directions / Turn-by-Turn Navigation ---
    m_nav = re.search(
        r"\b(?:show\s+(?:me\s+)?directions?\s+to|get\s+directions?\s+to|directions?\s+to|"
        r"navigate\s+to|take\s+me\s+to|route\s+(?:me\s+)?to|drive\s+to|walk\s+to|"
        r"how\s+do\s+i\s+get\s+to)\s+(.+)$",
        raw,
        re.IGNORECASE,
    )
    if m_nav:
        dest = _clean_tail(m_nav.group(1))
        mode = "walking" if re.search(r"\bwalk(?:ing)?\b", low) else (
            "transit" if re.search(r"\b(?:bus|trotro|transit|train)\b", low) else "driving"
        )
        dest = re.sub(r"\s+(?:on|in|using)\s+(?:google\s+)?maps$", "", dest, flags=re.IGNORECASE).strip()
        if dest and len(dest) >= 2:
            return _resp(
                f"Opening Google Maps directions to {dest}.",
                {"type": "maps_navigate", "destination": dest, "mode": mode},
                f"Maps: {dest}",
            )

    # --- E. Google Maps Nearby / Place Search ---
    m_near = re.search(
        r"\b(?:find|search\s+maps?\s+for|locate|show\s+me)\s+(?:the\s+)?(?:nearest\s+)?(.+?)\s+(?:near\s+me|nearby|around\s+here|around\s+me)\b"
        r"|\bwhere\s+is\s+the\s+nearest\s+(.+)$"
        r"|\bsearch\s+(?:google\s+)?maps\s+for\s+(.+)$",
        raw,
        re.IGNORECASE,
    )
    if m_near:
        place = _clean_tail(m_near.group(1) or m_near.group(2) or m_near.group(3) or "")
        if place and len(place) >= 2:
            return _resp(
                f"Searching Google Maps for {place}.",
                {"type": "maps_search", "query": f"{place} near me" if "near" in low or "nearest" in low else place},
                f"Maps Search: {place}",
            )

    # --- F. Food Ordering (Bolt Food / Glovo / Hubtel / Chowdeck / Uber Eats) ---
    m_food = re.search(
        r"\b(?:order|get\s+me|buy\s+me|craving)\s+(?:some\s+|a\s+)?(.+?)(?:\s+(?:from|on|via|with)\s+(bolt\s*food|glovo|hubtel|chowdeck|uber\s*eats|jumia\s*food))?[.?!]*$",
        raw,
        re.IGNORECASE,
    )
    if m_food and not re.search(r"\b(?:mail|email|ticket|report|alert|server|rule|reminder|alarm|timer)\b", low):
        dish = _clean_tail(m_food.group(1))
        app_raw = (m_food.group(2) or "").lower().strip()
        food_signals = (
            "food", "jollof", "waakye", "pizza", "burger", "chicken", "shawarma", "rice",
            "banku", "fufu", "kfc", "papaye", "pizzaman", "chickenman", "sushi", "noodles",
            "lunch", "dinner", "breakfast", "snack", "drinks", "eat", "meal", "kebab", "fries",
        )
        if app_raw or any(w in low for w in food_signals):
            chosen_app = _FOOD_APPS.get(app_raw, food_app_hint or "auto")
            clean_dish = re.sub(r"^(?:food|something\s+to\s+eat)$", "food", dish, flags=re.IGNORECASE).strip() or "food"
            app_label = chosen_app.replace("_", " ").title() if chosen_app != "auto" else "your food app"
            return _resp(
                f"Opening {app_label} to order {clean_dish}. Review your cart and confirm checkout when ready.",
                {"type": "order_food", "query": clean_dish, "app": chosen_app},
                f"Order: {clean_dish}",
            )

    # --- G. Set Alarm ---
    m_alarm = re.search(
        r"\b(?:set\s+(?:an?\s+)?alarm|wake\s+me\s+up)\s+(?:for|at)\s+(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?(?:\s+(?:called|labeled|for|named)\s+(.+))?$",
        raw,
        re.IGNORECASE,
    )
    if m_alarm:
        parsed_hm = _parse_clock_time(m_alarm.group(1), m_alarm.group(2), m_alarm.group(3))
        if parsed_hm:
            hr, mi = parsed_hm
            label = _clean_tail(m_alarm.group(4) or "Karl Duet Alarm")
            nice = f"{hr:02d}:{mi:02d}"
            return _resp(
                f"Setting your alarm for {nice} ({label}).",
                {"type": "set_alarm", "hour": hr, "minute": mi, "label": label},
                f"Alarm {nice}",
            )

    # --- H. Set Timer ---
    m_timer = re.search(
        r"\b(?:set|start)\s+(?:a\s+)?(\d+)\s*(second|sec|minute|min|hour|hr)s?\s+timer(?:\s+(?:for|called)\s+(.+))?$"
        r"|\btimer\s+(?:for\s+)?(\d+)\s*(second|sec|minute|min|hour|hr)s?(?:\s+(?:for|called)\s+(.+))?$",
        raw,
        re.IGNORECASE,
    )
    if m_timer:
        qty = int(m_timer.group(1) or m_timer.group(4))
        unit = (m_timer.group(2) or m_timer.group(5) or "min").lower()
        label = _clean_tail(m_timer.group(3) or m_timer.group(6) or "Karl Duet Timer")
        mult = 3600 if unit.startswith("h") else (60 if unit.startswith("m") else 1)
        secs = max(1, min(86400, qty * mult))
        return _resp(
            f"Starting a {qty} {unit} timer.",
            {"type": "set_timer", "seconds": secs, "label": label},
            f"Timer: {qty}{unit[0]}",
        )

    # --- I. Pre-filled WhatsApp Message (by Phone Number OR Contact Name) ---
    m_wa = re.search(
        r"\b(?:send\s+(?:a\s+)?whatsapp|whatsapp)\s+(?:message\s+)?(?:to\s+)?([+\d][\d\s-]{6,16}|[A-Za-z][A-Za-z0-9 .'-]{1,36}?)\s+(?:saying|that|:)\s*(.+)$",
        raw,
        re.IGNORECASE,
    )
    if m_wa:
        target = _clean_tail(m_wa.group(1))
        msg_body = _clean_tail(m_wa.group(2))
        if msg_body:
            if re.fullmatch(r"[+\d][\d\s-]{6,16}", target):
                digits = re.sub(r"[^\d]", "", target)
                if digits.startswith("0") and len(digits) == 10:
                    digits = "233" + digits[1:]
                if len(digits) >= 8:
                    return _resp(
                        f"Opening WhatsApp draft to +{digits}. Tap send when ready.",
                        {"type": "whatsapp_draft", "phone": digits, "contact": "", "text": msg_body},
                        "WhatsApp Draft",
                    )
            else:
                contact = re.sub(r"^(?:my\s+)", "", target, flags=re.IGNORECASE).strip()
                if contact and len(contact.split()) <= 4:
                    return _resp(
                        f"Opening WhatsApp draft to {contact}. Tap send when ready.",
                        {"type": "whatsapp_draft", "phone": "", "contact": contact, "text": msg_body},
                        f"WhatsApp {contact}",
                    )

    # --- I2. Pre-filled SMS / Text Message (by Phone Number OR Contact Name) ---
    m_sms = re.search(
        r"\b(?:send\s+(?:an?\s+)?(?:sms|text(?:\s+message)?)\s+to|text|sms)\s+([+\d][\d\s-]{6,16}|[A-Za-z][A-Za-z0-9 .'-]{1,36}?)\s+(?:saying|that|:)\s*(.+)$",
        raw,
        re.IGNORECASE,
    )
    if m_sms and "whatsapp" not in low:
        target = _clean_tail(m_sms.group(1))
        msg_body = _clean_tail(m_sms.group(2))
        if msg_body:
            if re.fullmatch(r"[+\d][\d\s-]{6,16}", target):
                clean_num = re.sub(r"[^\d+]", "", target)
                return _resp(
                    f"Opening SMS draft to {clean_num}. Tap send when ready.",
                    {"type": "sms_draft", "phone": clean_num, "contact": "", "text": msg_body},
                    "SMS Draft",
                )
            contact = re.sub(r"^(?:my\s+)", "", target, flags=re.IGNORECASE).strip()
            if contact and len(contact.split()) <= 4:
                return _resp(
                    f"Opening SMS draft to {contact}. Tap send when ready.",
                    {"type": "sms_draft", "phone": "", "contact": contact, "text": msg_body},
                    f"SMS {contact}",
                )

    # --- J. Place a Phone Call (by Number OR Contact Name, Dual-SIM & Hands-Free!) ---
    call_target = ""
    is_dial_only = False
    wants_speaker = bool(re.search(r"\b(?:on\s+)?speaker(?:phone)?\b", low))

    m_give_call = re.match(
        r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:(?:can|could|would)\s+you\s+)?(?:i\s+(?:want|need)\s+to\s+)?"
        r"give\s+(.+?)\s+a\s+(?:quick\s+)?(?:phone\s+)?call(.*)$",
        raw,
        re.IGNORECASE,
    )
    m_call = re.match(
        r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:(?:can|could|would)\s+you\s+)?(?:i\s+(?:want|need)\s+to\s+)?"
        r"(place\s+a\s+call\s+to|make\s+a\s+call\s+to|put\s+a\s+call\s+through\s+to|get\s+on\s+the\s+phone\s+with|"
        r"call\s+up|call|dial|phone|ring)\s+(.+?)[.?!]*$",
        raw,
        re.IGNORECASE,
    )
    sim_pref = ""
    if m_give_call:
        call_target = _clean_tail(m_give_call.group(1))
        tail = _clean_tail(m_give_call.group(2) or "")
        _, sim_pref = _extract_sim_preference(tail)
        if not sim_pref:
            call_target, sim_pref = _extract_sim_preference(call_target)
    elif m_call:
        verb = (m_call.group(1) or "").lower().strip()
        is_dial_only = verb == "dial"
        call_target = _clean_tail(m_call.group(2))
        call_target, sim_pref = _extract_sim_preference(call_target)

    if call_target:
        # Strip trailing polite/modifier phrases like "for me", "right now", "on speaker", "mobile"
        call_target = re.sub(
            r"\s+(?:on\s+speaker(?:phone)?|on\s+(?:his|her|their)\s+(?:mobile|cell|phone)|"
            r"(?:mobile|cell|phone)\s+number|mobile|cell|for\s+me|right\s+now|now|please|immediately|directly)+$",
            "",
            call_target,
            flags=re.IGNORECASE,
        ).strip()
        call_target = _clean_tail(call_target)
        # Re-check SIM preference in case "on speaker" was between contact and SIM
        if not sim_pref:
            call_target, sim_pref = _extract_sim_preference(call_target)
        sim_display_map = {
            "mtn": "MTN",
            "telecel": "Telecel",
            "airteltigo": "AT",
            "glo": "Glo",
            "sim1": "SIM 1",
            "sim2": "SIM 2",
        }
        sim_suffix = f" on {sim_display_map.get(sim_pref, sim_pref.upper())}" if sim_pref else ""

        # Case 1: Explicit phone number (e.g. "Place a call to 055 123 4567 on MTN")
        if re.fullmatch(r"[+\d][\d\s().-]{2,20}", call_target):
            num = re.sub(r"[^\d+]", "", call_target)
            if len(re.sub(r"[^\d]", "", num)) >= 3:
                return _resp(
                    f"Opening your dialer with {num}." if is_dial_only else f"Calling {num}{sim_suffix}.",
                    {
                        "type": "call_dial",
                        "number": num,
                        "contact": "",
                        "direct": not is_dial_only,
                        "speaker": wants_speaker,
                        "sim": sim_pref,
                    },
                    f"{'Dial' if is_dial_only else 'Call'} {num}{sim_suffix}",
                )

        # Case 2: Contact name (e.g. "Call mummy on MTN", "Place a call to Eric", "Ring my boss")
        target_low = call_target.lower()
        first_word = target_low.split()[0] if target_low else ""
        blocked_first = {
            "me", "it", "that", "this", "them", "out", "off", "back", "for", "in",
            "a", "an", "the", "my", "your", "our", "someone", "somebody",
        }
        # Allow "my boss", "my mummy", "my mom", "my dad", "my wife", "my brother", etc.
        stripped_my = re.sub(r"^my\s+", "", call_target, flags=re.IGNORECASE).strip()
        is_relationship = target_low.startswith("my ") and len(stripped_my.split()) <= 2 and stripped_my.lower() in {
            "boss", "manager", "lead", "mom", "mum", "mummy", "mommy", "mama", "mother",
            "dad", "daddy", "papa", "father", "wife", "wifey", "husband", "hubby",
            "bro", "brother", "sis", "sister", "girlfriend", "boyfriend", "partner",
            "babe", "baby", "aunty", "auntie", "uncle", "cousin", "grandma", "grandpa",
            "home", "office", "doctor", "pastor",
        }
        blocked_nouns = re.compile(
            r"\b(?:email|mail|inbox|alert|alerts|server|report|draft|brief|briefing|"
            r"webhook|endpoint|api|incident|ticket|function|method|meeting|standup|"
            r"taxi|uber|bolt|cab|ride|food|pizza|jollof|waakye|alarm|timer|spotify|music|maps)\b",
            re.IGNORECASE,
        )
        effective_contact = stripped_my if is_relationship else call_target
        if (
            effective_contact
            and len(effective_contact) <= 42
            and len(effective_contact.split()) <= 4
            and (is_relationship or first_word not in blocked_first)
            and not blocked_nouns.search(effective_contact)
            and re.fullmatch(r"[A-Za-z][A-Za-z0-9 .'-]{1,41}", effective_contact)
        ):
            return _resp(
                f"Placing a call to {effective_contact}{sim_suffix}." if not is_dial_only else f"Looking up {effective_contact} in your contacts.",
                {
                    "type": "call_dial",
                    "number": "",
                    "contact": effective_contact,
                    "direct": not is_dial_only,
                    "speaker": wants_speaker,
                    "sim": sim_pref,
                },
                f"Call {effective_contact}{sim_suffix}",
            )

    # --- K. Open Any Installed App ---
    m_open = re.match(r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:open|launch|start)\s+([A-Za-z0-9][A-Za-z0-9 _.-]{1,30})[.?!]*$", raw, re.IGNORECASE)
    if m_open:
        app_name = _clean_tail(m_open.group(1))
        app_low = app_name.lower()
        # Avoid hijacking internal Karl Duet screens or inbox queries
        if app_low not in {"war room", "war-room", "radar", "queue", "feed", "rules", "inbox", "brief", "morning brief", "swipe deck", "triage deck", "eod", "handover"}:
            normalized = _KNOWN_APP_ALIASES.get(app_low, app_name)
            return _resp(
                f"Opening {normalized}.",
                {"type": "open_app", "app": normalized},
                f"Open {normalized}",
            )

    return None


def lookup_memory_phone(memories: list[dict[str, Any]], contact_name: str) -> str:
    """Find a saved phone number for `contact_name` inside Jarvis's Memory Vault, if present."""
    needle = (contact_name or "").strip().lower()
    if not needle:
        return ""
    tokens = [t for t in re.findall(r"[a-z0-9]+", needle) if len(t) >= 2]
    if not tokens:
        return ""
    phone_re = re.compile(r"(\+?\d[\d\s().-]{7,17}\d)")
    for mem in memories:
        blob = f"{mem.get('subject_key', '')} {mem.get('content', '')}".lower()
        if all(tok in blob for tok in tokens):
            m = phone_re.search(str(mem.get("content") or ""))
            if m:
                clean = re.sub(r"[^\d+]", "", m.group(1))
                if len(re.sub(r"[^\d]", "", clean)) >= 8:
                    return clean
    return ""


# --- 1b. Zero-API-Key Spotify Playable URI Resolver (forces real playback via :play!) ---

# Verified official Spotify editorial playlists (each returns 50-100 active tracks).
_SPOTIFY_GENRE_PLAYLISTS: tuple[tuple[tuple[str, ...], str, str], ...] = (
    (("afrobeats", "afrobeat", "afropop", "ghana", "ghanaian", "highlife", "hiplife", "african heat"), "37i9dQZF1DWYkaDif7Ztbp", "African Heat"),
    (("hip hop", "hip-hop", "hiphop", "rap", "trap"), "37i9dQZF1DX0XUsuxWHRQd", "RapCaviar"),
    (("lofi", "lo-fi", "lo fi", "study", "focus", "coding", "deep work"), "37i9dQZF1DWWQRwui0ExPn", "lofi beats"),
    (("gospel", "worship", "praise", "christian"), "37i9dQZF1DXcb6CQIjdqKy", "Top Christian & Gospel"),
    (("workout", "gym", "exercise", "running", "cardio", "beast mode"), "37i9dQZF1DX76Wlfdnj7AP", "Beast Mode"),
    (("chill", "relax", "relaxing", "evening", "vibes", "calm"), "37i9dQZF1DX4WYpdgoIcn6", "Chill Hits"),
    (("jazz", "smooth jazz"), "37i9dQZF1DX0SM0LYsmbMT", "Jazz Vibes"),
    (("r&b", "rnb", "soul"), "37i9dQZF1DX4SBhb3fqCJd", "RNB X"),
    (("reggae", "dancehall"), "37i9dQZF1DXbSbnqxMTGx9", "Reggae Classics"),
    (("classical", "piano", "instrumental"), "37i9dQZF1DWWEJlAGA9gs0", "Classical Essentials"),
    (("sleep", "bedtime", "night"), "37i9dQZF1DWZd79rJ6a7lp", "Sleep"),
    (("blues",), "37i9dQZF1DXd9rSDyQguIk", "Blues Classics"),
    (("pop", "top hits", "hits", "music", "something good", "anything"), "37i9dQZF1DXcBWIGoYBM5M", "Today's Top Hits"),
)

_SPOTIFY_ARTIST_HINTS: dict[str, str] = {
    "amapiano": "1bNjWBFWsAAzZSR59lRdpR",  # Kabza De Small (verified live on Wikidata + Spotify Embed)
}


async def _wikidata_spotify_entity(client: httpx.AsyncClient, query: str) -> tuple[str, str, str] | None:
    """Resolve a song/album/artist query to ('track'|'album'|'artist', spotify_id, label) via Wikidata."""
    try:
        r = await client.get(
            "https://www.wikidata.org/w/api.php",
            params={
                "action": "wbsearchentities",
                "search": query,
                "language": "en",
                "limit": "5",
                "format": "json",
            },
        )
        if r.status_code != 200:
            return None
        qids = [x.get("id") for x in (r.json().get("search") or []) if x.get("id")]
        if not qids:
            return None
        r2 = await client.get(
            "https://www.wikidata.org/w/api.php",
            params={
                "action": "wbgetentities",
                "ids": "|".join(qids),
                "props": "claims|labels",
                "languages": "en",
                "format": "json",
            },
        )
        if r2.status_code != 200:
            return None
        entities = r2.json().get("entities") or {}
        for qid in qids:
            ent = entities.get(qid) or {}
            claims = ent.get("claims") or {}
            label = ((ent.get("labels") or {}).get("en") or {}).get("value") or query
            for prop, kind in (("P2207", "track"), ("P2205", "album"), ("P1902", "artist")):
                vals = claims.get(prop) or []
                if vals:
                    sid = (vals[0].get("mainsnak") or {}).get("datavalue", {}).get("value")
                    if isinstance(sid, str) and len(sid) >= 15:
                        return kind, sid, str(label)
    except Exception:
        return None
    return None


async def _spotify_embed_tracks(client: httpx.AsyncClient, kind: str, spotify_id: str) -> list[tuple[str, str]]:
    """Extract live (spotify:track:ID, title) items from Spotify's public embed page (0 API keys)."""
    try:
        r = await client.get(
            f"https://open.spotify.com/embed/{kind}/{spotify_id}",
            headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36"},
        )
        if r.status_code != 200:
            return []
        m = re.search(r'<script id="__NEXT_DATA__" type="application/json">(.+?)</script>', r.text)
        if not m:
            return []
        import json as _json

        nd = _json.loads(m.group(1))
        entity = (
            nd.get("props", {})
            .get("pageProps", {})
            .get("state", {})
            .get("data", {})
            .get("entity", {})
        )
        out: list[tuple[str, str]] = []
        for item in entity.get("trackList") or []:
            uri = str(item.get("uri") or "")
            title = str(item.get("title") or "")
            if uri.startswith("spotify:track:"):
                out.append((uri, title))
        return out
    except Exception:
        return []


async def resolve_spotify_playable_uri(query: str) -> tuple[str, str] | None:
    """Resolve a natural music request into a direct auto-playing `spotify:track:ID:play` or `spotify:playlist:ID:play` URI."""
    raw = (query or "").strip()
    if not raw:
        return None
    low = re.sub(
        r"\s+",
        " ",
        re.sub(r"\b(?:playlist|songs?|music|mix|tracks?|radio|beats?|vibes?)\b", "", raw.lower()),
    ).strip()
    low_full = raw.lower().strip()
    low_tokens = set(re.findall(r"[a-z0-9&]+", low))

    # 1. Instant verified genre/mood playlists (0ms, 100% reliable auto-play!)
    for keywords, pid, title in _SPOTIFY_GENRE_PLAYLISTS:
        if low in keywords or low_full in keywords:
            return f"spotify:playlist:{pid}:play", title
        if low_tokens and len(low_tokens) <= 3 and all(
            any(tok == kw or tok in kw.split() for kw in keywords) for tok in low_tokens
        ):
            return f"spotify:playlist:{pid}:play", title

    headers = {"User-Agent": "KarlDuetJarvis/5.0 (+https://github.com/Karlson19/Karl-Duet)"}
    async with httpx.AsyncClient(timeout=8.0, follow_redirects=True, headers=headers) as client:
        # Special case: Amapiano -> top Kabza De Small track via Spotify Embed
        if low == "amapiano" or low_full == "amapiano":
            tracks = await _spotify_embed_tracks(client, "artist", _SPOTIFY_ARTIST_HINTS["amapiano"])
            if tracks:
                return f"{tracks[0][0]}:play", f"{tracks[0][1]} (Amapiano)"

        # 2. Normalize fuzzy voice query via Apple iTunes Search API (gives clean artist + track name)
        artist_guess = ""
        track_guess = ""
        try:
            ri = await client.get(
                "https://itunes.apple.com/search",
                params={"term": raw, "entity": "song", "limit": "3"},
            )
            if ri.status_code == 200:
                results = ri.json().get("results") or []
                if results:
                    artist_guess = str(results[0].get("artistName") or "").strip()
                    track_guess = str(results[0].get("trackName") or "").strip()
        except Exception:
            pass

        # 3. Resolve Spotify entity via Wikidata (checks raw query first, then normalized artist)
        entity: tuple[str, str, str] | None = await _wikidata_spotify_entity(client, raw)
        if entity is None and artist_guess and artist_guess.lower() != raw.lower():
            entity = await _wikidata_spotify_entity(client, artist_guess)
        # Try first artist if iTunes returned "Artist1 & Artist2"
        if entity is None and artist_guess:
            primary_art = re.split(r"\s*(?:&|,|feat\.?|ft\.?|x)\s*", artist_guess, maxsplit=1, flags=re.IGNORECASE)[0].strip()
            if primary_art and primary_art.lower() != artist_guess.lower():
                entity = await _wikidata_spotify_entity(client, primary_art)

        # Polite single-shot MusicBrainz fallback if Wikidata didn't have the artist
        if entity is None:
            mb_target = artist_guess or raw
            try:
                rmb = await client.get(
                    "https://musicbrainz.org/ws/2/artist/",
                    params={"query": f'artist:"{mb_target}"', "fmt": "json", "limit": "1"},
                )
                if rmb.status_code == 200:
                    arts = rmb.json().get("artists") or []
                    if arts and arts[0].get("id"):
                        mbid = arts[0]["id"]
                        rrel = await client.get(
                            f"https://musicbrainz.org/ws/2/artist/{mbid}",
                            params={"inc": "url-rels", "fmt": "json"},
                        )
                        if rrel.status_code == 200:
                            for rel in rrel.json().get("relations") or []:
                                res_url = str((rel.get("url") or {}).get("resource") or "")
                                msp = re.search(r"open\.spotify\.com/artist/([A-Za-z0-9]{22})", res_url)
                                if msp:
                                    entity = ("artist", msp.group(1), str(arts[0].get("name") or mb_target))
                                    break
            except Exception:
                pass

        if entity is None:
            return None

        kind, sp_id, label = entity
        if kind == "track":
            return f"spotify:track:{sp_id}:play", label

        # 4. Extract playable track URI from Spotify's public embed page
        tracks = await _spotify_embed_tracks(client, kind, sp_id)
        if not tracks:
            return None

        q_low = raw.lower()
        tg_low = re.sub(r"\s*\([^)]*\)", "", track_guess).strip().lower()
        for uri, title in tracks:
            tl = re.sub(r"\s*\([^)]*\)", "", title).strip().lower()
            if not tl:
                continue
            if (tg_low and (tg_low in tl or tl in tg_low)) or (len(tl) >= 4 and tl in q_low):
                return f"{uri}:play", f"{title} by {label}"

        return f"{tracks[0][0]}:play", f"{tracks[0][1]} by {label}"


# --- 2. Live FX, Ghana Cedis (GHS), Gold (XAUUSD) & Crypto Market Ticker (0 API Keys) ---

_CURRENCY_ALIASES: dict[str, str] = {
    "dollar": "USD", "dollars": "USD", "usd": "USD", "$": "USD",
    "cedi": "GHS", "cedis": "GHS", "ghs": "GHS", "ghana cedi": "GHS", "ghana cedis": "GHS",
    "pound": "GBP", "pounds": "GBP", "gbp": "GBP", "sterling": "GBP", "£": "GBP",
    "euro": "EUR", "euros": "EUR", "eur": "EUR", "€": "EUR",
    "naira": "NGN", "ngn": "NGN",
    "cad": "CAD", "yen": "JPY", "jpy": "JPY",
}

_MARKET_QUERY_RE = re.compile(
    r"\b(?:exchange\s+rate|fx\s+rate|cedi|cedis|ghs|dollar\s+to\s+cedi|usd\s*(?:to|/)\s*ghs|"
    r"gbp\s*(?:to|/)\s*ghs|eur\s*(?:to|/)\s*ghs|eurusd|gbpusd|usdjpy|xauusd|"
    r"gold\s+price|price\s+of\s+gold|bitcoin|btc\s+price|ethereum|eth\s+price|solana|crypto\s+price|"
    r"convert\s+\d+|how\s+much\s+is\s+\$?\d+\s*(?:dollars?|usd|pounds?|gbp|euros?|eur|cedis?|ghs))\b",
    re.IGNORECASE,
)


def is_market_query(text: str) -> bool:
    return bool(_MARKET_QUERY_RE.search(text or ""))


async def answer_live_market(text: str) -> dict[str, Any]:
    """Fetch live FX (USD/GBP/EUR to GHS), Gold (XAU/USD), and Crypto rates with 0 API keys."""
    low = (text or "").lower()
    want_gold = any(w in low for w in ("gold", "xauusd", "xau"))
    want_crypto = any(w in low for w in ("bitcoin", "btc", "ethereum", "eth", "solana", "sol", "crypto"))

    highlights: list[str] = []
    parts: list[str] = []

    async with httpx.AsyncClient(timeout=10.0, headers={"User-Agent": "KarlDuetJarvis/5.0"}) as client:
        # A. Live Gold (XAU/USD)
        if want_gold:
            gold_px: float | None = None
            try:
                r = await client.get("https://api.gold-api.com/price/XAU")
                if r.status_code == 200:
                    gold_px = float(r.json().get("price") or 0) or None
            except Exception:
                pass
            if gold_px is None:
                try:
                    r2 = await client.get("https://data-asg.goldprice.org/dbXRates/USD")
                    if r2.status_code == 200:
                        items = r2.json().get("items") or []
                        if items:
                            gold_px = float(items[0].get("xauPrice") or 0) or None
                except Exception:
                    pass
            if gold_px:
                parts.append(f"Gold (XAU/USD) is currently trading around ${gold_px:,.2f} per ounce.")
                highlights.append(f"XAU/USD: ${gold_px:,.2f}")

        # B. Live Crypto (CoinGecko free endpoint)
        if want_crypto:
            try:
                rc = await client.get(
                    "https://api.coingecko.com/api/v3/simple/price",
                    params={"ids": "bitcoin,ethereum,solana", "vs_currencies": "usd", "include_24hr_change": "true"},
                )
                if rc.status_code == 200:
                    d = rc.json()
                    c_lines: list[str] = []
                    for cid, sym in (("bitcoin", "BTC"), ("ethereum", "ETH"), ("solana", "SOL")):
                        if cid in d and "usd" in d[cid]:
                            px = float(d[cid]["usd"])
                            chg = float(d[cid].get("usd_24h_change") or 0.0)
                            c_lines.append(f"{sym} ${px:,.2f} ({chg:+.1f}%)")
                            highlights.append(f"{sym}: ${px:,.2f} ({chg:+.1f}%)")
                    if c_lines:
                        parts.append("Crypto spot prices: " + ", ".join(c_lines) + ".")
            except Exception:
                pass

        # C. Live FX & Ghana Cedis (GHS) + conversion math
        if not want_gold and not want_crypto or any(w in low for w in ("cedi", "ghs", "dollar", "usd", "gbp", "eur", "pound", "euro", "convert", "fx", "exchange")):
            try:
                rfx = await client.get("https://open.er-api.com/v6/latest/USD")
                if rfx.status_code == 200:
                    rates = rfx.json().get("rates") or {}
                    usd_ghs = float(rates.get("GHS") or 0)
                    usd_gbp = float(rates.get("GBP") or 0)
                    usd_eur = float(rates.get("EUR") or 0)

                    # Check explicit conversion like "convert 150 USD to GHS", "$50 in cedis", or "how much is 200 dollars in cedis"
                    m_conv = re.search(
                        r"(\$)?\s*(\d+(?:\.\d+)?)\s*(dollars?|usd|pounds?|gbp|euros?|eur|cedis?|ghs|naira|ngn)?\s+(?:to|in|into)\s+(dollars?|usd|pounds?|gbp|euros?|eur|cedis?|ghs|naira|ngn)",
                        low,
                    )
                    if m_conv and rates and (m_conv.group(1) or m_conv.group(3)):
                        amt = float(m_conv.group(2))
                        c_from = _CURRENCY_ALIASES.get(m_conv.group(3) or m_conv.group(1) or "usd", "USD")
                        c_to = _CURRENCY_ALIASES.get(m_conv.group(4), "GHS")
                        r_from = float(rates.get(c_from) or 0)
                        r_to = float(rates.get(c_to) or 0)
                        if r_from > 0 and r_to > 0:
                            converted = amt * (r_to / r_from)
                            parts.append(f"{amt:,.2f} {c_from} is approximately {converted:,.2f} {c_to} at current mid-market rates.")
                            highlights.append(f"{amt:,.2f} {c_from} = {converted:,.2f} {c_to}")

                    if usd_ghs > 0:
                        gbp_ghs = usd_ghs / usd_gbp if usd_gbp else 0
                        eur_ghs = usd_ghs / usd_eur if usd_eur else 0
                        eur_usd = 1.0 / usd_eur if usd_eur else 0
                        gbp_usd = 1.0 / usd_gbp if usd_gbp else 0
                        if "eurusd" in low:
                            parts.append(f"EUR/USD is around {eur_usd:.4f}.")
                            highlights.append(f"EUR/USD: {eur_usd:.4f}")
                        elif "gbpusd" in low:
                            parts.append(f"GBP/USD is around {gbp_usd:.4f}.")
                            highlights.append(f"GBP/USD: {gbp_usd:.4f}")
                        else:
                            parts.append(
                                f"Live Ghana Cedis mid-market rates: 1 USD = {usd_ghs:.2f} GHS, "
                                f"1 GBP = {gbp_ghs:.2f} GHS, 1 EUR = {eur_ghs:.2f} GHS."
                            )
                            highlights.extend([
                                f"1 USD = {usd_ghs:.2f} GHS",
                                f"1 GBP = {gbp_ghs:.2f} GHS",
                                f"1 EUR = {eur_ghs:.2f} GHS",
                            ])
            except Exception:
                pass

    if not parts:
        return {
            "answer": "I couldn't reach the live FX/market feed right now. Please try again in a moment.",
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": [],
            "provider": "jarvis_market",
            "model": "fx-live",
            "latency_ms": 100,
        }

    return {
        "answer": " ".join(parts),
        "suggested_action": "none",
        "suggested_action_label": "",
        "highlights": highlights[:5],
        "provider": "jarvis_market",
        "model": "fx-gold-crypto",
        "latency_ms": 160,
    }


# --- 3. Live Web Search & Universal Knowledge (0 API Keys) ---

_WEB_SEARCH_RE = re.compile(
    r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:"
    r"search\s+(?:the\s+web|online|google|for)\s+|"
    r"google\s+|look\s+up\s+|find\s+out\s+|research\s+|"
    r"who\s+(?:is|was|won)\s+|what\s+is\s+(?:the\s+latest|a|an)\s+|"
    r"when\s+(?:is|was|did)\s+|tell\s+me\s+about\s+|how\s+(?:do|does|to)\s+"
    r")",
    re.IGNORECASE,
)

_WORK_CONTEXT_GUARD_RE = re.compile(
    r"\b(?:email|emails|mail|inbox|boss|manager|vip|noc|kannel|smsc|server|gateway|"
    r"blast|incident|alert|alerts|draft|reply|followup|follow-up|"
    r"calendar|meeting|meetings|schedule|reminder|reminders|task|tasks|memory|memories|shift|handover|"
    r"sla|triaged|unread|rule|rules)\b",
    re.IGNORECASE,
)


def is_web_search_query(text: str) -> bool:
    s = (text or "").strip()
    if not s:
        return False
    # Explicit "search the web / google / look up" always searches the web
    if re.match(r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:search\s+(?:the\s+web|online|google|for)|google|look\s+up)\s+", s, re.IGNORECASE):
        return True
    # General world knowledge questions (only when NOT about inbox/work/calendar/tasks!)
    if _WEB_SEARCH_RE.match(s) and not _WORK_CONTEXT_GUARD_RE.search(s):
        return True
    return False


def _strip_search_prefix(text: str) -> str:
    cleaned = re.sub(
        r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:search\s+(?:the\s+web|online|google)\s+for\s+|search\s+for\s+|search\s+|google\s+|look\s+up\s+|find\s+out\s+)",
        "",
        (text or "").strip(),
        flags=re.IGNORECASE,
    )
    return cleaned.strip(" ?.!").strip()


async def _fetch_web_snippets(query: str) -> list[tuple[str, str]]:
    """Fetch live web snippets using DuckDuckGo Instant Answer, Google News RSS, and Wikipedia (0 API keys)."""
    snippets: list[tuple[str, str]] = []
    q_enc = quote_plus(query)
    headers = {
        "User-Agent": "KarlDuetJarvis/5.0 (+https://github.com/Karlson19/Karl-Duet)",
        "Accept-Language": "en-US,en;q=0.9",
    }
    async with httpx.AsyncClient(timeout=10.0, follow_redirects=True, headers=headers) as client:
        # 1. DuckDuckGo Instant Answer JSON (fast direct answers & entities)
        try:
            r = await client.get(f"https://api.duckduckgo.com/?q={q_enc}&format=json&no_html=1&skip_disambig=1")
            if r.status_code == 200:
                d = r.json()
                abstract = (d.get("AbstractText") or "").strip()
                heading = (d.get("Heading") or query).strip()
                if abstract:
                    snippets.append((heading, abstract[:420]))
                for topic in (d.get("RelatedTopics") or [])[:3]:
                    if isinstance(topic, dict) and topic.get("Text"):
                        snippets.append((query, str(topic["Text"])[:260]))
        except Exception:
            pass

        # 2. Google News RSS live search (works reliably from cloud VPS IPs, real-time fresh results)
        if len(snippets) < 4:
            try:
                rn = await client.get(
                    f"https://news.google.com/rss/search?q={q_enc}&hl=en-US&gl=US&ceid=US:en"
                )
                if rn.status_code == 200 and "<item>" in rn.text:
                    root = ET.fromstring(rn.text)
                    for item in root.findall(".//item")[:5]:
                        title = html.unescape((item.findtext("title") or "").strip())
                        pub = (item.findtext("pubDate") or "").strip()[:16]
                        desc_raw = item.findtext("description") or ""
                        desc = BeautifulSoup(desc_raw, "html.parser").get_text(" ", strip=True)
                        if title:
                            body = f"{title} ({pub})" if pub else title
                            if desc and desc.lower() not in title.lower():
                                body = f"{body} - {desc[:180]}"
                            snippets.append((title[:100], body[:320]))
            except Exception:
                pass

        # 3. Wikipedia API (authoritative entity/concept/person facts)
        if len(snippets) < 5:
            try:
                rw = await client.get(
                    "https://en.wikipedia.org/w/api.php",
                    params={
                        "action": "query",
                        "list": "search",
                        "srsearch": query,
                        "format": "json",
                        "srlimit": "2",
                    },
                )
                if rw.status_code == 200:
                    hits = (rw.json().get("query") or {}).get("search") or []
                    for h in hits[:2]:
                        clean_s = BeautifulSoup(str(h.get("snippet") or ""), "html.parser").get_text(" ", strip=True)
                        if clean_s:
                            snippets.append((str(h.get("title") or query), clean_s[:320]))
            except Exception:
                pass

    return snippets[:6]


async def answer_web_search(*, llm: FreeLLMRouter, user_query: str) -> dict[str, Any]:
    """Run live web search and synthesize a concise spoken Jarvis answer."""
    query = _strip_search_prefix(user_query) or user_query.strip()
    snippets = await _fetch_web_snippets(query)
    if not snippets:
        # Fall back gracefully to general LLM knowledge if web search blocked/empty
        sys_p = (
            "You are Karl Duet (Jarvis), a crisp, intelligent personal assistant. "
            "Answer the user's question directly in 2-4 clear spoken-friendly sentences. "
            "Respond ONLY with valid JSON: {\"answer\": \"...\", \"suggested_action\": \"none\", \"suggested_action_label\": \"\", \"highlights\": []}"
        )
        try:
            res = await llm.generate_structured(
                system_prompt=sys_p,
                user_prompt=user_query,
                response_model=AgentChatResult,
                temperature=0.3,
            )
            return {
                "answer": res.data.answer,
                "suggested_action": "none",
                "suggested_action_label": "",
                "highlights": res.data.highlights[:4],
                "provider": f"{res.provider}:{res.model}",
                "model": res.model,
                "latency_ms": res.latency_ms,
            }
        except Exception:
            return {
                "answer": f"I couldn't pull live web results for '{query}' right now. Try again in a moment.",
                "suggested_action": "none",
                "suggested_action_label": "",
                "highlights": [],
                "provider": "jarvis_web",
                "model": "ddg",
                "latency_ms": 120,
            }

    context_lines = "\n".join(f"- [{t}] {s}" for t, s in snippets)
    sys_p = (
        "You are Karl Duet (Jarvis), answering a live web question clearly and concisely in 2-3 spoken-friendly sentences "
        "grounded in the live web snippets below. Do not mention 'snippets' or sound robotic. "
        "Respond ONLY with valid JSON: "
        '{"answer": "...", "suggested_action": "none", "suggested_action_label": "", "highlights": ["short bullet 1", "short bullet 2"]}'
    )
    user_p = f"Question: {user_query}\n\nLive Web Results:\n{context_lines}"
    try:
        res = await llm.generate_structured(
            system_prompt=sys_p,
            user_prompt=user_p,
            response_model=AgentChatResult,
            temperature=0.2,
        )
        return {
            "answer": res.data.answer,
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": res.data.highlights[:4] or [f"{t}: {s[:90]}" for t, s in snippets[:3]],
            "provider": f"jarvis_web+{res.provider}",
            "model": res.model,
            "latency_ms": res.latency_ms,
        }
    except Exception:
        top_title, top_snip = snippets[0]
        return {
            "answer": f"{top_title}: {top_snip}",
            "suggested_action": "none",
            "suggested_action_label": "",
            "highlights": [f"{t}: {s[:90]}" for t, s in snippets[:3]],
            "provider": "jarvis_web",
            "model": "ddg-direct",
            "latency_ms": 180,
        }
