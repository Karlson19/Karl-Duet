"""Daily discovery & privacy-aware filtering of OpenRouter :free models.

Inspired by GoSlowPoke168/openrouter-free-model-proxy, using OpenRouter's official
JSON API (/api/v1/models) with disk/SQLite caching and graceful fallback so a
transient catalog fetch outage never interrupts runtime failover.
"""

from __future__ import annotations

import asyncio
import json
import re
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx

from emailbot.config import Settings
from emailbot.db import Database, utc_now
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

OPENROUTER_MODELS_URL = "https://openrouter.ai/api/v1/models"
OPENROUTER_ENDPOINTS_URL = "https://openrouter.ai/api/v1/models/{model_id}/endpoints"
CACHE_KV_KEY = "openrouter_free_catalog_v2"  # bump when ranking changes, so old picks are dropped

# Preferred strong instruction-following families when ranking OpenRouter :free candidates
PREFERRED_FAMILY_BONUSES: list[tuple[str, int]] = [
    ("glm", 32),
    ("qwen", 30),
    ("nemotron-3.5-super", 30),
    ("gemma-4", 29),
    ("llama-3.3", 28),
    ("gpt-oss", 28),
    ("deepseek", 24),
    ("mistral", 22),
    ("gemma-3", 20),
    ("llama-3.1", 18),
]


def _is_expiring_soon(model_obj: dict[str, Any], now: datetime) -> bool:
    exp = model_obj.get("expiration_date")
    if not exp or not isinstance(exp, str):
        return False
    try:
        dt = datetime.fromisoformat(exp.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt <= now + timedelta(days=1)
    except ValueError:
        return False


def _is_zero_cost_free_model(model_obj: dict[str, Any]) -> bool:
    mid = str(model_obj.get("id") or "")
    if not mid.endswith(":free"):
        return False
    pricing = model_obj.get("pricing") or {}
    try:
        prompt_p = float(pricing.get("prompt", "0") or 0)
        comp_p = float(pricing.get("completion", "0") or 0)
        return prompt_p == 0.0 and comp_p == 0.0
    except (TypeError, ValueError):
        return True


def _passes_privacy_mode(model_obj: dict[str, Any], mode: str) -> bool:
    """Filter models using any available data-policy metadata.

    When privacy metadata is explicitly published by OpenRouter/provider:
    - strict: block models flagged as training OR logging/retaining prompts.
    - balanced: block models flagged as training on prompts.
    - loose: allow all free models.
    """
    if mode == "loose":
        return True

    policy = model_obj.get("data_policy") or model_obj.get("top_provider") or {}
    if not isinstance(policy, dict):
        return True

    trains = policy.get("training")
    retains = policy.get("retains_prompts") or policy.get("logs_prompts")
    if trains is True:
        return False
    if mode == "strict" and retains is True:
        return False
    return True


def rank_free_models(
    raw_models: list[dict[str, Any]],
    *,
    privacy_mode: str = "strict",
    limit: int = 10,
    now: datetime | None = None,
) -> list[str]:
    """Filter and rank OpenRouter :free model IDs purely in memory."""
    ts = now or utc_now()
    scored: list[tuple[int, int, str]] = []

    for item in raw_models:
        if not isinstance(item, dict):
            continue
        if not _is_zero_cost_free_model(item):
            continue
        if _is_expiring_soon(item, ts):
            continue
        if not _passes_privacy_mode(item, privacy_mode):
            continue

        mid = str(item["id"])
        ctx = int(item.get("context_length") or 0)
        if ctx and ctx < 8000:
            continue

        # Skip vision-only / audio / tiny guard models for general email text JSON
        low = mid.lower()
        if any(skip in low for skip in ("whisper", "guard", "embed", "tts", "vl-only", "toolcall")):
            continue
        if low.startswith("~"):  # "~family/latest" aliases repeat a model already in the list
            continue
        params = item.get("supported_parameters") or []
        if params and not {"response_format", "structured_outputs"} & set(params):
            continue  # every call here needs JSON back

        score = 0
        size = re.search(r"[-_](\d+(?:\.\d+)?)b\b", low)
        if size and float(size.group(1)) < 7:
            score -= 40  # too small to reason about an inbox: last resort only
        for fam, bonus in PREFERRED_FAMILY_BONUSES:
            if fam in low:
                score += bonus
                break
        if ctx >= 64000:
            score += 15
        elif ctx >= 32000:
            score += 10
        created = int(item.get("created") or 0)
        scored.append((score, created, mid))

    scored.sort(key=lambda t: (t[0], t[1]), reverse=True)
    return [mid for _, _, mid in scored[:limit]]


def evaluate_endpoints_health(
    endpoints_payload: dict[str, Any],
    *,
    privacy_mode: str = "strict",
    min_uptime_1d: float = 20.0,
) -> tuple[bool, float | None]:
    """Check whether a model has at least one healthy, privacy-compliant free endpoint."""
    data = endpoints_payload.get("data") or endpoints_payload
    endpoints = data.get("endpoints") if isinstance(data, dict) else None
    if not isinstance(endpoints, list) or not endpoints:
        return True, None  # Fail-open if schema doesn't expose endpoints

    best_uptime: float | None = None
    any_free_seen = False

    for ep in endpoints:
        if not isinstance(ep, dict):
            continue
        pricing = ep.get("pricing") or {}
        try:
            is_free = float(pricing.get("prompt", "0") or 0) == 0.0 and float(
                pricing.get("completion", "0") or 0
            ) == 0.0
        except (TypeError, ValueError):
            is_free = True
        if not is_free:
            continue
        any_free_seen = True

        # Check endpoint-level data policy if present
        if not _passes_privacy_mode(ep, privacy_mode):
            continue

        status = str(ep.get("status") or "").lower()
        if status in {"down", "offline", "disabled", "-1"}:
            continue

        raw_up = ep.get("uptime_last_1d", ep.get("uptime_1d", ep.get("uptime")))
        if raw_up is not None:
            try:
                up = float(raw_up)
                # Normalize 0..1 fractions to 0..100 percentages
                if 0.0 < up <= 1.0:
                    up *= 100.0
                if best_uptime is None or up > best_uptime:
                    best_uptime = up
            except (TypeError, ValueError):
                pass
        else:
            # No uptime metric published -> treat healthy unless explicitly down
            return True, best_uptime

    if not any_free_seen:
        return True, None
    if best_uptime is None:
        return False, 0.0
    return best_uptime >= min_uptime_1d, best_uptime


class OpenRouterCatalog:
    """Fetches and caches ranked OpenRouter :free models in SQLite."""

    def __init__(self, settings: Settings, db: Database) -> None:
        self.settings = settings
        self.db = db

    async def _filter_by_endpoint_uptime(
        self, client: httpx.AsyncClient, candidates: list[str]
    ) -> list[str]:
        if not self.settings.openrouter_check_endpoint_uptime or not candidates:
            return candidates

        sem = asyncio.Semaphore(5)

        async def _check_one(mid: str) -> tuple[str, bool]:
            async with sem:
                try:
                    url = OPENROUTER_ENDPOINTS_URL.format(model_id=mid)
                    r = await client.get(url, timeout=6.0)
                    if r.status_code != 200:
                        return mid, True  # Fail-open on transient lookup issue
                    ok, _ = evaluate_endpoints_health(
                        r.json(),
                        privacy_mode=self.settings.llm_privacy_mode,
                        min_uptime_1d=self.settings.openrouter_min_uptime_1d,
                    )
                    return mid, ok
                except Exception:
                    return mid, True

        checks = await asyncio.gather(*(_check_one(m) for m in candidates))
        healthy = [mid for mid, ok in checks if ok]
        return healthy or candidates

    async def get_ranked_models(self, force_refresh: bool = False) -> list[str]:
        now = utc_now()
        cached_raw = await self.db.get_kv(CACHE_KV_KEY)
        cached_models: list[str] = []
        cache_fresh = False

        if cached_raw:
            try:
                payload = json.loads(cached_raw)
                fetched_at = datetime.fromisoformat(payload["fetched_at"])
                if fetched_at.tzinfo is None:
                    fetched_at = fetched_at.replace(tzinfo=timezone.utc)
                cached_models = list(payload.get("models") or [])
                age = now - fetched_at
                max_age = timedelta(hours=self.settings.openrouter_catalog_refresh_hours)
                if (
                    not force_refresh
                    and payload.get("privacy_mode") == self.settings.llm_privacy_mode
                    and age < max_age
                    and cached_models
                ):
                    cache_fresh = True
            except (ValueError, KeyError, TypeError):
                cached_models = []

        if cache_fresh:
            return cached_models[: self.settings.openrouter_cascade_depth]

        try:
            async with httpx.AsyncClient(timeout=15.0) as client:
                resp = await client.get(OPENROUTER_MODELS_URL)
                resp.raise_for_status()
                body = resp.json()
                raw_models = body.get("data") or []
                ranked = rank_free_models(
                    raw_models,
                    privacy_mode=self.settings.llm_privacy_mode,
                    limit=max(self.settings.openrouter_cascade_depth * 2, 10),
                    now=now,
                )
                ranked = await self._filter_by_endpoint_uptime(client, ranked)
            if ranked:
                await self.db.set_kv(
                    CACHE_KV_KEY,
                    json.dumps(
                        {
                            "fetched_at": now.isoformat(timespec="seconds"),
                            "privacy_mode": self.settings.llm_privacy_mode,
                            "models": ranked,
                        }
                    ),
                )
                log.info("openrouter_catalog_refreshed", count=len(ranked), top=ranked[:3])
                return ranked[: self.settings.openrouter_cascade_depth]
        except Exception as exc:
            log.warning("openrouter_catalog_refresh_failed", error=str(exc))

        # Preserve last known good cache before dropping to static fallback slug
        if cached_models:
            return cached_models[: self.settings.openrouter_cascade_depth]
        return self.settings.openrouter_fallback_list()
