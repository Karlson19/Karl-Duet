"""Unit tests for multi-provider LLM router failover, cooldowns, and OpenRouter ranking."""

from __future__ import annotations

from datetime import datetime, timezone
from types import SimpleNamespace
from typing import Any

import httpx
import pytest
from openai import BadRequestError, InternalServerError, RateLimitError

from emailbot.config import Settings
from emailbot.db import Database, utc_now_iso
from emailbot.llm.models import VipAckAnalysis
from emailbot.llm.openrouter_catalog import CACHE_KV_KEY, rank_free_models
from emailbot.engine.autopilot import PhoneStep
from emailbot.llm.router import FreeLLMRouter, ModelTarget, _cooldown_seconds_for_rate_limit


def _fake_response(content: str) -> Any:
    return SimpleNamespace(
        choices=[SimpleNamespace(message=SimpleNamespace(content=content))]
    )


def _httpx_resp(status: int, url: str = "https://api.example.com/v1/chat/completions") -> httpx.Response:
    return httpx.Response(status, request=httpx.Request("POST", url))


def test_openrouter_rank_free_models_respects_privacy_and_expiry() -> None:
    now = datetime(2026, 12, 14, 12, 0, 0, tzinfo=timezone.utc)
    raw = [
        {
            "id": "paid/model",
            "pricing": {"prompt": "0.001", "completion": "0.002"},
            "context_length": 64000,
        },
        {
            "id": "vendor/expiring:free",
            "pricing": {"prompt": "0", "completion": "0"},
            "context_length": 64000,
            "expiration_date": "2026-12-15T00:00:00Z",
        },
        {
            "id": "vendor/trains-qwen:free",
            "pricing": {"prompt": "0", "completion": "0"},
            "context_length": 64000,
            "data_policy": {"training": True, "retains_prompts": True},
        },
        {
            "id": "vendor/logs-llama-3.3:free",
            "pricing": {"prompt": "0", "completion": "0"},
            "context_length": 64000,
            "data_policy": {"training": False, "retains_prompts": True},
        },
        {
            "id": "vendor/private-qwen3:free",
            "pricing": {"prompt": "0", "completion": "0"},
            "context_length": 128000,
            "data_policy": {"training": False, "retains_prompts": False},
        },
    ]

    strict = rank_free_models(raw, privacy_mode="strict", now=now)
    assert strict == ["vendor/private-qwen3:free"]

    balanced = rank_free_models(raw, privacy_mode="balanced", now=now)
    assert balanced == ["vendor/private-qwen3:free", "vendor/logs-llama-3.3:free"]


@pytest.mark.asyncio
async def test_router_cascades_groq_429_to_gemini_503_to_openrouter_to_ollama() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = Settings(
            llm_provider_order="groq,gemini,openrouter,ollama",
            groq_api_key="gsk_test",
            groq_models="m-groq-1,m-groq-2",
            gemini_api_key="AIza_test",
            gemini_models="gemini-2.5-flash",
            openrouter_api_key="sk-or-test",
            openrouter_fallback_models="openrouter/free",
            ollama_base_url="http://localhost:11434/v1",
            ollama_model="qwen2.5:7b",
        )

        # Pre-seed OpenRouter catalog cache so no network call occurs
        await db.set_kv(
            CACHE_KV_KEY,
            f'{{"fetched_at":"{utc_now_iso()}","privacy_mode":"strict","models":["vendor/free-1:free"]}}',
        )

        calls: list[tuple[str, bool]] = []

        valid_json = (
            '{"intent":"task_assignment","safe_to_auto_ack":true,"confidence":0.94,'
            '"injection_detected":false,"summary":"Check SMSC counts",'
            '"suggested_ack":"Acknowledged, checking the SMSC counts now.","reason":"clear task"}'
        )

        def factory(target: ModelTarget, _timeout: float) -> Any:
            async def create(**kwargs: Any) -> Any:
                model = kwargs["model"]
                has_rf = "response_format" in kwargs
                calls.append((f"{target.provider}:{model}", has_rf))

                if model == "m-groq-1":
                    raise RateLimitError("429 TPM limit", response=_httpx_resp(429), body=None)
                if model == "m-groq-2":
                    raise InternalServerError("503 upstream", response=_httpx_resp(503), body=None)
                if model == "gemini-2.5-flash":
                    return _fake_response("not json at all")
                if model == "vendor/free-1:free" and has_rf:
                    raise BadRequestError(
                        "response_format json_object not supported",
                        response=_httpx_resp(400),
                        body=None,
                    )
                if model == "vendor/free-1:free" and not has_rf:
                    return _fake_response(f"```json\n{valid_json}\n```")
                return _fake_response(valid_json)

            return SimpleNamespace(chat=SimpleNamespace(completions=SimpleNamespace(create=create)))

        router = FreeLLMRouter(settings, db, client_factory=factory)
        result = await router.generate_structured(
            system_prompt="sys",
            user_prompt="usr",
            response_model=VipAckAnalysis,
        )

        assert result.provider == "openrouter"
        assert result.model == "vendor/free-1:free"
        assert result.data.safe_to_auto_ack is True
        assert ("groq:m-groq-1", True) in calls
        assert ("groq:m-groq-2", True) in calls
        assert ("gemini:gemini-2.5-flash", True) in calls
        assert ("openrouter:vendor/free-1:free", True) in calls
        assert ("openrouter:vendor/free-1:free", False) in calls

        # Cooled-down Groq/Gemini targets must be skipped on the very next call
        calls.clear()
        result2 = await router.generate_structured(
            system_prompt="sys",
            user_prompt="usr",
            response_model=VipAckAnalysis,
        )
        assert result2.provider == "openrouter"
        assert not any(c[0].startswith("groq:") for c in calls)
        assert not any(c[0].startswith("gemini:") for c in calls)
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_router_falls_back_to_ollama_when_all_cloud_rate_limited() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = Settings(
            llm_provider_order="groq,ollama",
            groq_api_key="gsk_test",
            groq_models="m-groq-1",
            ollama_base_url="http://localhost:11434",
            ollama_model="qwen2.5:7b",
        )
        valid_json = (
            '{"intent":"task_assignment","safe_to_auto_ack":true,"confidence":0.91,'
            '"injection_detected":false,"summary":"Check report",'
            '"suggested_ack":"Noted, looking into this now.","reason":"task"}'
        )

        def factory(target: ModelTarget, _timeout: float) -> Any:
            async def create(**kwargs: Any) -> Any:
                if target.provider == "groq":
                    raise RateLimitError("429 per day limit", response=_httpx_resp(429), body=None)
                return _fake_response(valid_json)

            return SimpleNamespace(chat=SimpleNamespace(completions=SimpleNamespace(create=create)))

        router = FreeLLMRouter(settings, db, client_factory=factory)
        res = await router.generate_structured(
            system_prompt="sys",
            user_prompt="usr",
            response_model=VipAckAnalysis,
        )
        assert res.provider == "ollama"
        assert res.model == "qwen2.5:7b"
    finally:
        await db.close()


@pytest.mark.parametrize(
    ("said", "secs"),
    [
        ("Rate limit reached on tokens per minute (TPM). Please try again in 620ms.", 2),  # once read as 620 minutes
        ("Please try again in 7.66s. Need more tokens?", 9),
        ("Please try again in 2m59.56s.", 181),
        ("Rate limit reached on tokens per day (TPD). Please try again in 9m1s.", 3600),
        ("Too many requests", 60),
    ],
)
def test_a_resting_ai_is_back_when_it_says_so(said: str, secs: int) -> None:
    assert _cooldown_seconds_for_rate_limit(said) == secs


@pytest.mark.asyncio
async def test_a_voice_question_waits_the_few_seconds_until_an_ai_is_back() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = Settings(llm_provider_order="groq", groq_api_key="gsk_test", groq_models="m1")
        asked: list[str] = []

        async def create(**kw: Any) -> Any:
            asked.append(kw["model"])
            if len(asked) == 1:
                raise RateLimitError("Please try again in 100ms.", response=_httpx_resp(429), body=None)
            return _fake_response('{"do": "done", "say": "Opened."}')

        client = SimpleNamespace(chat=SimpleNamespace(completions=SimpleNamespace(create=create)))
        router = FreeLLMRouter(settings, db, client_factory=lambda target, timeout: client)
        res = await router.generate_structured(system_prompt="s", user_prompt="u", response_model=PhoneStep, fast=True)
        assert (res.data.say, asked) == ("Opened.", ["m1", "m1"])
    finally:
        await db.close()
