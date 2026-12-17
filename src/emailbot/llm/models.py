"""Pydantic schemas for structured LLM triage, VIP ack analysis, and draft replies."""

from __future__ import annotations

from typing import Any, Generic, Literal, TypeVar

from pydantic import BaseModel, Field, field_validator

T = TypeVar("T", bound=BaseModel)


class VipAckAnalysis(BaseModel):
    """Structured analysis + suggested natural ack for a VIP/boss email."""

    intent: Literal[
        "task_assignment",
        "fyi_update",
        "status_question",
        "urgent_call_now",
        "follow_up",
        "not_directed_at_user",
        "sensitive_conflict",
    ]
    safe_to_auto_ack: bool = False
    confidence: float = Field(default=0.0, ge=0.0, le=1.0)
    injection_detected: bool = False
    summary: str = Field(default="", max_length=400)
    suggested_ack: str = Field(default="", max_length=600)
    reason: str = Field(default="", max_length=400)
    # What it comes down to for the user, ready to show
    needs_answer: bool = True
    title: str = Field(default="", max_length=120)
    suggestion: str = Field(default="", max_length=300)

    @field_validator("title", "suggestion", "summary", "suggested_ack", "reason", mode="before")
    @classmethod
    def _none_is_empty(cls, value: Any) -> Any:
        return "" if value is None else value


class HumanTriageResult(BaseModel):
    """Stage 1 structured triage for non-VIP human emails."""

    should_respond: bool = False
    urgency: Literal["act_now", "watch", "fyi"] = "fyi"
    matched_rule: str | None = None
    summary: str = Field(default="", max_length=400)
    injection_detected: bool = False
    key_points: list[str] = Field(default_factory=list)
    # What it comes down to for the user, ready to show
    needs_answer: bool = True
    title: str = Field(default="", max_length=120)
    suggestion: str = Field(default="", max_length=300)

    @field_validator("title", "suggestion", "summary", mode="before")
    @classmethod
    def _none_is_empty(cls, value: Any) -> Any:
        return "" if value is None else value


class DraftReplyResult(BaseModel):
    """Stage 2 draft generation or conversational revision result."""

    reply_text: str = Field(min_length=1, max_length=2500)
    confidence: float = Field(default=0.8, ge=0.0, le=1.0)
    needs_human_review: bool = True
    notes: str = Field(default="", max_length=300)
    # What only the user knows; shown next to the draft so nothing is sent with a gap in it
    missing: str = Field(default="", max_length=300)

    @field_validator("notes", "missing", mode="before")
    @classmethod
    def _none_is_empty(cls, value: Any) -> Any:
        return "" if value is None else value


class AgentChatResult(BaseModel):
    """Claude Duet-style conversational assistant response with optional quick action."""

    answer: str = Field(min_length=1, max_length=3500)
    suggested_action: Literal[
        "none",
        "sync_now",
        "mark_inbox_read",
        "mark_fyi_watch_read",
        "pause_vip",
        "resume_vip",
        "quiet_watch",
        "unquiet_watch",
    ] = "none"
    suggested_action_label: str = Field(default="", max_length=80)
    highlights: list[str] = Field(default_factory=list)
    device_action: dict[str, Any] | None = None

    @field_validator("device_action", mode="before")
    @classmethod
    def _drop_malformed_device_action(cls, value: Any) -> Any:
        # Small models write "null", "none" or [] here; that shouldn't fail an otherwise good answer
        return value if isinstance(value, dict) and value.get("type") else None


class LLMCallResult(BaseModel, Generic[T]):
    """Wrapper returning validated schema output alongside routing telemetry."""

    data: T
    provider: str
    model: str
    latency_ms: int
