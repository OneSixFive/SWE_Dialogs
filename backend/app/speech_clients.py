from __future__ import annotations

import asyncio
import logging
import math
import re
import struct
import time
from collections.abc import AsyncIterator
from dataclasses import dataclass, replace
from datetime import UTC, datetime
from typing import Any

import httpx

from .config import Settings


TRANSCRIPTION_URL = "https://api.openai.com/v1/audio/transcriptions"
ELEVENLABS_TRANSCRIPTION_URL = "https://api.elevenlabs.io/v1/speech-to-text"
ELEVENLABS_STREAM_URL = "https://api.elevenlabs.io/v1/text-to-speech/{voice_id}/stream"
SPEAKER_PCM_SAMPLE_RATE = 24_000
SPEAKER_PCM_OUTPUT_FORMAT = "pcm_24000"
MAX_TURN_AUDIO_SECONDS = 65.0
MIN_TURN_AUDIO_SECONDS = 0.3
# Scribe keyterm limits (batch): at most 5 words and 50 characters per term. Using any keyterms adds 20% to the cost.
KEYTERM_MAX_WORDS = 5
KEYTERM_WINDOW_WORDS = 4
KEYTERM_MAX_CHARACTERS = 50
KEYTERMS_SURCHARGE = 1.2
logger = logging.getLogger("uvicorn.error")


class SpeechProviderError(Exception):
    def __init__(self, provider: str, *, status_code: int | None = None) -> None:
        super().__init__(f"{provider} speech request failed.")
        self.provider = provider
        self.status_code = status_code


@dataclass(frozen=True)
class Transcription:
    text: str
    audio_seconds: float
    elapsed_ms: int
    request_id: str | None
    raw_usage: dict[str, Any]
    model: str


def wav_duration_seconds(data: bytes) -> float:
    """Validate a mono 16-bit PCM WAV upload and return its duration."""
    if len(data) < 44 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("Audio must be a WAV file.")
    offset = 12
    byte_rate: int | None = None
    while offset + 8 <= len(data):
        chunk_id = data[offset : offset + 4]
        chunk_size = struct.unpack("<I", data[offset + 4 : offset + 8])[0]
        body = offset + 8
        if chunk_id == b"fmt ":
            if chunk_size < 16 or body + 16 > len(data):
                raise ValueError("WAV format chunk is invalid.")
            audio_format, channels, sample_rate, rate, _, bits = struct.unpack("<HHIIHH", data[body : body + 16])
            if audio_format != 1 or channels != 1 or bits != 16 or not 8_000 <= sample_rate <= 48_000:
                raise ValueError("Audio must be mono 16-bit PCM.")
            byte_rate = rate
        elif chunk_id == b"data":
            if byte_rate is None or byte_rate <= 0:
                raise ValueError("WAV format chunk must precede audio data.")
            return min(chunk_size, len(data) - body) / byte_rate
        offset = body + chunk_size + (chunk_size % 2)
    raise ValueError("WAV file has no audio data.")


def _error_reason(response: httpx.Response, *, limit: int = 300) -> str:
    """Short provider error reason for logs: ElevenLabs `detail`, OpenAI `error`, else the raw body."""
    try:
        payload = response.json()
    except ValueError:
        return repr(response.text[:limit])
    if isinstance(payload, dict):
        detail = payload.get("detail", payload.get("error"))
        if isinstance(detail, dict):
            code = detail.get("status") or detail.get("code") or detail.get("type")
            message = detail.get("message")
            return repr(f"{code}: {message}"[:limit])
        if detail is not None:
            return repr(str(detail)[:limit])
    return repr(str(payload)[:limit])


def sentence_keyterms(sentence: str | None) -> list[str]:
    """Split a sentence the learner was asked to repeat into Scribe keyterms.

    A sentence of up to 5 words is one term; a longer one becomes overlapping 4-word pieces
    (step 2), so every word is biased together with its neighbours.
    """
    words = re.sub(r"[^\w\s'-]", " ", sentence or "").split()
    if not words:
        return []
    if len(words) <= KEYTERM_MAX_WORDS and len(" ".join(words)) <= KEYTERM_MAX_CHARACTERS:
        return [" ".join(words)]
    terms: list[str] = []
    start = 0
    while start < len(words):
        piece = words[start : start + KEYTERM_WINDOW_WORDS]
        while len(piece) > 1 and len(" ".join(piece)) > KEYTERM_MAX_CHARACTERS:
            piece = piece[:-1]
        term = " ".join(piece)[:KEYTERM_MAX_CHARACTERS]
        if term not in terms:
            terms.append(term)
        if start + KEYTERM_WINDOW_WORDS >= len(words):
            break
        start += KEYTERM_WINDOW_WORDS // 2
    return terms


async def transcribe_learner_audio(
    settings: Settings,
    *,
    wav: bytes,
    context: str,
    keyterms: list[str] | None = None,
) -> Transcription:
    """Transcribe with the main model, backed up by the fallback model.

    The fallback starts at once when the main model fails, or in parallel when the main model
    has not answered within `speaker_transcription_hedge_seconds`; the first success wins.
    `keyterms` bias Scribe towards the expected words (used only on correction repeats);
    the OpenAI path ignores them.
    """
    primary = settings.speaker_transcription_model
    fallback = settings.speaker_transcription_fallback_model
    if not fallback or fallback == primary:
        return await _transcribe_with(settings, primary, wav=wav, context=context, keyterms=keyterms)

    started = time.perf_counter()
    tasks = {
        asyncio.create_task(
            _transcribe_with(settings, primary, wav=wav, context=context, keyterms=keyterms)
        ): primary
    }
    try:
        done, _ = await asyncio.wait(tasks, timeout=settings.speaker_transcription_hedge_seconds)
        if done:
            task = next(iter(done))
            error = task.exception()
            if error is None:
                return task.result()
            if not isinstance(error, (SpeechProviderError, httpx.HTTPError)):
                raise error
            reason = getattr(error, "status_code", None) or type(error).__name__
            tasks = {}
        else:
            reason = "slow"
        logger.warning(
            "speaker_transcription_fallback primary=%s fallback=%s error=%s",
            primary,
            fallback,
            reason,
        )
        tasks[
            asyncio.create_task(_transcribe_with(settings, fallback, wav=wav, context=context, keyterms=keyterms))
        ] = fallback
        last_error: BaseException | None = None
        while tasks:
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                model = tasks.pop(task)
                error = task.exception()
                if error is None:
                    # Report what the learner waited, not just the winning call.
                    total_ms = int((time.perf_counter() - started) * 1000)
                    logger.info("speaker_transcription_backup_done winner=%s total_ms=%d", model, total_ms)
                    return replace(task.result(), elapsed_ms=total_ms)
                if not isinstance(error, (SpeechProviderError, httpx.HTTPError)):
                    raise error
                last_error = error
        assert last_error is not None
        raise last_error
    finally:
        for task in tasks:
            task.cancel()


async def _transcribe_with(
    settings: Settings,
    model: str,
    *,
    wav: bytes,
    context: str,
    keyterms: list[str] | None = None,
) -> Transcription:
    """ElevenLabs Scribe when the model is `scribe_*`, otherwise OpenAI."""
    if model.startswith("scribe"):
        return await _transcribe_elevenlabs(settings, model, wav=wav, keyterms=keyterms)
    return await _transcribe_openai(settings, model, wav=wav, context=context)


async def _transcribe_elevenlabs(
    settings: Settings,
    model: str,
    *,
    wav: bytes,
    keyterms: list[str] | None = None,
) -> Transcription:
    # Scribe takes no free-text prompt; `keyterms` (a list form field) only biases it towards those words.
    if not settings.elevenlabs_api_key:
        raise SpeechProviderError("ElevenLabs transcription")
    audio_seconds = wav_duration_seconds(wav)
    started = time.perf_counter()
    async with httpx.AsyncClient(timeout=settings.speaker_provider_timeout_seconds) as client:
        response = await client.post(
            ELEVENLABS_TRANSCRIPTION_URL,
            headers={"xi-api-key": settings.elevenlabs_api_key},
            files={"file": ("turn.wav", wav, "audio/wav")},
            data={
                "model_id": model,
                "language_code": "sv",
                **({"secondary_language_codes": ["ru", "en"]} if model == "scribe_v3" else {}),
                "tag_audio_events": "false",
                **({"keyterms": keyterms} if keyterms else {}),
            },
        )
    elapsed_ms = int((time.perf_counter() - started) * 1000)
    request_id = response.headers.get("request-id")
    if response.status_code != 200:
        logger.warning(
            "speaker_transcription_failed status=%s request_id=%s reason=%s",
            response.status_code,
            request_id,
            _error_reason(response),
        )
        raise SpeechProviderError("ElevenLabs transcription", status_code=response.status_code)
    payload = response.json()
    text = payload.get("text") if isinstance(payload, dict) else None
    return Transcription(
        text=text.strip() if isinstance(text, str) else "",
        audio_seconds=audio_seconds,
        elapsed_ms=elapsed_ms,
        request_id=request_id,
        raw_usage={"keyterms": len(keyterms)} if keyterms else {},
        model=model,
    )


async def _transcribe_openai(settings: Settings, model: str, *, wav: bytes, context: str) -> Transcription:
    audio_seconds = wav_duration_seconds(wav)
    prompt = f"{context}\nTranskribera ordagrant och behåll elevens grammatiska fel."
    if model == "gpt-transcribe":
        prompt += (
            " Eleven talar svenska men kan blanda in ryska och engelska ord eller fraser."
            " Behåll dem på originalspråket med originalets skriftsystem."
        )
    started = time.perf_counter()
    async with httpx.AsyncClient(timeout=settings.speaker_provider_timeout_seconds) as client:
        response = await client.post(
            TRANSCRIPTION_URL,
            headers={"Authorization": f"Bearer {settings.openai_api_key}"},
            files={"file": ("turn.wav", wav, "audio/wav")},
            data={
                "model": model,
                **({"languages[]": ["sv", "ru", "en"]} if model == "gpt-transcribe" else {"language": "sv"}),
                "prompt": prompt,
                "response_format": "json",
            },
        )
    elapsed_ms = int((time.perf_counter() - started) * 1000)
    if response.status_code != 200:
        logger.warning(
            "speaker_transcription_failed status=%s request_id=%s reason=%s",
            response.status_code,
            response.headers.get("x-request-id"),
            _error_reason(response),
        )
        raise SpeechProviderError("OpenAI transcription", status_code=response.status_code)
    payload = response.json()
    text = payload.get("text") if isinstance(payload, dict) else None
    usage = payload.get("usage") if isinstance(payload, dict) else None
    return Transcription(
        text=text.strip() if isinstance(text, str) else "",
        audio_seconds=audio_seconds,
        elapsed_ms=elapsed_ms,
        request_id=response.headers.get("x-request-id"),
        raw_usage=usage if isinstance(usage, dict) else {},
        model=model,
    )


class SpeechStream:
    """An open ElevenLabs PCM stream whose first chunk has already arrived."""

    def __init__(
        self,
        client: httpx.AsyncClient,
        response: httpx.Response,
        chunks: AsyncIterator[bytes],
        first_chunk: bytes,
        first_audio_ms: int,
    ) -> None:
        self._client = client
        self._response = response
        self._chunks = chunks
        self._first_chunk = first_chunk
        self.first_audio_ms = first_audio_ms

    async def pcm_chunks(self) -> AsyncIterator[bytes]:
        """Yield 16-bit aligned PCM so clients never receive half a sample."""
        carry = b""
        pending = [self._first_chunk]
        while True:
            if pending:
                chunk = pending.pop()
            else:
                try:
                    chunk = await anext(self._chunks)
                except StopAsyncIteration:
                    break
            data = carry + chunk
            aligned = len(data) - len(data) % 2
            carry = data[aligned:]
            if aligned:
                yield data[:aligned]

    async def aclose(self) -> None:
        await self._response.aclose()
        await self._client.aclose()


async def open_speech_stream(settings: Settings, *, text: str) -> SpeechStream:
    if not settings.elevenlabs_api_key:
        raise SpeechProviderError("ElevenLabs")
    client = httpx.AsyncClient(timeout=settings.speaker_provider_timeout_seconds)
    try:
        started = time.perf_counter()
        request = client.build_request(
            "POST",
            ELEVENLABS_STREAM_URL.format(voice_id=settings.speaker_tts_voice_id),
            params={"output_format": SPEAKER_PCM_OUTPUT_FORMAT},
            headers={"xi-api-key": settings.elevenlabs_api_key},
            json={"text": text, "model_id": settings.speaker_tts_model, "language_code": "sv"},
        )
        response = await client.send(request, stream=True)
        if response.status_code != 200:
            await response.aread()
            await response.aclose()
            logger.warning(
                "speaker_tts_failed status=%s request_id=%s",
                response.status_code,
                response.headers.get("request-id"),
            )
            raise SpeechProviderError("ElevenLabs", status_code=response.status_code)
        chunks = response.aiter_bytes()
        async for chunk in chunks:
            if chunk:
                first_audio_ms = int((time.perf_counter() - started) * 1000)
                return SpeechStream(client, response, chunks, chunk, first_audio_ms)
        await response.aclose()
        raise SpeechProviderError("ElevenLabs")
    except BaseException:
        await client.aclose()
        raise


def speech_usage_event(
    settings: Settings,
    *,
    user_id: int,
    lesson_id: str,
    request_name: str,
    model: str,
    elapsed_ms: int,
    audio_seconds: float | None = None,
    characters: int | None = None,
    request_id: str | None = None,
    raw_usage: dict[str, Any] | None = None,
    request_role: str = "Speaking",
) -> dict[str, Any]:
    """Usage row for non-token speech calls, priced by `per_minute` or `per_1k_characters` overrides."""
    prices = (settings.openai_usage_price_overrides or {}).get(model)
    prices = prices if isinstance(prices, dict) else {}
    estimated_cost: float | None = None
    if audio_seconds is not None and _price(prices.get("per_minute")) is not None:
        estimated_cost = audio_seconds / 60 * float(prices["per_minute"])
        if (raw_usage or {}).get("keyterms"):
            estimated_cost *= KEYTERMS_SURCHARGE
    elif characters is not None and _price(prices.get("per_1k_characters")) is not None:
        estimated_cost = characters / 1000 * float(prices["per_1k_characters"])
    usage = dict(raw_usage or {})
    if audio_seconds is not None:
        usage["audio_seconds"] = round(audio_seconds, 3)
    if characters is not None:
        usage["characters"] = characters
    return {
        "user_id": user_id,
        "request_role": request_role,
        "request_name": request_name,
        "source_id": lesson_id,
        "model": model,
        "estimated_cost_usd": round(estimated_cost, 8) if estimated_cost is not None else None,
        "actual_cost_usd": None,
        "elapsed_ms": elapsed_ms,
        "openai_request_id": request_id,
        "created_at": datetime.now(UTC).isoformat(timespec="microseconds").replace("+00:00", "Z"),
        "raw_usage": usage,
    }


def _price(value: Any) -> float | None:
    if not isinstance(value, int | float) or isinstance(value, bool):
        return None
    price = float(value)
    return price if math.isfinite(price) and price >= 0 else None
