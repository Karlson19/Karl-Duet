"""Free-tier Vision LLM analyzer for attached error screenshots (Groq Vision -> OpenRouter :free Vision)."""

from __future__ import annotations

import base64
import json
from typing import Any

import httpx

from emailbot.config import Settings
from emailbot.llm.router import GROQ_BASE_URL, OPENROUTER_BASE_URL, extract_json_object
from emailbot.logging_setup import get_logger

log = get_logger(__name__)

GROQ_VISION_MODELS = [
    "meta-llama/llama-4-scout-17b-16e-instruct",
    "meta-llama/llama-4-maverick-17b-128e-instruct",
]

OPENROUTER_VISION_MODELS = [
    "google/gemma-3-27b-it:free",
    "qwen/qwen2.5-vl-72b-instruct:free",
    "meta-llama/llama-3.2-11b-vision-instruct:free",
]


async def analyze_image_bytes(
    settings: Settings,
    image_bytes: bytes,
    *,
    mime_type: str = "image/png",
    filename: str = "screenshot.png",
    email_subject: str = "",
) -> dict[str, Any]:
    """Send an attached screenshot to a free multimodal vision LLM and extract NOC diagnostics."""
    if not image_bytes:
        return {
            "summary": "Empty image attachment.",
            "extracted_text": "",
            "key_findings": [],
            "provider": "none",
        }

    # Cap payload size (~2.5MB raw) to stay well within free API limits
    if len(image_bytes) > 2_500_000:
        return {
            "summary": f"{filename} is {len(image_bytes) // 1024}KB (exceeds 2.5MB vision cap).",
            "extracted_text": "",
            "key_findings": ["Open directly in Gmail to inspect high-res image."],
            "provider": "size_cap",
        }

    safe_mime = mime_type if mime_type.startswith("image/") else "image/png"
    b64 = base64.b64encode(image_bytes).decode("ascii")
    data_url = f"data:{safe_mime};base64,{b64}"

    prompt = (
        "You are an Application Support & NOC Engineer inspecting an email attachment screenshot.\n"
        f"Email subject: {email_subject or '(unknown)'}\n"
        f"Attachment filename: {filename}\n"
        "Carefully read ALL visible text, error messages, HTTP status codes, phone numbers (MSISDNs), "
        "sender IDs, job IDs, timestamps, counts, or transaction IDs in the image.\n"
        "Respond ONLY with valid JSON:\n"
        '{"summary": "1-2 sentence plain-English explanation of what the screenshot shows", '
        '"extracted_text": "exact visible error text / key numbers / IDs transcribed verbatim", '
        '"key_findings": ["short bullet 1", "short bullet 2", "short bullet 3"]}'
    )

    candidates: list[tuple[str, str, str, str, dict[str, str]]] = []
    if settings.groq_api_key:
        for m in GROQ_VISION_MODELS:
            candidates.append(
                ("groq", m, f"{GROQ_BASE_URL}/chat/completions", settings.groq_api_key, {})
            )
    if settings.openrouter_api_key:
        for m in OPENROUTER_VISION_MODELS:
            candidates.append(
                (
                    "openrouter",
                    m,
                    f"{OPENROUTER_BASE_URL}/chat/completions",
                    settings.openrouter_api_key,
                    {"HTTP-Referer": "https://karlduet.local", "X-Title": "Karl Duet"},
                )
            )

    if not candidates:
        return {
            "summary": f"Image attachment ({filename}, {len(image_bytes) // 1024}KB) — no vision API key configured.",
            "extracted_text": "",
            "key_findings": [],
            "provider": "unconfigured",
        }

    last_err = ""
    async with httpx.AsyncClient(timeout=35.0) as client:
        for provider, model, url, api_key, extra_headers in candidates:
            headers = {
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
                **extra_headers,
            }
            payload = {
                "model": model,
                "temperature": 0.1,
                "max_tokens": 700,
                "messages": [
                    {
                        "role": "user",
                        "content": [
                            {"type": "text", "text": prompt},
                            {"type": "image_url", "image_url": {"url": data_url}},
                        ],
                    }
                ],
            }
            try:
                resp = await client.post(url, headers=headers, json=payload)
                if resp.status_code >= 400:
                    last_err = f"{provider}:{model} HTTP {resp.status_code}"
                    log.debug("vision_provider_failed", provider=provider, model=model, status=resp.status_code)
                    continue
                data = resp.json()
                raw_text = (
                    (data.get("choices") or [{}])[0].get("message", {}).get("content", "")
                    or ""
                ).strip()
                if not raw_text:
                    continue
                try:
                    parsed = extract_json_object(raw_text)
                    return {
                        "summary": str(parsed.get("summary") or raw_text[:280]),
                        "extracted_text": str(parsed.get("extracted_text") or "")[:1500],
                        "key_findings": [
                            str(x).strip()
                            for x in (parsed.get("key_findings") or [])
                            if str(x).strip()
                        ][:6],
                        "provider": f"{provider}:{model}",
                    }
                except (ValueError, json.JSONDecodeError):
                    return {
                        "summary": raw_text[:320],
                        "extracted_text": raw_text[:1500],
                        "key_findings": [],
                        "provider": f"{provider}:{model}",
                    }
            except Exception as exc:
                last_err = f"{provider}:{model} {exc}"
                continue

    return {
        "summary": f"Could not inspect screenshot right now ({last_err[:100]}).",
        "extracted_text": "",
        "key_findings": ["All free vision models were temporarily rate-limited; retry shortly."],
        "provider": "failed",
    }
