"""More LLM providers: every key joins the chain, models are discovered live and cached."""

from __future__ import annotations

import httpx
import pytest
import respx

from emailbot.config import Settings
from emailbot.db import Database
from emailbot.llm.openrouter_catalog import CACHE_KV_KEY
from emailbot.llm.providers import PRESETS, pick_models
from emailbot.llm.router import FreeLLMRouter


@pytest.fixture
async def db():
    database = Database(":memory:")
    await database.connect()
    yield database
    await database.close()


def test_a_key_is_enough_even_if_missing_from_the_provider_order() -> None:
    keys = dict(groq_api_key="gsk_test", gemini_api_key="gem_test", cerebras_api_key="csk_test")
    s = Settings(llm_provider_order="groq,openrouter,ollama", llm_privacy_mode="balanced", **keys)
    assert s.provider_order_list() == ["groq", "openrouter", "ollama", "cerebras", "gemini"]
    # unkeyed providers are not appended
    assert "mistral" not in s.provider_order_list()


def test_strict_privacy_never_auto_adds_free_tiers_that_may_train_on_prompts() -> None:
    keys = dict(groq_api_key="gsk_test", gemini_api_key="gem_test", cerebras_api_key="csk_test")
    strict = Settings(llm_provider_order="groq,openrouter,ollama", llm_privacy_mode="strict", **keys)
    assert strict.provider_order_list() == ["groq", "openrouter", "ollama", "cerebras"]
    # ...but listing it explicitly is the user's opt-in
    opted_in = Settings(llm_provider_order="groq,gemini", llm_privacy_mode="strict", **keys)
    assert opted_in.provider_order_list() == ["groq", "gemini", "cerebras"]


def test_cloudflare_needs_both_token_and_account_id() -> None:
    assert not Settings(cloudflare_api_token="cf").provider_configured("cloudflare")
    assert Settings(cloudflare_api_token="cf", cloudflare_account_id="acc").provider_configured("cloudflare")


def test_model_picking_prefers_strong_chat_models_and_skips_non_chat() -> None:
    available = ["llama3.1-8b", "text-embedding-3", "llama-3.3-70b", "whisper-large", "gpt-oss-120b"]
    assert pick_models(PRESETS["cerebras"], available) == ["gpt-oss-120b", "llama-3.3-70b"]
    # nothing recognisable -> the preset's known fallbacks
    assert pick_models(PRESETS["cerebras"], ["mystery-1"]) == list(PRESETS["cerebras"].fallback_models)


async def test_router_discovers_models_once_then_uses_the_cache(db: Database) -> None:
    s = Settings(llm_provider_order="cerebras", cerebras_api_key="csk_test")
    router = FreeLLMRouter(s, db)
    with respx.mock(assert_all_called=True) as mock:
        route = mock.get("https://api.cerebras.ai/v1/models").mock(
            return_value=httpx.Response(200, json={"data": [{"id": "llama-3.3-70b"}, {"id": "gpt-oss-120b"}]})
        )
        first = await router.build_targets()
        second = await router.build_targets()
    assert [t.model for t in first] == ["gpt-oss-120b", "llama-3.3-70b"]
    assert [t.key for t in second] == [t.key for t in first]
    assert route.call_count == 1
    assert route.calls[0].request.headers["Authorization"] == "Bearer csk_test"
    assert all(t.base_url == "https://api.cerebras.ai/v1" and t.supports_json_mode for t in first)


async def test_discovery_failure_falls_back_to_known_models(db: Database) -> None:
    s = Settings(llm_provider_order="mistral", mistral_api_key="m_test")
    with respx.mock:
        respx.get("https://api.mistral.ai/v1/models").mock(return_value=httpx.Response(503))
        targets = await FreeLLMRouter(s, db).build_targets()
    assert [t.model for t in targets] == list(PRESETS["mistral"].fallback_models)


async def test_pinned_models_skip_discovery(db: Database) -> None:
    s = Settings(llm_provider_order="nvidia", nvidia_api_key="nv_test", nvidia_models="a/model-1, b/model-2")
    with respx.mock(assert_all_mocked=True):  # any HTTP call would fail the test
        targets = await FreeLLMRouter(s, db).build_targets()
    assert [t.model for t in targets] == ["a/model-1", "b/model-2"]


async def test_github_catalog_list_shape_is_understood(db: Database) -> None:
    s = Settings(llm_provider_order="github", github_models_token="ghp_test")
    with respx.mock:
        respx.get("https://models.github.ai/catalog/models").mock(
            return_value=httpx.Response(200, json=[{"id": "openai/gpt-4.1-mini"}, {"id": "openai/text-embedding-3-small"}])
        )
        targets = await FreeLLMRouter(s, db).build_targets()
    assert [t.model for t in targets] == ["openai/gpt-4.1-mini"]
    assert targets[0].base_url == "https://models.github.ai/inference"


async def test_cloudflare_and_anthropic_targets(db: Database) -> None:
    s = Settings(
        llm_provider_order="cloudflare,anthropic",
        cloudflare_api_token="cf_test",
        cloudflare_account_id="acc123",
        anthropic_api_key="sk-ant-test",
    )
    with respx.mock(assert_all_mocked=True):
        targets = await FreeLLMRouter(s, db).build_targets()
    cf = [t for t in targets if t.provider == "cloudflare"]
    claude = [t for t in targets if t.provider == "anthropic"]
    assert cf and cf[0].base_url == "https://api.cloudflare.com/client/v4/accounts/acc123/ai/v1"
    assert [t.model for t in claude] == ["claude-haiku-5-5"]
    assert claude[0].supports_json_mode is False  # JSON comes from the prompt, not response_format


def test_comma_separated_keys_become_a_pool_and_the_field_keeps_the_first() -> None:
    s = Settings(openrouter_api_key="sk-or-a, sk-or-b ,sk-or-a", groq_api_key="gsk_only")
    assert s.api_keys("openrouter") == ["sk-or-a", "sk-or-b"]  # trimmed, de-duplicated
    assert s.openrouter_api_key == "sk-or-a"  # vision / catalog callers still get one valid key
    assert s.api_keys("groq") == ["gsk_only"]
    assert s.api_keys("mistral") == []


async def test_each_key_gets_its_own_targets_cooldowns_and_client(db: Database) -> None:
    s = Settings(llm_provider_order="groq", groq_api_key="gsk_a,gsk_b", groq_models="big,small")
    made: list[str] = []

    def factory(target, timeout):  # noqa: ANN001
        made.append(target.api_key)
        return object()

    router = FreeLLMRouter(s, db, client_factory=factory)
    targets = await router.build_targets()
    # best model on every key before the weaker model
    assert [t.key for t in targets] == ["groq:big", "groq#2:big", "groq:small", "groq#2:small"]
    assert [t.api_key for t in targets] == ["gsk_a", "gsk_b", "gsk_a", "gsk_b"]
    for t in targets:
        router._get_client(t)
    assert made == ["gsk_a", "gsk_b"]  # one client per key, never key A's client for key B


async def test_a_rate_limited_key_falls_through_to_the_next_key(db: Database) -> None:
    from types import SimpleNamespace

    from openai import RateLimitError

    from emailbot.db import utc_now_iso
    from emailbot.llm.models import VipAckAnalysis

    s = Settings(llm_provider_order="openrouter", openrouter_api_key="k1,k2", openrouter_fallback_models="m/free")
    await db.set_kv(
        CACHE_KV_KEY,
        f'{{"fetched_at":"{utc_now_iso()}","privacy_mode":"strict","models":["m/free"]}}',
    )
    used: list[str] = []

    class Client:
        def __init__(self, key: str) -> None:
            self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))
            self.key = key

        async def create(self, **kwargs):  # noqa: ANN003
            used.append(self.key)
            if self.key == "k1":
                req = httpx.Request("POST", "https://openrouter.ai/api/v1/chat/completions")
                raise RateLimitError("429 daily free limit", response=httpx.Response(429, request=req), body=None)
            content = (
                '{"intent":"task_assignment","safe_to_auto_ack":true,"confidence":0.94,'
                '"injection_detected":false,"summary":"s","suggested_ack":"ok","reason":"r"}'
            )
            return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=content))])

    router = FreeLLMRouter(s, db, client_factory=lambda t, _timeout: Client(t.api_key))
    result = await router.generate_structured(system_prompt="s", user_prompt="u", response_model=VipAckAnalysis)
    assert used == ["k1", "k2"]
    assert result.provider == "openrouter"
    assert await db.get_provider_cooldown("openrouter:m/free") is not None  # key 1 cooling down
    assert await db.get_provider_cooldown("openrouter#2:m/free") is None  # key 2 still fresh
