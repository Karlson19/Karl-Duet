"""Local-first Open-Source Speech-to-Text via SYSTRAN/faster-whisper + Silero VAD + Disfluency Scrubber.

Replaces paid/rate-limited cloud STT with 100% local INT8 CTranslate2 faster-whisper:
- Built-in Silero VAD (`vad_filter=True`) cuts dead air, pauses, and silence automatically.
- Zero-edit Disfluency & Filler Scrubber strips 'errrrm', 'hmmmmm', 'uhh', 'umm', repeated stutters,
  and mid-sentence false starts cleanly (inspired by Murmur-Flow / freewispr).
- Local only: audio never leaves this machine. There is no cloud fallback; if faster-whisper
  is missing or fails, a clear VoiceTranscriptionError is raised instead.
  (The model weights are downloaded once from Hugging Face into WHISPER_CACHE_DIR.)
"""

from __future__ import annotations

import asyncio
import io
import os
import re
import threading
from pathlib import Path
from typing import Any

from emailbot.logging_setup import get_logger

log = get_logger(__name__)

_MODEL_LOCK = threading.Lock()
_CACHED_MODEL: Any = None
_CACHED_MODEL_NAME: str = ""

# Filler / hesitation words & prolonged vocal tics ('errrrm', 'hmmmmm', 'uhhh', 'ummm', 'ahhh')
_FILLER_WORD_RE = re.compile(
    r"(?:^|(?<=[\s,.;:!?-]))"
    r"(?:"
    r"e+r+m+|e+h+m+|u+h+m*|u+m+h*|a+h+m*|e+r+|o+h+"
    # hums as Whisper spells them: 'hmm', 'HMMMMMMM', 'H-M-M-M', 'mm', 'mhm', 'mm-hmm'
    r"|h(?:-?m)+|m(?:-?m)+|m+-?h+m+"
    r"|you\s+know|i\s+mean"
    r")"
    r"(?:[\s,.;:!?-]+|$)",
    re.IGNORECASE,
)

# Repeated stutters and restarted phrases, up to 4 words:
# 'check check the' -> 'check the', 'did the boss, did the boss email' -> 'did the boss email'
_STUTTER_RE = re.compile(
    r"\b((?:[a-zA-Z']{1,18}\s+){0,3}[a-zA-Z']{2,18})(?:[\s,]+\1\b)+", re.IGNORECASE
)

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
    """Raised when local faster-whisper transcription is unavailable or fails."""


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
    # Capitalize the first character, and any sentence whose leading filler was removed
    if len(text) > 1 and text[0].islower():
        text = text[0].upper() + text[1:]
    text = re.sub(r"([.?!]\s+)([a-z])", lambda m: m.group(1) + m.group(2).upper(), text)
    return text


def _load_faster_whisper_model(model_size: str) -> Any:
    global _CACHED_MODEL, _CACHED_MODEL_NAME
    with _MODEL_LOCK:
        if _CACHED_MODEL is not None and _CACHED_MODEL_NAME == model_size:
            return _CACHED_MODEL
        from faster_whisper import WhisperModel  # type: ignore[import-untyped]

        cache_dir = Path(os.getenv("WHISPER_CACHE_DIR", "data/whisper_cache"))
        cache_dir.mkdir(parents=True, exist_ok=True)
        default_threads = str(min(4, os.cpu_count() or 2))
        threads = max(1, min(8, int(os.getenv("WHISPER_CPU_THREADS", default_threads))))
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


WHISPER_SAMPLE_RATE = 16000


def _decode_audio_16k_mono(audio_bytes: bytes) -> Any:
    """Decode any container/codec PyAV understands (Telegram OGG/Opus, app M4A/AAC, WAV, MP3)
    to 16 kHz mono float32, which is what Whisper expects.

    Done here instead of faster_whisper.decode_audio: that helper passes `metadata_errors=` to
    av.open(), which PyAV 15+ no longer accepts, so every clip failed on current PyAV.
    """
    import av  # type: ignore[import-untyped]
    import numpy as np

    resampler = av.audio.resampler.AudioResampler(format="s16", layout="mono", rate=WHISPER_SAMPLE_RATE)
    chunks: list[Any] = []
    try:
        with av.open(io.BytesIO(audio_bytes), mode="r") as container:
            if not container.streams.audio:
                raise VoiceTranscriptionError("No audio track found in the uploaded clip.")
            for frame in container.decode(audio=0):
                frame.pts = None
                chunks.extend(out.to_ndarray() for out in resampler.resample(frame))
            chunks.extend(out.to_ndarray() for out in resampler.resample(None))
    except av.error.FFmpegError as exc:
        raise VoiceTranscriptionError(f"Could not decode audio clip: {exc}") from exc
    if not chunks:
        return np.zeros(0, dtype=np.float32)
    pcm = np.concatenate(chunks, axis=1).reshape(-1)
    return pcm.astype(np.float32) / 32768.0


def _preprocess_voice_pcm(pcm: Any, sample_rate: int = WHISPER_SAMPLE_RATE) -> Any:
    """Clean noisy/crowdy mic audio with an 85 Hz high-pass rumble filter and soft RMS normalization."""
    import numpy as np

    if pcm.size == 0:
        return pcm
    x = pcm.astype(np.float32, copy=True)
    # 1. Remove DC offset
    x -= float(np.mean(x))
    # 2. Vectorized 1st-order high-pass filter (~85 Hz) to strip crowd rumble, traffic, AC hum, wind
    # y[n] = x[n] - lowpass(x)[n] using a short ~180-sample (~11ms) moving average baseline subtraction
    win = max(1, int(sample_rate / 90))
    if x.size > win * 2:
        csum = np.cumsum(np.insert(x, 0, 0.0))
        mov = (csum[win:] - csum[:-win]) / float(win)
        pad_left = win // 2
        pad_right = x.size - mov.size - pad_left
        baseline = np.pad(mov, (pad_left, max(0, pad_right)), mode="edge")[: x.size]
        x = x - baseline

    # 3. Gentle RMS speech normalization so distant/quiet voice in a crowd reaches optimal Whisper gain
    rms = float(np.sqrt(np.mean(x * x)))
    if rms > 1e-4:
        target_rms = 0.09
        gain = min(8.0, max(0.4, target_rms / rms))
        x = np.tanh(x * gain * 1.15) * 0.92
    return x.astype(np.float32)


def _style_prompt(vocabulary: list[str]) -> str:
    """Sentences, not a bare word list: given only a list, Whisper invents text out of noise."""
    base = (
        "Hey Jarvis, play Afrobeats on Spotify, book a Bolt to East Legon, call Mummy on MTN, "
        "convert cedis to dollars, check emails and calendar."
    )
    names = [v for v in vocabulary if v.lower() not in base.lower()][:36]  # the prompt window is ~220 tokens
    if not names:
        return base
    return f"{base} Did {', '.join(names)} reply about the SMSC bind and the sender ID?"


def _transcribe_local_sync(audio_bytes: bytes, model_size: str, vocabulary: list[str] | None = None) -> str:
    model = _load_faster_whisper_model(model_size)
    audio = _preprocess_voice_pcm(_decode_audio_16k_mono(audio_bytes))
    if audio.size < WHISPER_SAMPLE_RATE // 4:  # under 0.25 s: nothing to transcribe
        return ""
    segments, _info = model.transcribe(
        audio,
        beam_size=3,
        best_of=2,
        language="en",
        condition_on_previous_text=False,
        no_speech_threshold=0.55,
        log_prob_threshold=-0.85,
        compression_ratio_threshold=2.2,
        vad_filter=True,
        vad_parameters={
            "threshold": 0.55,
            "min_speech_duration_ms": 200,
            "min_silence_duration_ms": 450,
            "speech_pad_ms": 250,
        },
        initial_prompt=_style_prompt(vocabulary or []),
    )
    raw_parts = [seg.text.strip() for seg in segments if seg.text and seg.text.strip()]
    return clean_spoken_transcript(" ".join(raw_parts))


async def transcribe_audio_local(
    audio_bytes: bytes,
    *,
    filename: str = "voice.m4a",
    model_size: str | None = None,
    vocabulary: list[str] | None = None,
) -> dict[str, str]:
    """Transcribe audio locally using SYSTRAN/faster-whisper (INT8 + Silero VAD + filler scrubber)."""
    if not audio_bytes:
        raise VoiceTranscriptionError("Audio payload is empty.")
    chosen = (model_size or local_whisper_model_name()).strip() or DEFAULT_WHISPER_MODEL
    text = await asyncio.to_thread(_transcribe_local_sync, audio_bytes, chosen, vocabulary)
    return {"text": text, "provider": f"faster-whisper:{chosen}+silero-vad"}


def local_whisper_enabled() -> bool:
    return os.getenv("LOCAL_WHISPER_ENABLED", "true").strip().lower() not in {"0", "false", "no"}


# base.en: ~1 s per 10 s voice note on 4 CPU threads, and far more accurate than tiny.en.
# small.en is the most accurate CPU option (~2.5 s per 10 s note); set LOCAL_WHISPER_MODEL=small.en.
DEFAULT_WHISPER_MODEL = "base.en"


def local_whisper_model_name() -> str:
    return os.getenv("LOCAL_WHISPER_MODEL", DEFAULT_WHISPER_MODEL).strip() or DEFAULT_WHISPER_MODEL


async def transcribe_audio(
    audio_bytes: bytes,
    *,
    filename: str = "voice.m4a",
    vocabulary: list[str] | None = None,
) -> dict[str, str]:
    """Transcribe speech 100% locally with SYSTRAN/faster-whisper (no cloud fallback)."""
    if not audio_bytes:
        raise VoiceTranscriptionError("Audio payload is empty.")
    if not local_whisper_enabled():
        raise VoiceTranscriptionError("Voice transcription is turned off (LOCAL_WHISPER_ENABLED=false).")
    try:
        return await transcribe_audio_local(audio_bytes, filename=filename, vocabulary=vocabulary)
    except ImportError as exc:
        raise VoiceTranscriptionError(
            "Local speech-to-text (faster-whisper) is not installed. "
            "Run: uv pip install --python .venv/bin/python -e ."
        ) from exc
    except VoiceTranscriptionError:
        raise
    except Exception as exc:
        log.warning("local_faster_whisper_failed", error=str(exc))
        raise VoiceTranscriptionError(f"Local transcription failed: {str(exc)[:200]}") from exc


async def warm_up_local_whisper() -> bool:
    """Load (and on first run, download) the model at startup so the first voice note isn't slow."""
    if not local_whisper_enabled():
        return False
    try:
        await asyncio.to_thread(_load_faster_whisper_model, local_whisper_model_name())
        return True
    except ImportError:
        log.warning(
            "faster_whisper_not_installed",
            message="Voice notes will fail until faster-whisper is installed (uv pip install -e .).",
        )
    except Exception as exc:
        log.warning("faster_whisper_warmup_failed", error=str(exc))
    return False
