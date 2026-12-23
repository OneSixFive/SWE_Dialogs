"""English translation of a lesson's Anna/Erik dialogue and comprehension questions.

Starts in the background right after a lesson artifact is generated (in parallel with audio
generation) and stores the resulting line-by-line English translations on the artifact in SQLite
so every learner using that artifact gets instant translations.
"""

from __future__ import annotations

import asyncio
import json
import logging
import time
from dataclasses import dataclass
from typing import Any

from fastapi import HTTPException, status

from .config import REPO_ROOT, Settings
from .db import Database, LessonArtifact
from .openai_client import UsageRecorder, send_structured_request

logger = logging.getLogger(__name__)

DIALOGUE_TRANSLATION_PROMPT_PATH = REPO_ROOT / "Materials" / "Dialogue_translation_prompt.md"
DIALOGUE_TRANSLATION_PROMPT_CACHE_KEY = "svenska_dialogue_translation_v2"
DIALOGUE_TRANSLATION_PROMPT_VERSION = "dialogue_translation_v2"
MAX_LINE_CHARACTERS = 2_000

DIALOGUE_TRANSLATION_SCHEMA: dict[str, Any] = {
    "type": "json_schema",
    "name": "dialogue_translation",
    "strict": True,
    "schema": {
        "type": "object",
        "additionalProperties": False,
        "required": ["translations", "question_translations"],
        "properties": {
            "translations": {
                "type": "array",
                "items": {"type": "string"},
            },
            "question_translations": {
                "type": "array",
                "items": {"type": "string"},
            },
        },
    },
}


@dataclass(frozen=True)
class ArtifactDialogueTranslations:
    translations: list[str]
    question_translations: list[str]


# Process-local deduplication of in-flight translations, keyed by lesson_artifact_id.
_inflight_tasks: dict[str, asyncio.Task[ArtifactDialogueTranslations]] = {}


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


def _comprehension_questions(generated_lesson: dict[str, Any]) -> list[dict[str, Any]]:
    raw = generated_lesson.get("comprehension_questions")
    if not isinstance(raw, list):
        return []
    questions: list[dict[str, Any]] = []
    for index, entry in enumerate(raw):
        if not isinstance(entry, dict):
            continue
        text = str(entry.get("question_sv") or "").strip()
        questions.append({"index": index, "text": text})
    return questions


def _clean_lines(raw: Any, expected_count: int, label: str) -> list[str]:
    if not isinstance(raw, list) or len(raw) != expected_count:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=f"{label} count did not match.",
        )
    cleaned: list[str] = []
    for item in raw:
        text = " ".join(str(item).split()).strip('"“”')
        if not text:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"{label} contained an empty line.",
            )
        cleaned.append(text[:MAX_LINE_CHARACTERS])
    return cleaned


async def translate_dialogue_and_questions(
    settings: Settings,
    *,
    user_id: int,
    lesson_id: str,
    dialogue: list[dict[str, Any]],
    questions: list[dict[str, Any]],
    usage_recorder: UsageRecorder | None,
) -> ArtifactDialogueTranslations:
    if not settings.openai_api_key:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="OpenAI is not configured.",
        )
    if not dialogue and not questions:
        return ArtifactDialogueTranslations(translations=[], question_translations=[])
    instructions = DIALOGUE_TRANSLATION_PROMPT_PATH.read_text(encoding="utf-8").strip()
    started = time.perf_counter()
    payload = json.dumps(
        {"dialogue": dialogue, "comprehension_questions": questions},
        ensure_ascii=False,
        separators=(",", ":"),
    )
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
        max_output_tokens=4_500,
        prompt_cache_key=DIALOGUE_TRANSLATION_PROMPT_CACHE_KEY,
        prompt_version=DIALOGUE_TRANSLATION_PROMPT_VERSION,
        usage_recorder=usage_recorder,
    )
    translations = _clean_lines(response.get("translations"), len(dialogue), "Dialogue translation")
    question_translations = _clean_lines(
        response.get("question_translations"),
        len(questions),
        "Comprehension question translation",
    )
    logger.info(
        "dialogue_translation user_id=%s lesson_id=%s lines=%s questions=%s model=%s llm_ms=%s",
        user_id,
        lesson_id,
        len(translations),
        len(question_translations),
        settings.speaker_translation_model,
        int((time.perf_counter() - started) * 1000),
    )
    return ArtifactDialogueTranslations(
        translations=translations,
        question_translations=question_translations,
    )


def _cached_complete(
    database: Database,
    artifact_id: str,
    expected_lines: int,
    expected_questions: int,
) -> ArtifactDialogueTranslations | None:
    cached = database.get_lesson_artifact_translation(artifact_id)
    if cached is None:
        return None
    translations, question_translations = cached
    if len(translations) != expected_lines:
        return None
    if expected_questions > 0:
        if question_translations is None or len(question_translations) != expected_questions:
            return None
        return ArtifactDialogueTranslations(
            translations=translations,
            question_translations=question_translations,
        )
    return ArtifactDialogueTranslations(
        translations=translations,
        question_translations=question_translations or [],
    )


def start_artifact_dialogue_translation(
    settings: Settings,
    database: Database,
    *,
    artifact: LessonArtifact,
    user_id: int,
) -> asyncio.Task[ArtifactDialogueTranslations] | None:
    """Starts (or reuses) a background translation task for an artifact if not already cached."""
    if not settings.openai_api_key:
        return None
    lines = _dialogue_lines(artifact.generated_lesson)
    questions = _comprehension_questions(artifact.generated_lesson)
    if not lines and not questions:
        return None
    if _cached_complete(database, artifact.id, len(lines), len(questions)) is not None:
        return None
    running = _inflight_tasks.get(artifact.id)
    if running is not None and not running.done():
        return running

    async def _run() -> ArtifactDialogueTranslations:
        result = await translate_dialogue_and_questions(
            settings,
            user_id=user_id,
            lesson_id=artifact.lesson_id,
            dialogue=lines,
            questions=questions,
            usage_recorder=database.record_openai_usage,
        )
        database.save_lesson_artifact_translation(
            artifact_id=artifact.id,
            translations=result.translations,
            question_translations=result.question_translations,
            model=settings.speaker_translation_model,
        )
        return result

    task = asyncio.create_task(_run())
    _inflight_tasks[artifact.id] = task

    def _on_done(done: asyncio.Task[ArtifactDialogueTranslations]) -> None:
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
) -> ArtifactDialogueTranslations:
    lines = _dialogue_lines(artifact.generated_lesson)
    questions = _comprehension_questions(artifact.generated_lesson)
    if not lines and not questions:
        return ArtifactDialogueTranslations(translations=[], question_translations=[])
    cached = _cached_complete(database, artifact.id, len(lines), len(questions))
    if cached is not None:
        return cached
    task = start_artifact_dialogue_translation(
        settings,
        database,
        artifact=artifact,
        user_id=user_id,
    )
    if task is None:
        cached = _cached_complete(database, artifact.id, len(lines), len(questions))
        if cached is not None:
            return cached
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="OpenAI is not configured.",
        )
    return await asyncio.shield(task)
