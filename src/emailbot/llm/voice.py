"""Local-first Open-Source Speech-to-Text via SYSTRAN/faster-whisper + Silero VAD + Disfluency Scrubber.

Replaces paid/rate-limited cloud STT with 100% local INT8 CTranslate2 faster-whisper:
- Built-in Silero VAD (`vad_filter=True`) cuts dead air, pauses, and silence automatically.
- Zero-edit Disfluency & Filler Scrubber strips 'errrrm', 'hmmmmm', 'uhh', 'umm', repeated stutters,
  and mid-sentence false starts cleanly (inspired by Murmur-Flow / freewispr).
- Falls back to Groq Whisper only if faster-whisper is not installed locally.
"""

from __future__ import annotations

import asyncio
import os
import re
import tempfile
import threading
from pathlib import Path
from typing import Any

import httpx

from emailbot.logging_setup import get_logger

log = get_logger(__name__)

_MODEL_LOCK = threading.Lock()
_CACHED_MODEL: Any = None
_CACHED_MODEL_NAME: str = ""

# Filler / hesitation words & prolonged vocal tics ('errrrm', 'hmmmmm', 'uhhh', 'ummm', 'ahhh')
_FILLER_WORD_RE = re.compile(
    r"(?:^|(?<=[\s,.;:!?-]))"
    r"(?:"
    r"e+r+m+|e+h+m+|u+h+m*|u+m+h*|h+m+|m+h+m+|a+h+m*|e+r+|o+h+m*"
    r"|you\s+know|i\s+mean"
    r")"
    r"(?:[\s,.;:-]+|$)",
    re.IGNORECASE,
)

# Repeated stutter words ('check check the' -> 'check the', 'is is it' -> 'is it')
_STUTTER_RE = re.compile(r"\b([a-zA-Z']{2,18})(?:[\s,]+\1\b)+", re.IGNORECASE)

# Common Whisper hallucination artifacts during silence
_HALLUCINATION_EXACT = {
    "thank you.",
    "thanks for watching.",
    "thanks for watching!",
    "thank you for watching.",
    "you",
    "bye.",
    "subtitles by the amara.org community",
}


class VoiceTranscriptionError(Exception):
    """Raised when both local faster-whisper and fallback transcription fail."""


def clean_spoken_transcript(raw_text: str) -> str:
    """Strip hesitation fillers ('errrrm', 'hmmmmm', 'uh', 'um'), stutters, and pause artifacts."""
    text = (raw_text or "").strip()
    if not text:
        return ""
    if text.lower() in _HALLUCINATION_EXACT:
        return ""

    # 1. Remove ellipses / pause markers
    text = re.sub(r"\.{2,}|…+", " ", text)
    # 2. Strip prolonged/short filler sounds (run twice to catch back-to-back 'errrm hmmm')
    for _ in range(2):
        text = _FILLER_WORD_RE.sub(" ", text)
    # 3. Collapse immediate word stutters ('the the' -> 'the')
    text = _STUTTER_RE.sub(r"\1", text)
    # 4. Clean punctuation & whitespace
    text = re.sub(r"\s+([,.;:!?])", r"\1", text)
    text = re.sub(r"^[,.;:\s-]+", "", text)
    text = re.sub(r"\s{2,}", " ", text).strip()

    if not text or text.lower() in _HALLUCINATION_EXACT:
        return ""
    # Capitalize first character cleanly
    if len(text) > 1 and text[0].islower():
        text = text[0].upper() + text[1:]
    return text


def _load_faster_whisper_model(model_size: str) -> Any:
    global _CACHED_MODEL, _CACHED_MODEL_NAME
    with _MODEL_LOCK:
        if _CACHED_MODEL is not None and _CACHED_MODEL_NAME == model_size:
            return _CACHED_MODEL
        from faster_whisper import WhisperModel  # type: ignore[import-untyped]

        cache_dir = Path(os.getenv("WHISPER_CACHE_DIR", "data/whisper_cache"))
        cache_dir.mkdir(parents=True, exist_ok=True)
        threads = max(1, min(4, int(os.getenv("WHISPER_CPU_THREADS", "2"))))
        log.info("loading_local_faster_whisper", model=model_size, threads=threads, cache=str(cache_dir))
        _CACHED_MODEL = WhisperModel(
            model_size,
            device="cpu",
            compute_type="int8",
            cpu_threads=threads,
            download_root=str(cache_dir),
        )
        _CACHED_MODEL_NAME = model_size
        return _CACHED_MODEL


def _transcribe_local_sync(audio_bytes: bytes, suffix: str, model_size: str) -> str:
    model = _load_faster_whisper_model(model_size)
    with tempfile.NamedTemporaryFile(suffix=suffix or ".m4a", delete=True) as tmp:
        tmp.write(audio_bytes)
        tmp.flush()
        segments, _info = model.transcribe(
            tmp.name,
            beam_size=1,
            best_of=1,
            language="en",
            condition_on_previous_text=False,
            vad_filter=True,
            vad_parameters={
                "min_silence_duration_ms": 400,
                "speech_pad_ms": 200,
            },
            initial_prompt=(
                "Karl Duet, Jarvis, Ghana, Accra, NALO Solutions, GTBank, Ecobank, CalBank, "
                "Fidelity, FirstBankGH, Kannel, SMSC, deadend1, Gekpenya, NaloPay, Exness, Bash, Eric."
            ),
        )
        raw_parts = [seg.text.strip() for seg in segments if seg.text and seg.text.strip()]
    return clean_spoken_transcript(" ".join(raw_parts))


async def transcribe_audio_local(
    audio_bytes: bytes,
    *,
    filename: str = "voice.m4a",
    model_size: str | None = None,
) -> dict[str, str]:
    """Transcribe audio locally using SYSTRAN/faster-whisper (INT8 + Silero VAD + filler scrubber)."""
    if not audio_bytes:
        raise VoiceTranscriptionError("Audio payload is empty.")
    chosen = (model_size or os.getenv("LOCAL_WHISPER_MODEL", "tiny.en")).strip() or "tiny.en"
    ext = Path(filename or "voice.m4a").suffix or ".m4a"
    text = await asyncio.to_thread(_transcribe_local_sync, audio_bytes, ext, chosen)
    return {"text": text, "provider": f"faster-whisper:{chosen}+silero-vad"}


async def transcribe_audio_groq(
    audio_bytes: bytes,
    *,
    filename: str = "voice.m4a",
    content_type: str = "audio/mp4",
    api_key: str = "",
    base_url: str = "https://api.groq.com/openai/v1",
    model: str = "whisper-large-v3-turbo",
    timeout: float = 30.0,
) -> dict[str, str]:
    """Primary local-first STT (faster-whisper + Silero VAD + filler scrubber) with optional Groq fallback."""
    if not audio_bytes:
        raise VoiceTranscriptionError("Audio payload is empty.")

    # 1. Primary: 100% local open-source faster-whisper + Silero VAD (0 API cost, pause & filler immune!)
    use_local = os.getenv("LOCAL_WHISPER_ENABLED", "true").strip().lower() not in {"0", "false", "no"}
    if use_local:
        try:
            return await transcribe_audio_local(audio_bytes, filename=filename)
        except ImportError:
            log.debug("faster_whisper_not_installed_falling_back_to_groq")
        except Exception as exc:
            log.warning("local_faster_whisper_failed_falling_back", error=str(exc))

    # 2. Secondary fallback: Groq Whisper (if configured) + filler scrubber
    if not api_key:
        raise VoiceTranscriptionError(
            "Local faster-whisper failed and GROQ_API_KEY is not configured as fallback."
        )

    url = f"{base_url.rstrip('/')}/audio/transcriptions"
    files = {"file": (filename or "voice.m4a", audio_bytes, content_type or "audio/mp4")}
    data = {"model": model, "response_format": "json"}
    headers = {"Authorization": f"Bearer {api_key}"}

    async with httpx.AsyncClient(timeout=timeout) as client:
        resp = await client.post(url, headers=headers, files=files, data=data)

    if resp.status_code >= 400:
        raise VoiceTranscriptionError(f"Groq Whisper HTTP {resp.status_code}: {resp.text[:240]}")

    payload = resp.json()
    text = clean_spoken_transcript(str(payload.get("text") or ""))
    return {"text": text, "provider": f"groq-fallback:{model}"}
