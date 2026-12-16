"""Shared test isolation: tests never read the developer's real .env and never see real provider
keys from the shell, so adding a key to .env can't make a test call a real LLM provider."""

from __future__ import annotations

import pytest

from emailbot.config import Settings

Settings.model_config["env_file"] = None

_PROVIDER_ENV_VARS = (
    "GROQ_API_KEY", "OPENROUTER_API_KEY", "GEMINI_API_KEY", "OLLAMA_BASE_URL", "LLM_PROVIDER_ORDER",
    "CEREBRAS_API_KEY", "MISTRAL_API_KEY", "SAMBANOVA_API_KEY", "NVIDIA_API_KEY",
    "GITHUB_MODELS_TOKEN", "CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID", "ANTHROPIC_API_KEY",
)


@pytest.fixture(autouse=True)
def _no_real_provider_keys(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in _PROVIDER_ENV_VARS:
        monkeypatch.delenv(name, raising=False)
