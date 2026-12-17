"""Typed application settings (.env) and YAML rule models."""

from __future__ import annotations

from pathlib import Path
from typing import Literal

import yaml
from pydantic import BaseModel, Field, PrivateAttr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Runtime settings loaded from environment variables and optional .env file."""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    # Identity & mail
    mail_provider: Literal["gmail"] = "gmail"
    user_email: str = ""
    user_display_name: str = "User"
    user_aliases: str = ""
    # More domains that count as your own team, e.g. a sister company (your email's domain always does)
    team_domains: str = ""
    # Speak up when a client has waited this long for anybody to answer (0 = never)
    client_wait_alert_minutes: int = Field(default=60, ge=0, le=1440)
    timezone: str = "UTC"

    gmail_credentials_path: Path = Path("data/credentials.json")
    gmail_token_path: Path = Path("data/token.json")

    poll_interval_seconds: int = Field(default=45, ge=10, le=3600)
    initial_lookback_minutes: int = Field(default=30, ge=1, le=1440)
    apply_gmail_labels: bool = True
    auto_archive_fyi: bool = False
    auto_mark_fyi_read: bool = False
    dry_run: bool = False

    # Labels
    label_act_now: str = "1 NOC Act now"
    label_watch: str = "2 NOC Watch"
    label_fyi: str = "3 NOC FYI"
    label_ai_drafted: str = ""

    # Free LLM routing
    # Priority only: every provider with a key is used; ones not listed are appended in default order
    llm_provider_order: str = "groq,cerebras,gemini,mistral,sambanova,nvidia,github,openrouter,cloudflare,anthropic,ollama"
    llm_privacy_mode: Literal["strict", "balanced", "loose"] = "strict"
    llm_timeout_seconds: int = Field(default=45, ge=5, le=300)
    # Chat and voice try these first (name fragments, best first); background triage ignores it
    llm_chat_prefer: str = "gpt-oss-120b"

    groq_api_key: str = ""
    groq_models: str = "openai/gpt-oss-20b,openai/gpt-oss-120b,qwen/qwen3.8-27b"
    groq_prompt_guard_enabled: bool = False
    groq_prompt_guard_model: str = "meta-llama/llama-prompt-guard-2-86m"

    openrouter_api_key: str = ""
    openrouter_fallback_models: str = "openrouter/free"
    openrouter_cascade_depth: int = Field(default=5, ge=1, le=20)
    openrouter_catalog_refresh_hours: int = Field(default=24, ge=1, le=168)

    ollama_base_url: str = ""
    ollama_model: str = "qwen2.5:7b"

    gemini_api_key: str = ""
    gemini_models: str = "gemini-3.5-flash-lite,gemini-2.5-flash"

    # More OpenAI-compatible providers (see emailbot/llm/providers.py). Key = joins the chain.
    # <NAME>_MODELS pins models; empty = best available, discovered from the provider's /models.
    cerebras_api_key: str = ""
    cerebras_models: str = ""
    mistral_api_key: str = ""
    mistral_models: str = ""
    sambanova_api_key: str = ""
    sambanova_models: str = ""
    nvidia_api_key: str = ""
    nvidia_models: str = ""
    github_models_token: str = ""
    github_models: str = ""
    cloudflare_api_token: str = ""
    cloudflare_account_id: str = ""
    cloudflare_models: str = ""
    anthropic_api_key: str = ""
    anthropic_models: str = ""

    # VIP Auto-Ack & safety guardrails
    vip_auto_ack_enabled: bool = False
    vip_reply_all: bool = False
    ack_delay_min_seconds: int = Field(default=90, ge=0, le=3600)
    ack_delay_max_seconds: int = Field(default=240, ge=0, le=3600)
    ack_confidence_threshold: float = Field(default=0.85, ge=0.0, le=1.0)
    max_auto_sends_per_day: int = Field(default=10, ge=0, le=100)
    approval_ttl_hours: int = Field(default=48, ge=1, le=336)

    # Telegram
    telegram_bot_token: str = ""
    telegram_allowed_chat_id: int | None = None
    telegram_watch_dedup_minutes: int = Field(default=30, ge=0, le=1440)
    telegram_notify_fyi: bool = False

    # Critical mobile push via ntfy (optional — can bypass phone silent mode)
    ntfy_url: str = ""
    ntfy_token: str = ""
    ntfy_min_tier: Literal["act_now", "watch"] = "act_now"

    # Follow-Up Nudges (reminds you if you auto-acked a VIP but haven't sent real findings yet)
    followup_enabled: bool = True
    followup_nudge_minutes: int = Field(default=90, ge=5, le=1440)
    followup_min_local_hour: int = Field(default=8, ge=0, le=23)

    # Scheduled NOC Morning Brief
    morning_brief_enabled: bool = True
    morning_brief_time: str = "08:30"
    morning_brief_days: str = "mon,tue,wed,thu,fri"
    morning_brief_lookback_hours: int = Field(default=16, ge=1, le=72)

    # Stale AI Draft Auto-Cleanup (0 = disabled)
    stale_draft_cleanup_days: int = Field(default=3, ge=0, le=90)

    # OpenRouter endpoint uptime check
    openrouter_check_endpoint_uptime: bool = True
    openrouter_min_uptime_1d: float = Field(default=20.0, ge=0.0, le=100.0)

    # Flutter-Ready REST & WebSocket API (opt-in)
    api_enabled: bool = False
    api_host: str = "0.0.0.0"
    api_port: int = Field(default=8080, ge=1, le=65535)
    api_auth_token: str = ""

    # Storage & health
    db_path: Path = Path("data/emailbot.db")
    rules_path: Path = Path("config/rules.yaml")
    health_file_path: Path = Path("data/heartbeat")
    log_level: str = "INFO"

    @field_validator("telegram_allowed_chat_id", mode="before")
    @classmethod
    def _empty_int_to_none(cls, value: object) -> object:
        if value == "" or value is None:
            return None
        return value

    def alias_list(self) -> list[str]:
        items = [x.strip() for x in self.user_aliases.split(",") if x.strip()]
        if self.user_display_name.strip() and self.user_display_name.strip() not in items:
            items.insert(0, self.user_display_name.strip())
        if self.user_email and "@" in self.user_email:
            local = self.user_email.split("@", 1)[0].strip()
            if local and local not in items:
                items.append(local)
        return items

    # KEY=key1,key2,... pools several accounts' free quota. The field keeps the first key, so
    # single-key users of the field (vision, prompt guard, catalog) are unaffected.
    _extra_keys: dict[str, list[str]] = PrivateAttr(default_factory=dict)

    @model_validator(mode="after")
    def _split_key_pools(self) -> Settings:
        from emailbot.llm.providers import KEY_FIELDS

        for provider, field_name in KEY_FIELDS.items():
            raw = str(getattr(self, field_name, "") or "")
            if "," not in raw:
                continue
            keys = list(dict.fromkeys(k.strip() for k in raw.split(",") if k.strip()))
            setattr(self, field_name, keys[0] if keys else "")
            self._extra_keys[provider] = keys[1:]
        return self

    def api_keys(self, provider: str) -> list[str]:
        """All keys for a provider, primary first (empty when the provider has none)."""
        from emailbot.llm.providers import KEY_FIELDS

        field_name = KEY_FIELDS.get(provider)
        primary = str(getattr(self, field_name, "") or "").strip() if field_name else ""
        return [primary, *self._extra_keys.get(provider, [])] if primary else []

    def provider_order_list(self) -> list[str]:
        from emailbot.llm.providers import DEFAULT_PROVIDER_PRIORITY, FREE_TIER_MAY_TRAIN

        order = [p.strip().lower() for p in self.llm_provider_order.split(",") if p.strip()]
        # A key in .env is enough: providers missing from LLM_PROVIDER_ORDER are still used, last.
        # Exception: in strict privacy mode, free tiers that may train on prompts (work email!)
        # are used only when the user lists them explicitly.
        for name in DEFAULT_PROVIDER_PRIORITY:
            if name in order or not self.provider_configured(name):
                continue
            if self.llm_privacy_mode == "strict" and name in FREE_TIER_MAY_TRAIN:
                continue
            order.append(name)
        return order

    def provider_configured(self, name: str) -> bool:
        from emailbot.llm.providers import PRESETS, preset_api_key

        builtin = {
            "groq": self.groq_api_key,
            "gemini": self.gemini_api_key,
            "openrouter": self.openrouter_api_key,
            "ollama": self.ollama_base_url,
        }
        if name in builtin:
            return bool(str(builtin[name]).strip())
        return name in PRESETS and bool(preset_api_key(self, name))

    def groq_model_list(self) -> list[str]:
        return [m.strip() for m in self.groq_models.split(",") if m.strip()]

    def gemini_model_list(self) -> list[str]:
        return [m.strip() for m in self.gemini_models.split(",") if m.strip()]

    def openrouter_fallback_list(self) -> list[str]:
        return [m.strip() for m in self.openrouter_fallback_models.split(",") if m.strip()]

    def morning_brief_day_list(self) -> list[str]:
        return [d.strip().lower()[:3] for d in self.morning_brief_days.split(",") if d.strip()]

    def label_for_tier(self, tier: str) -> str:
        mapping = {
            "act_now": self.label_act_now,
            "watch": self.label_watch,
            "fyi": self.label_fyi,
        }
        return mapping.get(tier, "")


# ---------------------------------------------------------------------------
# YAML Rules Schema
# ---------------------------------------------------------------------------


class PersonaConfig(BaseModel):
    display_name: str = "User"
    role: str = ""
    tone: str = "concise, natural, professional"
    sign_off: str = ""
    forbidden_phrases: list[str] = Field(
        default_factory=lambda: [
            "Certainly!",
            "I hope this finds you well",
            "Thank you for reaching out",
            "I would be happy to",
            "Rest assured",
            "As an AI",
        ]
    )


class NocRule(BaseModel):
    name: str
    tier: Literal["act_now", "watch", "fyi"]
    sender_patterns: list[str] = Field(default_factory=list)
    subject_patterns: list[str] = Field(default_factory=list)
    body_patterns: list[str] = Field(default_factory=list)
    notify_telegram: bool | None = None
    dedup_minutes: int = Field(default=0, ge=0)
    dedup_key_regex: str | None = None
    auto_archive: bool | None = None


class VipSenderRule(BaseModel):
    name: str
    emails: list[str] = Field(default_factory=list)
    domains: list[str] = Field(default_factory=list)
    mode: Literal["auto_ack", "ask_first", "draft_only"] = "auto_ack"
    reply_all: bool | None = None
    require_direct_or_mention: bool = True
    max_acks_per_thread: int = Field(default=1, ge=1, le=5)
    active_days: list[str] = Field(default_factory=list)
    active_hours: str = ""
    delay_min_seconds: int | None = None
    delay_max_seconds: int | None = None
    instructions: str = (
        "Acknowledge task requests in 1-2 short natural sentences without inventing "
        "ETAs or claiming work is complete."
    )
    style_examples: list[str] = Field(default_factory=list)


class HumanRule(BaseModel):
    name: str
    description: str
    label: str = ""
    action: Literal["ask", "draft", "skip"] = "ask"
    tone: str = "concise, professional, helpful"
    instructions: str = ""


class RulesConfig(BaseModel):
    persona: PersonaConfig = Field(default_factory=PersonaConfig)
    automated_senders: list[str] = Field(default_factory=list)
    noc_rules: list[NocRule] = Field(default_factory=list)
    vip_senders: list[VipSenderRule] = Field(default_factory=list)
    human_rules: list[HumanRule] = Field(default_factory=list)


def load_rules(path: Path) -> RulesConfig:
    """Load rules.yaml, falling back to rules.example.yaml if rules.yaml doesn't exist."""
    target = path
    if not target.exists():
        example = path.parent / "rules.example.yaml"
        if example.exists():
            target = example
        else:
            return RulesConfig()
    raw = yaml.safe_load(target.read_text(encoding="utf-8")) or {}
    return RulesConfig.model_validate(raw)


def save_rules(path: Path, rules: RulesConfig) -> None:
    """Atomically write validated RulesConfig back to YAML."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    dumped = yaml.safe_dump(
        rules.model_dump(mode="python"),
        sort_keys=False,
        allow_unicode=True,
        width=100,
    )
    tmp.write_text(dumped, encoding="utf-8")
    tmp.replace(path)
