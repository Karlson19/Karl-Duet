"""Extra OpenAI-compatible LLM providers for the failover chain, and live model discovery.

Each preset only needs an API key in .env. Every configured provider joins the failover chain
(LLM_PROVIDER_ORDER only sets priority), so more providers means more independent free quota.

Model names drift, so each provider's /models list is fetched and cached for 12 h, and the best
match from the preset's preference list is used. Set <PROVIDER>_MODELS in .env to pin models.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING, Any

import httpx

from emailbot.logging_setup import get_logger

if TYPE_CHECKING:
    from emailbot.config import Settings
    from emailbot.db import Database

log = get_logger(__name__)

MODEL_CACHE_TTL = timedelta(hours=12)
_NOT_CHAT_RE = re.compile(
    r"embed|whisper|tts|speech|audio|guard|rerank|moderat|transcri|image|vision-only|ocr|-vl-|clip|bge|e5-",
    re.IGNORECASE,
)

# Priority used for providers that have a key but are missing from LLM_PROVIDER_ORDER:
# fast, generous free tiers first; the paid Claude API near the end (a dependable backstop).
DEFAULT_PROVIDER_PRIORITY: tuple[str, ...] = (
    "groq",
    "cerebras",
    "gemini",
    "mistral",
    "sambanova",
    "nvidia",
    "github",
    "openrouter",
    "cloudflare",
    "anthropic",
    "ollama",
)


# Free tiers whose terms allow prompts to be used for training/human review (check current terms).
# In LLM_PRIVACY_MODE=strict these are used only when listed explicitly in LLM_PROVIDER_ORDER.
FREE_TIER_MAY_TRAIN: frozenset[str] = frozenset({"gemini", "mistral"})


@dataclass(frozen=True)
class ProviderPreset:
    name: str
    label: str
    base_url: str
    signup_url: str
    prefer: tuple[str, ...]  # regexes, best first
    fallback_models: tuple[str, ...]
    models_url: str | None = ""  # "" = {base_url}/models; None = no discovery
    json_mode: bool = True
    paid: bool = False
    max_models: int = 3


PRESETS: dict[str, ProviderPreset] = {
    "cerebras": ProviderPreset(
        name="cerebras",
        label="Cerebras",
        base_url="https://api.cerebras.ai/v1",
        signup_url="https://cloud.cerebras.ai",
        prefer=(r"gpt-oss-120b", r"qwen-3-235b", r"llama-3\.3-70b", r"llama-4", r"qwen-3"),
        fallback_models=("gpt-oss-120b", "llama-3.3-70b"),
    ),
    "mistral": ProviderPreset(
        name="mistral",
        label="Mistral",
        base_url="https://api.mistral.ai/v1",
        signup_url="https://console.mistral.ai",
        prefer=(r"^mistral-medium-latest$", r"^mistral-large-latest$", r"^mistral-small-latest$"),
        fallback_models=("mistral-small-latest", "mistral-large-latest"),
    ),
    "sambanova": ProviderPreset(
        name="sambanova",
        label="SambaNova",
        base_url="https://api.sambanova.ai/v1",
        signup_url="https://cloud.sambanova.ai",
        prefer=(r"gpt-oss-120b", r"deepseek-v3", r"llama-3\.3-70b", r"llama-4", r"qwen3"),
        fallback_models=("Meta-Llama-3.3-70B-Instruct",),
    ),
    "nvidia": ProviderPreset(
        name="nvidia",
        label="NVIDIA NIM",
        base_url="https://integrate.api.nvidia.com/v1",
        signup_url="https://build.nvidia.com",
        # Checked 17 Dec 2026: gpt-oss and Llama 3.3 are still listed or known, but answer 410 Gone
        prefer=(r"z-ai/glm-.*flash", r"qwen/qwen4-35b", r"nvidia/nemotron-[\d.]+-lightning", r"moonshotai/kimi-k3"),
        fallback_models=("z-ai/glm-5.3-flash", "qwen/qwen4-35b-a3b"),
    ),
    "github": ProviderPreset(
        name="github",
        label="GitHub Models",
        base_url="https://models.github.ai/inference",
        signup_url="https://github.com/settings/personal-access-tokens (fine-grained, Models: read)",
        prefer=(r"^openai/gpt-4\.1$", r"^openai/gpt-4\.1-mini$", r"^openai/gpt-4o-mini$", r"deepseek", r"meta/llama"),
        fallback_models=("openai/gpt-4.1-mini",),
        models_url="https://models.github.ai/catalog/models",
    ),
    "cloudflare": ProviderPreset(
        name="cloudflare",
        label="Cloudflare Workers AI",
        base_url="https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1",
        signup_url="https://dash.cloudflare.com (AI > Workers AI > Use REST API)",
        prefer=(),
        fallback_models=("@cf/openai/gpt-oss-120b", "@cf/meta/llama-3.3-70b-instruct-fp8-fast"),
        models_url=None,
    ),
    "anthropic": ProviderPreset(
        name="anthropic",
        label="Anthropic Claude (paid)",
        base_url="https://api.anthropic.com/v1/",
        signup_url="https://console.anthropic.com",
        prefer=(),
        fallback_models=("claude-haiku-5-5",),
        models_url=None,
        json_mode=False,  # OpenAI-compat layer: rely on prompt-level JSON + extraction
        paid=True,
    ),
}

# provider -> Settings field holding its key (comma-separated in .env = a pool of keys)
KEY_FIELDS: dict[str, str] = {
    "groq": "groq_api_key",
    "openrouter": "openrouter_api_key",
    "gemini": "gemini_api_key",
    "cerebras": "cerebras_api_key",
    "mistral": "mistral_api_key",
    "sambanova": "sambanova_api_key",
    "nvidia": "nvidia_api_key",
    "github": "github_models_token",
    "cloudflare": "cloudflare_api_token",
    "anthropic": "anthropic_api_key",
}


def preset_api_key(settings: Settings, name: str) -> str:
    key = str(getattr(settings, KEY_FIELDS.get(name, f"{name}_api_key"), "") or "").strip()
    if name == "cloudflare" and not str(getattr(settings, "cloudflare_account_id", "") or "").strip():
        return ""  # Cloudflare also needs the account id in its URL
    return key


def preset_model_override(settings: Settings, name: str) -> list[str]:
    raw = str(getattr(settings, f"{name}_models", "") or "")
    return [m.strip() for m in raw.split(",") if m.strip()]


def preset_base_url(settings: Settings, preset: ProviderPreset) -> str:
    if "{account_id}" in preset.base_url:
        return preset.base_url.format(account_id=str(getattr(settings, "cloudflare_account_id", "")).strip())
    return preset.base_url


def pick_models(preset: ProviderPreset, available: list[str]) -> list[str]:
    chat = [m for m in available if not _NOT_CHAT_RE.search(m)]
    picked: list[str] = []
    for pattern in preset.prefer:
        rx = re.compile(pattern, re.IGNORECASE)
        for model in chat:
            if rx.search(model) and model not in picked:
                picked.append(model)
                if len(picked) >= preset.max_models:
                    return picked
    return picked or list(preset.fallback_models)


def _ids_from_payload(payload: Any) -> list[str]:
    items = payload.get("data", []) if isinstance(payload, dict) else payload
    out: list[str] = []
    for item in items or []:
        if isinstance(item, dict) and item.get("id"):
            out.append(str(item["id"]))
        elif isinstance(item, str):
            out.append(item)
    return out


class ProviderModelCatalog:
    """Finds each provider's best available chat models, cached in kv_state."""

    def __init__(self, db: Database, *, timeout: float = 8.0) -> None:
        self.db = db
        self.timeout = timeout

    async def models_for(self, settings: Settings, preset: ProviderPreset, api_key: str) -> list[str]:
        pinned = preset_model_override(settings, preset.name)
        if pinned:
            return pinned
        if preset.models_url is None:
            return list(preset.fallback_models)

        cache_key = f"llm_models:{preset.name}"
        cached = await self.db.get_kv(cache_key)
        if cached:
            try:
                data = json.loads(cached)
                if datetime.fromisoformat(data["at"]) > datetime.now(timezone.utc) - MODEL_CACHE_TTL:
                    return list(data["models"])
            except (ValueError, KeyError, TypeError):
                pass

        url = preset.models_url or f"{preset_base_url(settings, preset).rstrip('/')}/models"
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                resp = await client.get(url, headers={"Authorization": f"Bearer {api_key}"})
            resp.raise_for_status()
            models = pick_models(preset, _ids_from_payload(resp.json()))
        except Exception as exc:  # network, auth, unexpected JSON: fall back, retry next time
            log.warning("llm_model_discovery_failed", provider=preset.name, error=str(exc)[:200])
            return list(preset.fallback_models)

        await self.db.set_kv(
            cache_key, json.dumps({"at": datetime.now(timezone.utc).isoformat(), "models": models})
        )
        log.info("llm_models_discovered", provider=preset.name, models=models)
        return models
