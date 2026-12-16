"""Unit & integration tests for Iron Man Jarvis Superpowers:
Native Android Device Actions, Live FX/GHS/Gold/Crypto, and Live Web Search.
"""

from __future__ import annotations

from pathlib import Path

import httpx
import pytest
import respx

from emailbot.config import load_rules
from emailbot.db import Database
from emailbot.engine.jarvis_actions import (
    answer_live_market,
    answer_web_search,
    detect_device_action,
    is_market_query,
    is_web_search_query,
    resolve_spotify_playable_uri,
)
from emailbot.engine.pipeline import EmailPipeline
from emailbot.llm.router import FreeLLMRouter
from tests.test_pipeline import FakeApprovals, FakeMailProvider, _build_settings, _mock_llm_factory


class TestDeviceActionDetection:
    def test_spotify_and_guards(self) -> None:
        r1 = detect_device_action("Play Burna Boy on Spotify")
        assert r1 is not None
        assert r1["device_action"] == {"type": "spotify_play", "query": "Burna Boy"}

        r2 = detect_device_action("Put on some Afrobeats")
        assert r2 is not None
        assert r2["device_action"] == {"type": "spotify_play", "query": "Afrobeats"}

        r3 = detect_device_action("Play Spotify")
        assert r3 is not None
        assert r3["device_action"] == {"type": "open_app", "app": "spotify"}

        # Conversational voice lead-ins & generic "play a song on Spotify"
        r4 = detect_device_action("Hey Jarvis, can you play a song on Spotify?")
        assert r4 is not None
        assert r4["device_action"] == {"type": "spotify_play", "query": "music"}

        r5 = detect_device_action("I want to listen to Sarkodie")
        assert r5 is not None
        assert r5["device_action"] == {"type": "spotify_play", "query": "Sarkodie"}

        # YouTube video search takes priority over Spotify when YouTube is mentioned
        r_yt = detect_device_action("Play Burna Boy live concert on YouTube")
        assert r_yt is not None
        assert r_yt["device_action"] == {"type": "youtube_search", "query": "Burna Boy live concert"}

        # Must NOT hijack Karl Duet audio briefing commands
        assert detect_device_action("Play my morning briefing") is None
        assert detect_device_action("Play audio brief") is None

    def test_ride_hailing_bolt_uber_yango_and_sms(self) -> None:
        r_bolt = detect_device_action("Book a ride to Tema on Bolt")
        assert r_bolt is not None
        assert r_bolt["device_action"] == {"type": "book_ride", "destination": "Tema", "app": "bolt"}

        r_uber = detect_device_action("Can you call me an Uber to Kotoka Airport?")
        assert r_uber is not None
        assert r_uber["device_action"] == {
            "type": "book_ride",
            "destination": "Kotoka Airport",
            "app": "uber",
        }

        r_yango = detect_device_action("Order a Yango to East Legon")
        assert r_yango is not None
        assert r_yango["device_action"] == {"type": "book_ride", "destination": "East Legon", "app": "yango"}

        r_auto = detect_device_action("Book a ride to Accra Mall", ride_app_hint="bolt")
        assert r_auto is not None
        assert r_auto["device_action"] == {"type": "book_ride", "destination": "Accra Mall", "app": "bolt"}

        r_sms = detect_device_action("Text Mummy saying I am at the gate")
        assert r_sms is not None
        assert r_sms["device_action"] == {
            "type": "sms_draft",
            "phone": "",
            "contact": "Mummy",
            "text": "I am at the gate",
        }

    def test_media_controls(self) -> None:
        assert detect_device_action("Pause the music")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "pause",
        }
        assert detect_device_action("Resume Spotify")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "play",
        }
        assert detect_device_action("Next song")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "next",
        }
        assert detect_device_action("Previous track")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "previous",
        }
        assert detect_device_action("Turn up the volume")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "volume_up",
        }
        assert detect_device_action("Turn down the sound")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "volume_down",
        }
        assert detect_device_action("Mute media")["device_action"] == {  # type: ignore[index]
            "type": "media_control",
            "command": "mute",
        }

    def test_maps_navigation_and_nearby_search(self) -> None:
        r_drive = detect_device_action("Show me directions to East Legon")
        assert r_drive is not None
        assert r_drive["device_action"] == {
            "type": "maps_navigate",
            "destination": "East Legon",
            "mode": "driving",
        }

        r_walk = detect_device_action("Walk to Kotoka Airport")
        assert r_walk is not None
        assert r_walk["device_action"]["mode"] == "walking"
        assert r_walk["device_action"]["destination"] == "Kotoka Airport"

        r_near = detect_device_action("Find the nearest pharmacy near me")
        assert r_near is not None
        assert r_near["device_action"]["type"] == "maps_search"
        assert "pharmacy" in r_near["device_action"]["query"].lower()

    def test_food_ordering_and_guards(self) -> None:
        r_bolt = detect_device_action("Order chicken jollof on Bolt Food")
        assert r_bolt is not None
        assert r_bolt["device_action"] == {
            "type": "order_food",
            "query": "chicken jollof",
            "app": "bolt_food",
        }

        r_hint = detect_device_action("Order waakye", food_app_hint="glovo")
        assert r_hint is not None
        assert r_hint["device_action"] == {
            "type": "order_food",
            "query": "waakye",
            "app": "glovo",
        }

        # Must NOT hijack work/email commands containing "order"
        assert detect_device_action("Order my email alerts by time") is None

    def test_alarm_timer_flashlight_whatsapp_dial_open_app(self) -> None:
        r_alarm = detect_device_action("Set an alarm for 6:30 am called Morning Standup")
        assert r_alarm is not None
        assert r_alarm["device_action"] == {
            "type": "set_alarm",
            "hour": 6,
            "minute": 30,
            "label": "Morning Standup",
        }

        r_pm = detect_device_action("Wake me up at 7pm")
        assert r_pm is not None
        assert r_pm["device_action"]["hour"] == 19
        assert r_pm["device_action"]["minute"] == 0

        r_timer = detect_device_action("Start a 15 minute timer for coffee")
        assert r_timer is not None
        assert r_timer["device_action"] == {
            "type": "set_timer",
            "seconds": 900,
            "label": "coffee",
        }

        r_timer2 = detect_device_action("Set a timer for 45 seconds")
        assert r_timer2 is not None
        assert r_timer2["device_action"]["seconds"] == 45

        assert detect_device_action("Turn on my flashlight")["device_action"] == {  # type: ignore[index]
            "type": "flashlight",
            "on": True,
        }
        assert detect_device_action("Torch off")["device_action"] == {  # type: ignore[index]
            "type": "flashlight",
            "on": False,
        }

        r_wa = detect_device_action("Send a WhatsApp to 0551234567 saying I am on my way")
        assert r_wa is not None
        assert r_wa["device_action"] == {
            "type": "whatsapp_draft",
            "phone": "233551234567",
            "contact": "",
            "text": "I am on my way",
        }

        r_wa_name = detect_device_action("WhatsApp Mom saying I just arrived")
        assert r_wa_name is not None
        assert r_wa_name["device_action"] == {
            "type": "whatsapp_draft",
            "phone": "",
            "contact": "Mom",
            "text": "I just arrived",
        }

        r_dial = detect_device_action("Call +233 55 123 4567")
        assert r_dial is not None
        assert r_dial["device_action"] == {
            "type": "call_dial",
            "number": "+233551234567",
            "contact": "",
            "direct": True,
            "speaker": False,
            "sim": "",
        }

        r_dial_only = detect_device_action("Dial 055 123 4567")
        assert r_dial_only is not None
        assert r_dial_only["device_action"]["direct"] is False
        assert r_dial_only["device_action"]["number"] == "0551234567"

        r_place_name = detect_device_action("Place a call to Mom right now")
        assert r_place_name is not None
        assert r_place_name["device_action"] == {
            "type": "call_dial",
            "number": "",
            "contact": "Mom",
            "direct": True,
            "speaker": False,
            "sim": "",
        }

        r_give = detect_device_action("Can you give Kwame Mensah a call on speaker?")
        assert r_give is not None
        assert r_give["device_action"] == {
            "type": "call_dial",
            "number": "",
            "contact": "Kwame Mensah",
            "direct": True,
            "speaker": True,
            "sim": "",
        }

        r_mtn = detect_device_action("Call mummy on MTN")
        assert r_mtn is not None
        assert r_mtn["device_action"] == {
            "type": "call_dial",
            "number": "",
            "contact": "mummy",
            "direct": True,
            "speaker": False,
            "sim": "mtn",
        }

        r_telecel = detect_device_action("Place a call to Eric using Vodafone on speaker")
        assert r_telecel is not None
        assert r_telecel["device_action"] == {
            "type": "call_dial",
            "number": "",
            "contact": "Eric",
            "direct": True,
            "speaker": True,
            "sim": "telecel",
        }

        r_sim2 = detect_device_action("Call 055 123 4567 on SIM 2")
        assert r_sim2 is not None
        assert r_sim2["device_action"]["number"] == "0551234567"
        assert r_sim2["device_action"]["sim"] == "sim2"

        r_boss = detect_device_action("Ring my boss please")
        assert r_boss is not None
        assert r_boss["device_action"]["contact"] == "boss"
        assert r_boss["device_action"]["direct"] is True

        r_mummy = detect_device_action("Call my mummy")
        assert r_mummy is not None
        assert r_mummy["device_action"]["contact"] == "mummy"
        assert r_mummy["device_action"]["direct"] is True

        # Negative guards: never hijack non-call phrases or work/NOC requests
        assert detect_device_action("Call off the meeting") is None
        assert detect_device_action("Call the API endpoint") is None
        assert detect_device_action("Did my manager call about the server alert?") is None
        # "Call me an Uber" now smartly routes to ride-hailing (book_ride), NOT phone call!
        r_uber_bare = detect_device_action("Call me an Uber")
        assert r_uber_bare is not None and r_uber_bare["device_action"]["type"] == "book_ride"

        r_app = detect_device_action("Open Uber")
        assert r_app is not None
        assert r_app["device_action"] == {"type": "open_app", "app": "uber"}

        # Must NOT hijack Karl Duet internal tabs
        assert detect_device_action("Open war room") is None
        assert detect_device_action("Open inbox") is None


class TestLiveMarketAndWebSearch:
    @pytest.mark.asyncio
    @respx.mock
    async def test_live_fx_ghs_and_conversion(self) -> None:
        assert is_market_query("What is the USD to GHS exchange rate right now?")
        assert is_market_query("Convert $100 to cedis")
        assert not is_market_query("Did my manager email me today?")

        respx.get("https://open.er-api.com/v6/latest/USD").mock(
            return_value=httpx.Response(
                200,
                json={"rates": {"USD": 1.0, "GHS": 15.5, "GBP": 0.78, "EUR": 0.92}},
            )
        )
        res = await answer_live_market("Convert $100 to cedis")
        assert res["provider"] == "jarvis_market"
        assert "1,550.00 GHS" in res["answer"]
        assert "1 USD = 15.50 GHS" in res["answer"]

    @pytest.mark.asyncio
    @respx.mock
    async def test_live_gold_and_crypto(self) -> None:
        assert is_market_query("What is the gold price right now?")
        assert is_market_query("Check Bitcoin price")

        respx.get("https://api.gold-api.com/price/XAU").mock(
            return_value=httpx.Response(200, json={"price": 2742.50})
        )
        respx.get("https://api.coingecko.com/api/v3/simple/price").mock(
            return_value=httpx.Response(
                200,
                json={
                    "bitcoin": {"usd": 98500.0, "usd_24h_change": 2.4},
                    "ethereum": {"usd": 3600.0, "usd_24h_change": -0.8},
                    "solana": {"usd": 215.0, "usd_24h_change": 5.1},
                },
            )
        )
        res = await answer_live_market("Check gold and bitcoin price")
        assert "$2,742.50" in res["answer"]
        assert "BTC $98,500.00 (+2.4%)" in res["answer"]

    def test_web_search_routing_guards_work_context(self) -> None:
        assert is_web_search_query("Search the web for latest Flutter version")
        assert is_web_search_query("Who is the president of Ghana?")
        assert is_web_search_query("Look up Python 3.13 features")

        # Work / calendar / inbox questions MUST NOT go to web search
        assert not is_web_search_query("What is on my calendar this week?")
        assert not is_web_search_query("Who is my manager emailing about server1?")
        assert not is_web_search_query("Tell me about today's NOC alerts")
        assert not is_web_search_query("How do I check Kannel SMSC logs?")

    @pytest.mark.asyncio
    @respx.mock
    async def test_web_search_synthesizes_snippets(self) -> None:
        db = Database(":memory:")
        await db.connect()
        try:
            settings = _build_settings()
            factory, _ = _mock_llm_factory(
                [
                    '{"answer": "Flutter 3.47 is the latest stable release with Impeller enabled by default.", '
                    '"suggested_action": "none", "suggested_action_label": "", '
                    '"highlights": ["Flutter 3.47 stable"]}'
                ]
            )
            llm = FreeLLMRouter(settings, db, client_factory=factory)

            respx.get(url__startswith="https://api.duckduckgo.com/").mock(
                return_value=httpx.Response(
                    200,
                    json={
                        "Heading": "Flutter",
                        "AbstractText": "",
                        "RelatedTopics": [],
                    },
                )
            )
            respx.get(url__startswith="https://news.google.com/rss/search").mock(
                return_value=httpx.Response(
                    200,
                    text=(
                        "<rss><channel><item><title>Flutter 3.47 stable released</title>"
                        "<pubDate>Mon, 14 Dec 2026</pubDate><description>Impeller default</description></item></channel></rss>"
                    ),
                )
            )
            respx.get(url__startswith="https://en.wikipedia.org/w/api.php").mock(
                return_value=httpx.Response(200, json={"query": {"search": []}})
            )
            res = await answer_web_search(llm=llm, user_query="Search the web for latest Flutter version")
            assert "Flutter 3.47" in res["answer"]
            assert res["provider"].startswith("jarvis_web+")
        finally:
            await db.close()


@pytest.mark.asyncio
@respx.mock
async def test_spotify_playable_uri_resolver_genres_and_songs() -> None:
    # 1. Instant genre playlist resolution (0 network calls!)
    res_afro = await resolve_spotify_playable_uri("Afrobeats")
    assert res_afro == ("spotify:playlist:37i9dQZF1DWYkaDif7Ztbp:play", "African Heat")

    res_lofi = await resolve_spotify_playable_uri("lofi study mix")
    assert res_lofi is not None
    assert res_lofi[0].startswith("spotify:playlist:") and res_lofi[0].endswith(":play")

    # 2. Specific song resolution via iTunes -> Wikidata -> Spotify Embed
    respx.get("https://itunes.apple.com/search").mock(
        return_value=httpx.Response(
            200,
            json={"results": [{"artistName": "Burna Boy", "trackName": "Last Last"}]},
        )
    )
    respx.get("https://www.wikidata.org/w/api.php").mock(
        side_effect=[
            httpx.Response(200, json={"search": []}),
            httpx.Response(200, json={"search": [{"id": "Q16201944"}]}),
            httpx.Response(
                200,
                json={
                    "entities": {
                        "Q16201944": {
                            "labels": {"en": {"value": "Burna Boy"}},
                            "claims": {
                                "P1902": [
                                    {"mainsnak": {"datavalue": {"value": "3wcj11K77LjEY1PkEazffa"}}}
                                ]
                            },
                        }
                    }
                },
            ),
        ]
    )
    embed_html = (
        '<script id="__NEXT_DATA__" type="application/json">'
        '{"props":{"pageProps":{"state":{"data":{"entity":{"trackList":['
        '{"uri":"spotify:track:0kosUz0jePvjiz4ctmR6wL","title":"City Boys"},'
        '{"uri":"spotify:track:5YbPxJwPfrj7uswNwoF1pJ","title":"Last Last"}'
        ']}}}}}}'
        '</script>'
    )
    respx.get("https://open.spotify.com/embed/artist/3wcj11K77LjEY1PkEazffa").mock(
        return_value=httpx.Response(200, text=embed_html)
    )

    res_song = await resolve_spotify_playable_uri("Last Last")
    assert res_song == ("spotify:track:5YbPxJwPfrj7uswNwoF1pJ:play", "Last Last by Burna Boy")


@pytest.mark.asyncio
async def test_pipeline_chat_uses_memory_for_food_app_and_executes_spotify_zero_llm() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = _build_settings()
        rules = load_rules(Path("config/rules.example.yaml"))
        factory, calls = _mock_llm_factory([])
        pipeline = EmailPipeline(
            settings=settings,
            rules=rules,
            db=db,
            mail=FakeMailProvider(),
            llm=FreeLLMRouter(settings, db, client_factory=factory),
            approvals=FakeApprovals(),
        )

        # Save user's favorite delivery app in Memory Vault
        mem_resp = await pipeline.chat_with_agent("Remember that my favorite food app is Glovo")
        assert mem_resp["provider"] == "jarvis_memory"

        # Now order food without specifying an app -> picks Glovo from Memory Vault!
        food_resp = await pipeline.chat_with_agent("Order chicken jollof")
        assert food_resp["provider"] == "jarvis_device"
        assert food_resp["device_action"] == {
            "type": "order_food",
            "query": "chicken jollof",
            "app": "glovo",
        }

        # Spotify command works with ZERO LLM calls and resolves instant Afrobeats playlist URI
        spot_resp = await pipeline.chat_with_agent("Play Afrobeats on Spotify")
        assert spot_resp["device_action"]["type"] == "spotify_play"
        assert spot_resp["device_action"]["query"] == "Afrobeats"
        assert spot_resp["device_action"]["spotify_uri"] == "spotify:playlist:37i9dQZF1DWYkaDif7Ztbp:play"

        # Memory Vault phone fallback + default SIM preference
        await pipeline.chat_with_agent("Remember that my default SIM is MTN")
        await pipeline.chat_with_agent("Remember that Mom's number is 0551234567")
        call_resp = await pipeline.chat_with_agent("Place a call to Mom")
        assert call_resp["provider"] == "jarvis_device"
        assert call_resp["device_action"]["type"] == "call_dial"
        assert call_resp["device_action"]["contact"] == "Mom"
        assert call_resp["device_action"]["direct"] is True
        assert call_resp["device_action"]["fallback_number"] == "0551234567"
        assert call_resp["device_action"]["default_sim"] == "mtn"
        assert len(calls) == 0
    finally:
        await db.close()
