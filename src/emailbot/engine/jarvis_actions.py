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


def _clean_tail(text: str) -> str:
    return re.sub(r"[\s.?!,;:]+$", "", (text or "").strip())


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


def detect_device_action(text: str, *, food_app_hint: str = "auto") -> dict[str, Any] | None:
    """Detect direct device-control intents and return a full /api/chat response with `device_action`."""
    raw = (text or "").strip()
    if not raw or len(raw) > 280:
        return None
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

    # --- C. Spotify / Play Music ---
    # Guard against "play morning brief" / "play audio brief"
    if not re.search(r"\b(?:brief|briefing|summary|voicemail|recording)\b", low):
        m_spot = re.match(
            r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:play|put\s+on)\s+(.+?)(?:\s+on\s+spotify)?[.?!]*$",
            raw,
            re.IGNORECASE,
        )
        if m_spot:
            q = _clean_tail(m_spot.group(1))
            q = re.sub(r"^(?:some|a|the)\s+", "", q, flags=re.IGNORECASE).strip()
            q = re.sub(r"\s+(?:on|in|from)\s+spotify$", "", q, flags=re.IGNORECASE).strip()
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

    # --- J. Place a Phone Call (by Number OR Contact Name, Hands-Free!) ---
    call_target = ""
    is_dial_only = False
    wants_speaker = bool(re.search(r"\b(?:on\s+)?speaker(?:phone)?\b", low))

    m_give_call = re.match(
        r"^(?:hey\s+jarvis[,]?\s*)?(?:please\s+)?(?:(?:can|could|would)\s+you\s+)?(?:i\s+(?:want|need)\s+to\s+)?"
        r"give\s+(.+?)\s+a\s+(?:quick\s+)?(?:phone\s+)?call(?:\s+(?:now|right\s+now|please|on\s+speaker(?:phone)?))?[.?!]*$",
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
    if m_give_call:
        call_target = _clean_tail(m_give_call.group(1))
    elif m_call:
        verb = (m_call.group(1) or "").lower().strip()
        is_dial_only = verb == "dial"
        call_target = _clean_tail(m_call.group(2))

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

        # Case 1: Explicit phone number (e.g. "Place a call to 055 123 4567" or "Call +233551234567")
        if re.fullmatch(r"[+\d][\d\s().-]{2,20}", call_target):
            num = re.sub(r"[^\d+]", "", call_target)
            if len(re.sub(r"[^\d]", "", num)) >= 3:
                return _resp(
                    f"Opening your dialer with {num}." if is_dial_only else f"Calling {num}.",
                    {
                        "type": "call_dial",
                        "number": num,
                        "contact": "",
                        "direct": not is_dial_only,
                        "speaker": wants_speaker,
                    },
                    f"{'Dial' if is_dial_only else 'Call'} {num}",
                )

        # Case 2: Contact name (e.g. "Place a call to Mom", "Call Eric Awudi", "Ring my boss")
        target_low = call_target.lower()
        first_word = target_low.split()[0] if target_low else ""
        blocked_first = {
            "me", "it", "that", "this", "them", "out", "off", "back", "for", "in",
            "a", "an", "the", "my", "your", "our", "someone", "somebody",
        }
        # Allow "my boss", "my mom", "my dad", "my wife", "my brother", "my sister", "my manager"
        stripped_my = re.sub(r"^my\s+", "", call_target, flags=re.IGNORECASE).strip()
        is_relationship = target_low.startswith("my ") and len(stripped_my.split()) <= 2 and stripped_my.lower() in {
            "boss", "manager", "lead", "mom", "mum", "mother", "dad", "father",
            "wife", "husband", "bro", "brother", "sis", "sister", "girlfriend",
            "boyfriend", "partner", "babe", "baby", "home", "office", "doctor", "pastor",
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
                f"Placing a call to {effective_contact}." if not is_dial_only else f"Looking up {effective_contact} in your contacts.",
                {
                    "type": "call_dial",
                    "number": "",
                    "contact": effective_contact,
                    "direct": not is_dial_only,
                    "speaker": wants_speaker,
                },
                f"Call {effective_contact}",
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
