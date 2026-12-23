"""English translation of a lesson's Anna/Erik dialogue.

Starts in the background right after a lesson artifact is generated (in parallel with audio
generation) and stores the resulting line-by-line English translations on the artifact in SQLite
so every learner using that artifact gets instant translations.
"""

from __future__ import annotations

import asyncio
import json
import logging
import time
from typing import Any

from fastapi import HTTPException, status

from .config import REPO_ROOT, Settings
from .db import Database, LessonArtifact
from .openai_client import UsageRecorder, send_structured_request

logger = logging.getLogger(__name__)

DIALOGUE_TRANSLATION_PROMPT_PATH = REPO_ROOT / "Materials" / "Dialogue_translation_prompt.md"
DIALOGUE_TRANSLATION_PROMPT_CACHE_KEY = "svenska_dialogue_translation_v1"
DIALOGUE_TRANSLATION_PROMPT_VERSION = "dialogue_translation_v1"
MAX_LINE_CHARACTERS = 2_000

DIALOGUE_TRANSLATION_SCHEMA: dict[str, Any] = {
    "type": "json_schema",
    "name": "dialogue_translation",
    "strict": True,
    "schema": {
        "type": "object",
        "additionalProperties": False,
        "required": ["translations"],
        "properties": {
            "translations": {
                "type": "array",
                "items": {"type": "string"},
            }
        },
    },
}

# Process-local deduplication of in-flight translations, keyed by lesson_artifact_id.
_inflight_tasks: dict[str, asyncio.Task[list[str]]] = {}


def _dialogue_lines(generated_lesson: dict[str, Any]) -> list[dict[str, Any]]:
    raw = generated_lesson.get("dialogue")
    if not isinstance(raw, list):
        return []
    lines: list[dict[str, Any]] = []
    for index, entry in enumerate(raw):
        if not isinstance(entry, dict):
            continue
        speaker = str(entry.get("speaker") or "").strip()
        text = str(entry.get("text") or "").strip()
        lines.append({"index": index, "speaker": speaker, "text": text})
    return lines


async def translate_dialogue_lines(
    settings: Settings,
    *,
    user_id: int,
    lesson_id: str,
    dialogue: list[dict[str, Any]],
    usage_recorder: UsageRecorder | None,
) -> list[str]:
    if not settings.openai_api_key:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="OpenAI is not configured.",
        )
    if not dialogue:
        return []
    instructions = DIALOGUE_TRANSLATION_PROMPT_PATH.read_text(encoding="utf-8").strip()
    started = time.perf_counter()
    payload = json.dumps(dialogue, ensure_ascii=False, separators=(",", ":"))
    response = await send_structured_request(
        settings,
        request_role="Lesson",
        user_id=user_id,
        request_name="dialogue_translation",
        lesson_id=lesson_id,
        model=settings.speaker_translation_model,
        reasoning_effort=settings.speaker_translation_reasoning_effort,
        instructions=instructions,
        input_value=[{"role": "user", "content": payload}],
        schema=DIALOGUE_TRANSLATION_SCHEMA,
        max_output_tokens=4_000,
        prompt_cache_key=DIALOGUE_TRANSLATION_PROMPT_CACHE_KEY,
        prompt_version=DIALOGUE_TRANSLATION_PROMPT_VERSION,
        usage_recorder=usage_recorder,
    )
    raw_translations = response.get("translations")
    if not isinstance(raw_translations, list) or len(raw_translations) != len(dialogue):
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Dialogue translation count did not match the dialogue.",
        )
    cleaned: list[str] = []
    for item in raw_translations:
        text = " ".join(str(item).split()).strip('"“”')
        if not text:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Dialogue translation contained an empty line.",
            )
        cleaned.append(text[:MAX_LINE_CHARACTERS])
    logger.info(
        "dialogue_translation user_id=%s lesson_id=%s lines=%s model=%s llm_ms=%s",
        user_id,
        lesson_id,
        len(cleaned),
        settings.speaker_translation_model,
        int((time.perf_counter() - started) * 1000),
    )
    return cleaned


def start_artifact_dialogue_translation(
    settings: Settings,
    database: Database,
    *,
    artifact: LessonArtifact,
    user_id: int,
) -> asyncio.Task[list[str]] | None:
    """Starts (or reuses) a background translation task for an artifact if not already cached."""
    if not settings.openai_api_key:
        return None
    lines = _dialogue_lines(artifact.generated_lesson)
    if not lines:
        return None
    existing = database.get_lesson_artifact_translation(artifact.id)
    if existing is not None and len(existing) == len(lines):
        return None
    running = _inflight_tasks.get(artifact.id)
    if running is not None and not running.done():
        return running

    async def _run() -> list[str]:
        translations = await translate_dialogue_lines(
            settings,
            user_id=user_id,
            lesson_id=artifact.lesson_id,
            dialogue=lines,
            usage_recorder=database.record_openai_usage,
        )
        database.save_lesson_artifact_translation(
            artifact_id=artifact.id,
            translations=translations,
            model=settings.speaker_translation_model,
        )
        return translations

    task = asyncio.create_task(_run())
    _inflight_tasks[artifact.id] = task

    def _on_done(done: asyncio.Task[list[str]]) -> None:
        if _inflight_tasks.get(artifact.id) is done:
            _inflight_tasks.pop(artifact.id, None)
        if done.cancelled():
            return
        error = done.exception()
        if error is not None:
            logger.warning(
                "dialogue_translation_failed user_id=%s lesson_id=%s artifact_id=%s error_type=%s detail=%s",
                user_id,
                artifact.lesson_id,
                artifact.id,
                type(error).__name__,
                getattr(error, "detail", ""),
            )

    task.add_done_callback(_on_done)
    return task


async def get_or_translate_artifact_dialogue(
    settings: Settings,
    database: Database,
    *,
    artifact: LessonArtifact,
    user_id: int,
) -> list[str]:
    lines = _dialogue_lines(artifact.generated_lesson)
    if not lines:
        return []
    existing = database.get_lesson_artifact_translation(artifact.id)
    if existing is not None and len(existing) == len(lines):
        return existing
    task = start_artifact_dialogue_translation(
        settings,
        database,
        artifact=artifact,
        user_id=user_id,
    )
    if task is None:
        # Either already cached between checks or OpenAI is unconfigured.
        existing = database.get_lesson_artifact_translation(artifact.id)
        if existing is not None and len(existing) == len(lines):
            return existing
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="OpenAI is not configured.",
        )
    return await asyncio.shield(task)
