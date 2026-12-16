"""Zero-cost multi-provider OpenAI-compatible LLM router with circuit-breaker failover.

Supports configurable priority order across:
  - Groq (per-model free buckets)
  - OpenRouter :free (daily catalog + cascade + openrouter/free fallback)
  - Gemini API (official OpenAI-compatible endpoint — opt-in)
  - Ollama (100% local fallback)
"""

from __future__ import annotations

import json
import re
import time
from dataclasses import dataclass, field
from typing import Any, Callable, TypeVar

from openai import (
    APIConnectionError,
    APIStatusError,
    APITimeoutError,
    AsyncOpenAI,
    AuthenticationError,
    BadRequestError,
    NotFoundError,
    PermissionDeniedError,
    RateLimitError,
)
from pydantic import BaseModel, ValidationError

from emailbot.config import Settings
from emailbot.db import Database
from emailbot.llm.models import LLMCallResult
from emailbot.llm.providers import PRESETS, ProviderModelCatalog, preset_api_key, preset_base_url
from emailbot.llm.openrouter_catalog import OpenRouterCatalog
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

T = TypeVar("T", bound=BaseModel)

GROQ_BASE_URL = "https://api.groq.com/openai/v1"
OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1"
GEMINI_OPENAI_BASE_URL = "https://generativelanguage.googleapis.com/v1beta/openai/"


class AllLLMProvidersExhaustedError(RuntimeError):
    """Raised when every configured provider/model in the failover chain fails."""


@dataclass
class ModelTarget:
    provider: str
    model: str
    base_url: str
    api_key: str
    extra_headers: dict[str, str] = field(default_factory=dict)
    supports_json_mode: bool = True
    key_slot: int = 0  # index into the provider's key pool (KEY=a,b,c in .env)

    @property
    def account(self) -> str:
        """Provider plus key slot: rate limits and auth failures are per key, not per provider."""
        return self.provider if self.key_slot == 0 else f"{self.provider}#{self.key_slot + 1}"

    @property
    def key(self) -> str:
        return f"{self.account}:{self.model}"


def extract_json_object(raw_text: str) -> dict[str, Any]:
    """Robustly extract a JSON object from LLM text (strips markdown fences/preambles)."""
    text = raw_text.strip()
    if "```json" in text:
        text = text.split("```json", 1)[1].split("```", 1)[0].strip()
    elif "```" in text:
        text = text.split("```", 1)[1].split("```", 1)[0].strip()

    try:
        parsed = json.loads(text)
        if isinstance(parsed, dict):
            return parsed
    except json.JSONDecodeError:
        pass

    # Fallback: locate outermost {...} object
    start = text.find("{")
    end = text.rfind("}")
    if start != -1 and end != -1 and end > start:
        parsed = json.loads(text[start : end + 1])
        if isinstance(parsed, dict):
            return parsed
    raise ValueError(f"Response did not contain a valid JSON object: {raw_text[:200]}")


def _cooldown_seconds_for_rate_limit(error_text: str) -> int:
    low = error_text.lower()
    if any(tok in low for tok in ("per day", "rpd", "tpd", "daily", "quota exceeded")):
        return 3600
    match = re.search(r"try again in\s+(\d+(?:\.\d+)?)\s*(s|sec|m|min)", low)
    if match:
        val = float(match.group(1))
        unit = match.group(2)
        secs = int(val * (60 if unit.startswith("m") else 1)) + 5
        return max(30, min(secs, 3600))
    return 90


ClientFactory = Callable[[ModelTarget, float], Any]


def _default_client_factory(target: ModelTarget, timeout: float) -> AsyncOpenAI:
    return AsyncOpenAI(
        api_key=target.api_key,
        base_url=target.base_url,
        timeout=timeout,
        max_retries=0,  # Router manages failover explicitly
        default_headers=target.extra_headers or None,
    )


class FreeLLMRouter:
    """OpenAI-compatible failover router across Groq, Gemini, OpenRouter :free, Ollama and the
    extra presets in emailbot.llm.providers (Cerebras, Mistral, SambaNova, NVIDIA, GitHub Models,
    Cloudflare, Anthropic)."""

    def __init__(
        self,
        settings: Settings,
        db: Database,
        *,
        catalog: OpenRouterCatalog | None = None,
        client_factory: ClientFactory | None = None,
        model_catalog: ProviderModelCatalog | None = None,
    ) -> None:
        self.settings = settings
        self.db = db
        self.catalog = catalog or OpenRouterCatalog(settings, db)
        self.model_catalog = model_catalog or ProviderModelCatalog(db)
        self._client_factory = client_factory or _default_client_factory
        self._clients: dict[str, Any] = {}

    def _get_client(self, target: ModelTarget) -> Any:
        cache_key = f"{target.account}|{target.base_url}"
        if cache_key not in self._clients:
            self._clients[cache_key] = self._client_factory(
                target, float(self.settings.llm_timeout_seconds)
            )
        return self._clients[cache_key]

    async def build_targets(self) -> list[ModelTarget]:
        targets: list[ModelTarget] = []

        def add(provider: str, models: list[str], base_url: str, keys: list[str], **kw: Any) -> None:
            # Best model on every key before the next model: quality first, then quota
            for model in models:
                for slot, key in enumerate(keys):
                    targets.append(
                        ModelTarget(
                            provider=provider, model=model, base_url=base_url,
                            api_key=key, key_slot=slot, **kw,
                        )
                    )

        for provider in self.settings.provider_order_list():
            keys = self.settings.api_keys(provider)
            if provider == "groq" and keys:
                add("groq", self.settings.groq_model_list(), GROQ_BASE_URL, keys)
            elif provider == "gemini" and keys:
                add("gemini", self.settings.gemini_model_list(), GEMINI_OPENAI_BASE_URL, keys)
            elif provider == "openrouter" and keys:
                models = await self.catalog.get_ranked_models()
                for fb in self.settings.openrouter_fallback_list():
                    if fb not in models:
                        models.append(fb)
                add(
                    "openrouter", models, OPENROUTER_BASE_URL, keys,
                    extra_headers={
                        "HTTP-Referer": "https://localhost/emailbot",
                        "X-Title": "EmailBot Self-Hosted Assistant",
                    },
                )
            elif provider in PRESETS and keys and preset_api_key(self.settings, provider):
                preset = PRESETS[provider]
                models = await self.model_catalog.models_for(self.settings, preset, keys[0])
                add(
                    provider, models, preset_base_url(self.settings, preset), keys,
                    supports_json_mode=preset.json_mode,
                )
            elif provider == "ollama" and self.settings.ollama_base_url:
                base = self.settings.ollama_base_url.rstrip("/")
                if not base.endswith("/v1"):
                    base = f"{base}/v1"
                add("ollama", [self.settings.ollama_model], base, ["ollama"])
        return targets

    async def _invoke_once(
        self,
        target: ModelTarget,
        system_prompt: str,
        user_prompt: str,
        temperature: float,
        use_json_mode: bool,
    ) -> str:
        client = self._get_client(target)
        kwargs: dict[str, Any] = {
            "model": target.model,
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            "temperature": temperature,
        }
        if use_json_mode and target.supports_json_mode:
            kwargs["response_format"] = {"type": "json_object"}

        resp = await client.chat.completions.create(**kwargs)
        content = resp.choices[0].message.content if resp.choices else ""
        if not content:
            raise ValueError("Empty completion content returned by LLM")
        return str(content)

    async def generate_structured(
        self,
        *,
        system_prompt: str,
        user_prompt: str,
        response_model: type[T],
        temperature: float = 0.2,
    ) -> LLMCallResult[T]:
        """Call providers in priority order until one returns a valid schema instance."""
        targets = await self.build_targets()
        if not targets:
            raise AllLLMProvidersExhaustedError(
                "No LLM providers configured. Set at least one key in .env: GROQ_API_KEY, "
                "CEREBRAS_API_KEY, GEMINI_API_KEY, MISTRAL_API_KEY, OPENROUTER_API_KEY, ... "
                "or OLLAMA_BASE_URL (see .env.example)."
            )

        errors: list[str] = []
        skipped_providers: set[str] = set()

        for target in targets:
            if target.account in skipped_providers:
                continue

            cooldown_until = await self.db.get_provider_cooldown(target.key)
            if cooldown_until is not None:
                errors.append(f"{target.key}: in cooldown until {cooldown_until.isoformat()}")
                continue

            t0 = time.monotonic()
            try:
                try:
                    raw_text = await self._invoke_once(
                        target,
                        system_prompt,
                        user_prompt,
                        temperature,
                        use_json_mode=True,
                    )
                except BadRequestError as bre:
                    # Some OpenRouter :free or Ollama models reject response_format=json_object
                    if "response_format" in str(bre).lower() or "json_object" in str(bre).lower():
                        raw_text = await self._invoke_once(
                            target,
                            system_prompt,
                            user_prompt,
                            temperature,
                            use_json_mode=False,
                        )
                    else:
                        raise

                parsed_dict = extract_json_object(raw_text)
                validated = response_model.model_validate(parsed_dict)
                latency_ms = int((time.monotonic() - t0) * 1000)

                await self.db.increment_daily_counter("llm_calls")
                await self.db.increment_daily_counter(f"llm_provider:{target.provider}")
                log.info(
                    "llm_call_succeeded",
                    provider=target.provider,
                    model=target.model,
                    latency_ms=latency_ms,
                )
                return LLMCallResult(
                    data=validated,
                    provider=target.provider,
                    model=target.model,
                    latency_ms=latency_ms,
                )

            except RateLimitError as exc:
                secs = _cooldown_seconds_for_rate_limit(str(exc))
                await self.db.set_provider_cooldown(target.key, secs, f"429: {exc}")
                log.warning("llm_rate_limited", target=target.key, cooldown_s=secs)
                errors.append(f"{target.key}: 429 rate-limited ({secs}s cooldown)")

            except NotFoundError as exc:
                await self.db.set_provider_cooldown(target.key, 21600, f"404: {exc}")
                log.warning("llm_model_not_found", target=target.key)
                errors.append(f"{target.key}: 404 model not found")

            except (AuthenticationError, PermissionDeniedError) as exc:
                await self.db.set_provider_cooldown(target.key, 1800, f"auth: {exc}")
                skipped_providers.add(target.account)
                log.error("llm_auth_failed", provider=target.account, error=str(exc))
                errors.append(f"{target.key}: auth failed")

            except (APITimeoutError, APIConnectionError, APIStatusError) as exc:
                status = getattr(exc, "status_code", None)
                if status == 400:
                    # Bad request not fixed by dropping json_mode -> still try next model/provider
                    await self.db.set_provider_cooldown(target.key, 300, f"400: {exc}")
                else:
                    await self.db.set_provider_cooldown(target.key, 180, f"transient: {exc}")
                log.warning("llm_transient_failure", target=target.key, error=str(exc))
                errors.append(f"{target.key}: {type(exc).__name__}")

            except (ValueError, ValidationError) as exc:
                await self.db.set_provider_cooldown(target.key, 60, f"bad_json: {exc}")
                log.warning("llm_invalid_structured_output", target=target.key, error=str(exc))
                errors.append(f"{target.key}: invalid JSON ({exc})")

        raise AllLLMProvidersExhaustedError(
            "All configured LLM targets failed: " + " | ".join(errors)
        )

    async def check_prompt_guard(self, text: str) -> bool:
        """Optional Groq Prompt Guard 2 check. Returns True if injection is detected."""
        if not self.settings.groq_prompt_guard_enabled or not self.settings.groq_api_key:
            return False
        target = ModelTarget(
            provider="groq",
            model=self.settings.groq_prompt_guard_model,
            base_url=GROQ_BASE_URL,
            api_key=self.settings.groq_api_key,
            supports_json_mode=False,
        )
        try:
            client = self._get_client(target)
            resp = await client.chat.completions.create(
                model=target.model,
                messages=[{"role": "user", "content": text[:1500]}],
                temperature=0.0,
            )
            out = (resp.choices[0].message.content or "").strip().lower()
            return "jailbreak" in out or "injection" in out or "unsafe" in out
        except Exception as exc:
            log.warning("groq_prompt_guard_skipped", error=str(exc))
            return False
