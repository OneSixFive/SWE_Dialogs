from __future__ import annotations

import asyncio
import base64
import hashlib
import html
import json
import logging
import time as monotonic_time
from datetime import UTC, date, datetime, time, timedelta
from contextlib import asynccontextmanager, suppress
from functools import lru_cache
from pathlib import Path
from typing import Any

import httpx
from fastapi import Body, Depends, FastAPI, Header, HTTPException, Query, Response, status
from fastapi.responses import HTMLResponse, JSONResponse, StreamingResponse

from .android_auth import link_router as account_link_router, router as android_auth_router, user_summary
from .placement import guest_router as placement_guest_router, router as placement_router
from .auth import CurrentUser, get_database, get_settings, issue_session_token, require_user, verify_apple_identity_token
from .config import Settings
from .db import Database, LessonArtifact, LessonSession, LessonSessionConflict, VocabularyPracticeSession
from .evaluation_worker import evaluation_worker_loop
from .dialog_tts import dialog_voice_config_version
from .lesson_audio_worker import lesson_audio_worker_loop
from .lesson_artifacts import (
    artifact_audio_identity,
    lesson_content_hash,
    lesson_recipe,
    shared_audio_relative_path,
)
from .learning_catalog import get_learning_catalog
from .learning_service import (
    build_lesson_evaluation_snapshot,
    build_translation_lookup_evaluation_snapshot,
    select_practice_targets,
    validate_vocabulary_interaction,
    validate_vocabulary_quiz,
    vocabulary_interactor_context,
)
from .models import (
    AppleAuthRequest,
    AppleAuthResponse,
    DialogueTranslationResponse,
    LessonGenerateRequest,
    LessonArtifactResolveRequest,
    LessonArtifactResolveResponse,
    LessonArtifactSummary,
    LessonArtifactAudioSummary,
    LessonMessageRequest,
    LessonProgressResetResponse,
    LessonProgressSyncRequest,
    LessonProgressSyncResponse,
    LessonRegenerationRequest,
    LessonRegenerationResponse,
    LessonSessionResetRequest,
    LessonSessionResponse,
    LessonSessionsResponse,
    LessonSessionSummary,
    LessonSessionUpsertRequest,
    LessonAudioStatusResponse,
    UserSummary,
    VocabularyPracticeMessageRequest,
    VocabularyPracticeResponse,
    VocabularyPracticesResponse,
    VocabularyPracticeSummary,
    TranslationLookupRequest,
)
from .openai_client import (
    generate_lesson,
    generator_prompt_sources,
    generate_vocabulary_quiz,
    send_lesson_message,
    send_speaker_turn,
    send_vocabulary_message,
)
from .speaking_service import (
    SPEAKER_LEARNER_TURNS,
    InFlightSpeakingTurn,
    SpeakingContextError,
    SpeakingSessionLimitError,
    SpeakingSessionRegistry,
    SpeakingTurnError,
    TurnAudioBuffer,
    build_speaker_instructions,
    project_reference_dialogue,
    project_speaking_lesson_context,
)
from .speaking_plans import (
    SpeakingPlanGenerator,
    build_planned_speaker_instructions,
    generate_and_store_speaking_plan,
    planned_speaker_turn_note,
    speaking_plan_fingerprint,
)
from .speaking_replier import build_replier_instructions, suggest_reply
from .speaking_translation import start_tutor_translation
from .dialogue_translation import (
    get_or_translate_artifact_dialogue,
    start_artifact_dialogue_translation,
)
from .speaking_split import build_split_instructions, send_split_turn
from .speech_clients import (
    MAX_TURN_AUDIO_SECONDS,
    MIN_TURN_AUDIO_SECONDS,
    SPEAKER_PCM_SAMPLE_RATE,
    SpeechProviderError,
    open_speech_stream,
    sentence_keyterms,
    speech_usage_event,
    transcribe_learner_audio,
    wav_duration_seconds,
)


MAX_LESSON_AUDIO_BYTES = 25 * 1024 * 1024
MAX_SPEAKING_TURN_AUDIO_BYTES = 4 * 1024 * 1024
MAX_SPEAKER_TEXT_CHARACTERS = 1_200
# The app drops the opening turn after 90 s without data; leave room for the Speaker reply and first TTS audio.
SPEAKING_PLAN_WAIT_SECONDS = 82.0
# Rough Speaker reply plus first TTS audio for the opening, added to the start's wait estimate.
SPEAKING_OPENING_EXPECTED_SECONDS = 4.0
# Used for the wait estimate until a plan generation has been recorded.
SPEAKING_PLAN_DEFAULT_EXPECTED_SECONDS = 40.0
# Used for the lesson loading estimates until jobs have been recorded.
LESSON_TEXT_DEFAULT_EXPECTED_SECONDS = 25.0
LESSON_AUDIO_DEFAULT_EXPECTED_SECONDS = 65.0
LESSON_AUDIO_ESTIMATE_MARGIN_SECONDS = 5.0
logger = logging.getLogger("uvicorn.error")


def _artifact_audio_target(settings: Settings, database: Database, artifact: LessonArtifact) -> tuple[str, str, str]:
    """(dialogue_hash, content_hash, audio_recipe_fingerprint) that this artifact's audio lives under.

    Audio an artifact already has is kept: its newest stored file wins, so changing the TTS provider, model or
    voices never regenerates existing lessons. The current recipe applies only to artifacts with no audio yet.
    """
    dialogue_hash, content_hash, recipe = artifact_audio_identity(settings, artifact.generated_lesson)
    for audio in database.list_artifact_audio(lesson_artifact_id=artifact.id):
        file_path = _artifact_audio_file_path(
            settings, content_hash=audio.content_hash, relative_path=audio.relative_file_path
        )
        if file_path.is_file():
            return dialogue_hash, audio.content_hash, audio.audio_recipe_fingerprint
    return dialogue_hash, content_hash, recipe.fingerprint


def _artifact_audio_file_path(settings: Settings, *, content_hash: str, relative_path: str) -> Path:
    expected = shared_audio_relative_path(content_hash)
    if Path(relative_path) != expected:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson audio metadata is invalid.")
    root = settings.shared_audio_directory or (settings.database_path.parent / "shared_lesson_audio")
    return root / expected


speaking_sessions = SpeakingSessionRegistry()
speaking_plan_generator = SpeakingPlanGenerator()
# Speaker modes that build on the stored per-lesson speaking plan.
PLAN_SPEAKER_MODES = {"planned", "split"}
USAGE_DASHBOARD_ROLES = (
    "Generator",
    "Interactor",
    "Vocabulary Quiz",
    "Vocabulary Interactor",
    "Evaluator",
    "Speaking",
    "SpeakingPlan",
    "Level Assessor",
)


@asynccontextmanager
async def lifespan(_: FastAPI):
    workers: list[asyncio.Task[None]] = []
    try:
        settings = get_settings()
        database = get_database()
        if settings.evaluation_worker_enabled:
            workers.append(asyncio.create_task(evaluation_worker_loop(database, settings)))
        if settings.lesson_audio_worker_enabled:
            workers.append(asyncio.create_task(lesson_audio_worker_loop(database, settings)))
    except RuntimeError:
        # Local contract tests can construct the app without production secrets.
        workers = []
    try:
        yield
    finally:
        for worker in workers:
            worker.cancel()
        for worker in workers:
            with suppress(asyncio.CancelledError):
                await worker


app = FastAPI(title="Svenska Backend", version="0.2.0", lifespan=lifespan)
app.include_router(android_auth_router)
app.include_router(account_link_router)
app.include_router(placement_guest_router)
app.include_router(placement_router)


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok", "service": "svenska-backend"}


_PRIVACY_POLICY_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Jaha — Privacy Policy</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 20px; line-height: 1.6; color: #1c1917; background: #faf8f4; }
    h1, h2 { color: #1c1917; }
    h1 { margin-bottom: 4px; }
    .meta { color: #57534e; font-size: 0.95rem; margin-bottom: 28px; }
    a { color: #2f5d50; }
  </style>
</head>
<body>
  <h1>Jaha — Privacy Policy</h1>
  <p class="meta">Last updated: December 16, 2026 &middot; App: Jaha (<code>se.jaha.android</code>)</p>

  <h2>1. Overview</h2>
  <p>Jaha is a Swedish language learning app developed by Jaha App. This policy explains what data we collect, how we use it, and how you can request deletion of your data.</p>

  <h2>2. Data We Collect</h2>
  <ul>
    <li><strong>Account information (optional):</strong> You can use Jaha as a guest without signing in. If you choose to sign in with Google or Apple, we store your name, email address, and provider identifier to sync your progress across devices.</li>
    <li><strong>Learning progress and text input:</strong> Lesson completions, vocabulary practice, placement answers, and text messages you send to the Swedish tutor are stored on our server to provide the service.</li>
    <li><strong>Voice audio (Speaking practice):</strong> When you use Speaking practice, audio recorded through your microphone is transmitted over HTTPS to transcribe your speech and generate tutor responses. Audio is used only to deliver the interactive speaking session and is not sold or used for advertising.</li>
  </ul>

  <h2>3. How We Use and Share Data</h2>
  <p>We use your data solely to operate and improve Jaha's lessons, speech transcription, and AI tutor features. To generate tutor responses and process speech, text and audio inputs are sent securely to our AI and speech service providers (such as OpenAI, Anthropic, and ElevenLabs) strictly as service processors. We do not sell personal data and we do not show third-party ads.</p>

  <h2>4. Data Security</h2>
  <p>All communication between the Jaha app and our backend servers is encrypted in transit using HTTPS/TLS.</p>

  <h2>5. Data Deletion</h2>
  <p>You may request deletion of your account and all associated learning data at any time by emailing <a href="mailto:jaha.support@gmail.com">jaha.support@gmail.com</a> from the email address linked to your account (or including your account email). We will delete your data within 30 days and confirm by email.</p>

  <h2>6. Children's Privacy</h2>
  <p>Jaha is intended for general audiences aged 13 and older and is not directed at children under 13.</p>

  <h2>7. Contact</h2>
  <p>If you have any questions about this privacy policy, contact us at <a href="mailto:jaha.support@gmail.com">jaha.support@gmail.com</a>.</p>
</body>
</html>
"""


_HOME_PAGE_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Jaha — Swedish Language Learning</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 20px; line-height: 1.6; color: #1c1917; background: #faf8f4; }
    h1 { margin-bottom: 6px; }
    .meta { color: #57534e; font-size: 0.95rem; margin-bottom: 24px; }
    a { color: #2f5d50; }
  </style>
</head>
<body>
  <h1>Jaha</h1>
  <p class="meta">Swedish language learning with structured A2&ndash;B2 dialogues, audio lessons, and AI speaking practice.</p>
  <p>Jaha helps adult learners from A2 to B2 build real fluency in Swedish through daily lessons, natural spoken dialogues, vocabulary practice, and interactive speaking sessions on iOS and Android.</p>
  <p><a href="/privacy">Privacy Policy</a> &middot; Contact: <a href="mailto:jaha.support@gmail.com">jaha.support@gmail.com</a></p>
</body>
</html>
"""


@app.get("/", response_class=HTMLResponse)
async def home_page() -> HTMLResponse:
    return HTMLResponse(_HOME_PAGE_HTML)


@app.get("/privacy", response_class=HTMLResponse)
async def privacy_policy() -> HTMLResponse:
    return HTMLResponse(_PRIVACY_POLICY_HTML)


def require_usage_dashboard_token(
    token: str | None = Query(default=None),
    x_dashboard_token: str | None = Header(default=None, alias="X-Dashboard-Token"),
    settings: Settings = Depends(get_settings),
) -> None:
    expected = settings.usage_dashboard_token
    if not expected:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Usage dashboard is disabled.")
    supplied = token or x_dashboard_token
    if supplied != expected:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid dashboard token.")


@app.get("/admin/usage", response_class=HTMLResponse)
async def usage_dashboard(_: None = Depends(require_usage_dashboard_token)) -> HTMLResponse:
    return HTMLResponse(_usage_dashboard_html())


@app.get("/admin/usage/data")
async def usage_dashboard_data(
    start: str | None = None,
    end: str | None = None,
    role: list[str] = Query(default=[]),
    _: None = Depends(require_usage_dashboard_token),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> dict:
    start_dt, end_dt = _usage_period(start, end)
    summary = database.usage_dashboard_summary(
        start_time=_dashboard_iso(start_dt),
        end_time=_dashboard_iso(end_dt),
        roles=role,
    )
    actual_cost = await _openai_org_actual_cost_usd(settings, start_dt, end_dt)
    payload = {
        "start_time": summary.start_time,
        "end_time": summary.end_time,
        "roles": summary.roles,
        "totals": summary.totals,
        "users": summary.users,
        "user_models": summary.user_models,
        "role_totals": summary.role_totals,
        "events": summary.events,
        "openai_org_actual_cost_usd": actual_cost,
        "available_roles": list(USAGE_DASHBOARD_ROLES),
    }
    return payload


@app.get("/admin/audio/metrics")
async def lesson_audio_metrics(
    _: None = Depends(require_usage_dashboard_token),
    database: Database = Depends(get_database),
) -> dict:
    return database.lesson_audio_metrics()


@app.post("/auth/apple", response_model=AppleAuthResponse)
async def auth_apple(
    request: AppleAuthRequest,
    settings: Settings = Depends(get_settings),
    database: Database = Depends(get_database),
) -> AppleAuthResponse:
    claims = verify_apple_identity_token(request.id_token, request.nonce, settings)
    user = database.find_or_create_user(
        apple_sub=str(claims["sub"]),
        email=claims.get("email"),
    )
    session_token = issue_session_token(str(claims["sub"]), settings)
    return AppleAuthResponse(
        session_token=session_token,
        user=user_summary(database, user),
    )


@app.get("/me", response_model=UserSummary)
async def me(current_user: CurrentUser = Depends(require_user), database: Database = Depends(get_database)) -> UserSummary:
    user = database.find_user_by_apple_sub(current_user.apple_sub)
    if user is None:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Unknown session user.")
    return user_summary(database, user)


@app.get("/curriculum")
def get_curriculum(
    if_none_match: str | None = Header(default=None, alias="If-None-Match"),
    current_user: CurrentUser = Depends(require_user),
) -> Response:
    """Serves the combined lesson briefs from `Materials/Lessons` to the apps.

    The apps cache the body and send its ETag back, so an unchanged curriculum
    costs a 304. The catalog is loaded once per process: restart
    `svenska-api.service` after editing lesson briefs.
    """
    body, etag = _curriculum_document()
    headers = {"ETag": etag, "Cache-Control": "no-cache"}
    if if_none_match == etag:
        return Response(status_code=status.HTTP_304_NOT_MODIFIED, headers=headers)
    return Response(content=body, media_type="application/json", headers=headers)


@lru_cache(maxsize=1)
def _curriculum_document() -> tuple[bytes, str]:
    lessons = [lesson.payload for lesson in get_learning_catalog().lessons]
    document = {
        "schema_version": 1,
        "generated_from": "Materials/Lessons",
        "lesson_count": len(lessons),
        "lessons": lessons,
    }
    body = json.dumps(document, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return body, f'"{hashlib.sha256(body).hexdigest()}"'


@app.get("/me/lesson-sessions", response_model=LessonSessionsResponse)
async def list_lesson_sessions(
    summary_only: bool = True,
    updated_after: str | None = None,
    limit: int = 500,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonSessionsResponse:
    bounded_limit = min(max(limit, 1), 1000)
    rows = database.list_lesson_sessions(
        user_id=current_user.user_id,
        updated_after=updated_after,
        limit=bounded_limit,
    )
    sessions = [
        (_lesson_session_summary(row) if summary_only else _lesson_session_response(row)).model_dump(by_alias=True)
        for row in rows
    ]
    return LessonSessionsResponse(sessions=sessions)


@app.post("/me/lesson-progress/sync", response_model=LessonProgressSyncResponse)
async def sync_lesson_progress(
    request: LessonProgressSyncRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonProgressSyncResponse:
    catalog = get_learning_catalog()
    completed_ids = set(request.completed_lesson_ids)
    unknown_ids = sorted(completed_ids - set(catalog.lessons_by_id))
    if unknown_ids:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=f"Unknown lesson IDs: {', '.join(unknown_ids[:5])}",
        )

    completed_count = database.sync_completed_lesson_ids(
        user_id=current_user.user_id,
        lesson_ids=completed_ids,
    )
    progression = catalog.progression(database.completed_lesson_ids(user_id=current_user.user_id))
    return LessonProgressSyncResponse(
        completed_count=completed_count,
        course_level=str(progression["course_level"]),
        stage_number=int(progression["stage_number"]),
        current_lesson_id=str(progression["current_lesson_id"]),
    )


@app.post("/me/lesson-progress/mark-completed", response_model=LessonProgressSyncResponse)
async def mark_lessons_completed(
    request: LessonProgressSyncRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonProgressSyncResponse:
    catalog = get_learning_catalog()
    lesson_ids = list(request.completed_lesson_ids)
    unknown_ids = sorted(set(lesson_ids) - set(catalog.lessons_by_id))
    if unknown_ids:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=f"Unknown lesson IDs: {', '.join(unknown_ids[:5])}",
        )

    database.mark_lessons_completed_by_placement(
        user_id=current_user.user_id,
        lesson_ids=lesson_ids,
    )
    completed = database.completed_lesson_ids(user_id=current_user.user_id)
    progression = catalog.progression(completed)
    return LessonProgressSyncResponse(
        completed_count=len(completed),
        course_level=str(progression["course_level"]),
        stage_number=int(progression["stage_number"]),
        current_lesson_id=str(progression["current_lesson_id"]),
    )


@app.post("/me/lesson-progress/reset-completed", response_model=LessonProgressResetResponse)
async def reset_completed_lessons(
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonProgressResetResponse:
    catalog = get_learning_catalog()
    reset_count = database.reset_completed_lessons(user_id=current_user.user_id)
    progression = catalog.progression(database.completed_lesson_ids(user_id=current_user.user_id))
    return LessonProgressResetResponse(
        reset_count=reset_count,
        course_level=str(progression["course_level"]),
        stage_number=int(progression["stage_number"]),
        current_lesson_id=str(progression["current_lesson_id"]),
    )


@app.get("/me/lesson-sessions/{lesson_id}", response_model=LessonSessionResponse)
async def get_lesson_session(
    lesson_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonSessionResponse:
    row = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Lesson session not found.")
    return _lesson_session_response(row)


@app.post("/me/lesson-sessions/{lesson_id}/speaking/sessions", status_code=status.HTTP_201_CREATED)
async def start_speaking_session(
    lesson_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    if not settings.elevenlabs_api_key:
        logger.warning("speaking_unavailable reason=missing_elevenlabs_api_key")
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Speaking practice is temporarily unavailable.",
        )
    lesson = get_learning_catalog().lesson(lesson_id)
    if lesson is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
    session = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
    if session is None or session.generated_lesson is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Generate and synchronize this lesson before starting Speaking practice.",
        )
    # "split" also builds on the stored per-lesson plan; only its turn pipeline differs.
    planned = settings.speaker_mode in PLAN_SPEAKER_MODES
    split = settings.speaker_mode == "split"
    plan_fingerprint: str | None = None
    try:
        scenario = project_speaking_lesson_context(lesson)["scenario"]
        replier_instructions = ""
        if planned:
            plan_fingerprint = speaking_plan_fingerprint(lesson, settings)
            plan = database.get_speaking_plan(lesson_id=lesson_id, recipe_fingerprint=plan_fingerprint)
            instructions = _plan_instructions(plan, lesson, split=split) if plan is not None else ""
            if plan is not None:
                replier_instructions = build_replier_instructions(lesson, plan)
        else:
            instructions = build_speaker_instructions(lesson, session.generated_lesson)
            replier_instructions = build_replier_instructions(lesson, None)
    except (SpeakingContextError, OSError) as error:
        logger.warning(
            "speaking_context_invalid user_id=%s lesson_id=%s error_type=%s",
            current_user.user_id,
            lesson_id,
            type(error).__name__,
        )
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Stored lesson content is invalid.") from error

    try:
        lease = speaking_sessions.begin(
            current_user.user_id,
            lesson_id=lesson_id,
            instructions=instructions,
            transcription_context=f"Samtalsövning: {scenario}",
            timeout_seconds=settings.speaking_session_timeout_seconds,
            planned=planned,
            split=split,
            cooldown_seconds=settings.speaking_start_cooldown_seconds,
            window_seconds=settings.speaking_start_window_seconds,
            max_starts_per_window=settings.speaking_max_starts_per_window,
            replace_active=True,
        )
    except SpeakingSessionLimitError as error:
        raise HTTPException(
            status_code=error.status_code,
            detail=str(error),
            headers={"Retry-After": str(error.retry_after_seconds)},
        ) from error
    speaking_sessions.set_replier_instructions(lease.session_id, replier_instructions)
    plan_source = "none"
    expected_wait_seconds = SPEAKING_OPENING_EXPECTED_SECONDS
    if planned:
        plan_source = "stored"
        if not instructions:
            # No learner has a plan for this lesson yet: generate it now; the opening turn waits for it.
            plan_source = "generating"
            typical = _median_seconds(
                database.recent_request_seconds(request_role="SpeakingPlan"),
                default=SPEAKING_PLAN_DEFAULT_EXPECTED_SECONDS,
            )
            # Another learner may already have started this lesson's plan.
            expected_wait_seconds += max(typical - speaking_plan_generator.running_seconds(plan_fingerprint), 3.0)
            speaking_sessions.attach_pending_plan(
                lease.session_id,
                _ensure_speaking_plan(
                    settings,
                    database=database,
                    lesson=lesson,
                    fingerprint=plan_fingerprint,
                    user_id=current_user.user_id,
                ),
            )
    logger.info(
        "speaking_session_started user_id=%s lesson_id=%s session_id=%s mode=%s plan=%s",
        current_user.user_id,
        lesson_id,
        lease.session_id,
        settings.speaker_mode,
        plan_source,
    )
    return JSONResponse(
        status_code=status.HTTP_201_CREATED,
        content={
            "session_id": lease.session_id,
            "timeout_seconds": settings.speaking_session_timeout_seconds,
            "expected_wait_seconds": round(expected_wait_seconds),
        },
        headers={"Cache-Control": "no-store"},
    )


def _ensure_speaking_plan(
    settings: Settings,
    *,
    database: Database,
    lesson: Any,
    fingerprint: str,
    user_id: int,
) -> asyncio.Task[dict[str, Any]]:
    return speaking_plan_generator.ensure(
        fingerprint,
        lambda: generate_and_store_speaking_plan(
            settings,
            database=database,
            lesson=lesson,
            fingerprint=fingerprint,
            user_id=user_id,
        ),
    )


def _planned_speaking_lesson(lesson_id: str, settings: Settings) -> tuple[Any, str]:
    if settings.speaker_mode not in PLAN_SPEAKER_MODES:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Speaking plans are not in use.")
    lesson = get_learning_catalog().lesson(lesson_id)
    if lesson is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
    return lesson, speaking_plan_fingerprint(lesson, settings)


@app.get("/me/lesson-sessions/{lesson_id}/speaking/plan")
def get_speaking_plan_status(
    lesson_id: str,
    _: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    """Whether the creator model has already written this lesson's plan (so the app can offer to recreate it)."""
    exists = False
    generating = False
    if settings.speaker_mode in PLAN_SPEAKER_MODES:
        lesson, fingerprint = _planned_speaking_lesson(lesson_id, settings)
        exists = database.get_speaking_plan(lesson_id=lesson.lesson_id, recipe_fingerprint=fingerprint) is not None
        generating = speaking_plan_generator.is_running(fingerprint)
    return JSONResponse(
        content={"exists": exists, "generating": generating},
        headers={"Cache-Control": "no-store"},
    )


@app.post("/me/lesson-sessions/{lesson_id}/speaking/plan/regenerate", status_code=status.HTTP_202_ACCEPTED)
async def regenerate_speaking_plan(
    lesson_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    """Drop the lesson's stored plan and write a new one in the background; the next start waits for it."""
    lesson, fingerprint = _planned_speaking_lesson(lesson_id, settings)
    if not speaking_plan_generator.is_running(fingerprint):
        database.delete_speaking_plan(lesson_id=lesson.lesson_id, recipe_fingerprint=fingerprint)
        _ensure_speaking_plan(
            settings,
            database=database,
            lesson=lesson,
            fingerprint=fingerprint,
            user_id=current_user.user_id,
        )
    logger.info(
        "speaking_plan_regenerate user_id=%s lesson_id=%s fingerprint=%s",
        current_user.user_id,
        lesson_id,
        fingerprint[:12],
    )
    return JSONResponse(
        status_code=status.HTTP_202_ACCEPTED,
        content={"generating": True},
        headers={"Cache-Control": "no-store"},
    )


def _median_seconds(values: list[float], *, default: float) -> float:
    return _percentile_seconds(values, 0.5, default=default)


def _percentile_seconds(values: list[float], fraction: float, *, default: float) -> float:
    ordered = sorted(values)
    return ordered[round(fraction * (len(ordered) - 1))] if ordered else default


@app.get("/me/loading-estimates")
def loading_estimates(
    _: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> JSONResponse:
    """Typical waits for the app's loading strips, from the latest recorded lesson jobs."""
    return JSONResponse(
        content={
            "lesson_text_seconds": round(
                _median_seconds(
                    database.recent_job_seconds(job_table="lesson_generation_jobs"),
                    default=LESSON_TEXT_DEFAULT_EXPECTED_SECONDS,
                )
            ),
            # Audio times vary widely (35-65 s), so aim past the slowest recent job:
            # a strip that finishes early beats one stuck full.
            "lesson_audio_seconds": round(
                _percentile_seconds(
                    database.recent_job_seconds(job_table="artifact_audio_jobs", limit=8),
                    1.0,
                    default=LESSON_AUDIO_DEFAULT_EXPECTED_SECONDS,
                )
                + LESSON_AUDIO_ESTIMATE_MARGIN_SECONDS
            ),
        },
        headers={"Cache-Control": "no-store"},
    )


def _plan_instructions(plan: dict[str, Any], lesson: Any, *, split: bool) -> str:
    return build_split_instructions(plan, lesson) if split else build_planned_speaker_instructions(plan, lesson)


async def _await_speaking_plan(pending_plan: asyncio.Task[dict[str, Any]], lesson: Any) -> dict[str, Any]:
    try:
        # Shielded: a slow plan keeps generating for the next start even if this request gives up.
        plan = await asyncio.wait_for(asyncio.shield(pending_plan), timeout=SPEAKING_PLAN_WAIT_SECONDS)
    except asyncio.TimeoutError as error:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="The speaking practice is still being prepared. Please try again in a moment.",
        ) from error
    except HTTPException:
        raise
    except Exception as error:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="The speaking practice could not be prepared.",
        ) from error
    return plan


def _normalize_speaking_turn_id(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip()
    if not cleaned:
        return None
    if len(cleaned) > 128:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="X-Speaking-Turn-Id must be at most 128 characters.",
        )
    return cleaned


async def _stream_turn_buffer(turn_buffer: TurnAudioBuffer):
    yield _ndjson_line(
        {
            "type": "turn",
            "turn_number": turn_buffer.turn_number,
            "transcript": turn_buffer.transcript,
            "say": turn_buffer.say,
            "practice_complete": turn_buffer.practice_complete,
            "sample_rate": turn_buffer.sample_rate,
        }
    )
    index = 0
    while True:
        async with turn_buffer.condition:
            while index >= len(turn_buffer.pcm_chunks) and not turn_buffer.finished:
                await turn_buffer.condition.wait()
            pending = turn_buffer.pcm_chunks[index:]
            index += len(pending)
            finished = turn_buffer.finished
            error_detail = turn_buffer.error_detail
        for chunk in pending:
            yield _ndjson_line({"type": "audio", "pcm": base64.b64encode(chunk).decode("ascii")})
        if finished:
            if error_detail is not None:
                yield _ndjson_line({"type": "error", "detail": error_detail})
            else:
                yield _ndjson_line({"type": "done"})
            break


def _speaking_turn_streaming_response(turn_buffer: TurnAudioBuffer) -> StreamingResponse:
    return StreamingResponse(
        _stream_turn_buffer(turn_buffer),
        media_type="application/x-ndjson",
        headers={"Cache-Control": "no-store"},
    )


async def _await_in_flight_turn_stream(in_flight: InFlightSpeakingTurn) -> StreamingResponse:
    await in_flight.ready.wait()
    if in_flight.stream_buffer is not None:
        return _speaking_turn_streaming_response(in_flight.stream_buffer)
    raise HTTPException(
        status_code=in_flight.error_status or status.HTTP_502_BAD_GATEWAY,
        detail=in_flight.error_detail or "The speaking turn failed.",
    )


async def _drain_tts_stream(
    *,
    stream: Any,
    turn_buffer: TurnAudioBuffer,
    settings: Settings,
    database: Database,
    user_id: int,
    lesson_id: str,
    session_id: str,
    say: str,
    completed: bool,
) -> None:
    started_streaming = monotonic_time.perf_counter()
    error_detail: str | None = None
    try:
        async for chunk in stream.pcm_chunks():
            if not chunk:
                continue
            async with turn_buffer.condition:
                turn_buffer.pcm_chunks.append(chunk)
                turn_buffer.condition.notify_all()
    except asyncio.CancelledError:
        error_detail = "The tutor audio was interrupted."
        raise
    except Exception as error:
        logger.warning(
            "speaking_turn_stream_failed user_id=%s lesson_id=%s session_id=%s error_type=%s",
            user_id,
            lesson_id,
            session_id,
            type(error).__name__,
        )
        error_detail = "The tutor audio was interrupted."
    finally:
        try:
            await stream.aclose()
        finally:
            database.record_openai_usage(
                speech_usage_event(
                    settings,
                    user_id=user_id,
                    lesson_id=lesson_id,
                    request_name="speaker_tts",
                    model=settings.speaker_tts_model,
                    elapsed_ms=stream.first_audio_ms
                    + int((monotonic_time.perf_counter() - started_streaming) * 1000),
                    characters=len(say),
                )
            )
            speaking_sessions.release_turn(session_id)
            if completed and error_detail is None:
                speaking_sessions.detach_active_on_completion(user_id, lesson_id, session_id)
            async with turn_buffer.condition:
                turn_buffer.error_detail = error_detail
                turn_buffer.finished = True
                turn_buffer.condition.notify_all()


@app.get("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}")
def get_speaking_session_status(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
) -> JSONResponse:
    """Snapshot of a live or recently completed Speaking session for foreground recovery."""
    try:
        lease, conversation, remaining_seconds = speaking_sessions.snapshot(
            current_user.user_id, lesson_id, session_id
        )
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error

    if conversation.completed:
        session_status = "completed"
    elif conversation.turn_in_progress:
        session_status = "turn_in_progress"
    elif conversation.pending_plan is not None and not conversation.pending_plan.done():
        session_status = "preparing_plan"
    else:
        session_status = "awaiting_learner"

    latest = conversation.latest_turn_stream
    tutor_lines = [m["content"] for m in conversation.messages if m["role"] == "assistant"]
    latest_tutor_text = latest.say if latest is not None else (tutor_lines[-1] if tutor_lines else None)
    has_latest_audio = bool(latest is not None and (latest.pcm_chunks or not latest.finished))
    return JSONResponse(
        content={
            "session_id": lease.session_id,
            "status": session_status,
            "turn_number": conversation.turn_number,
            "latest_client_turn_id": latest.client_turn_id if latest is not None else None,
            "latest_tutor_text": latest_tutor_text,
            "has_latest_audio": has_latest_audio,
            "practice_complete": conversation.completed,
            "remaining_seconds": remaining_seconds,
        },
        headers={"Cache-Control": "no-store"},
    )


@app.get("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns/latest")
async def get_latest_speaking_turn(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
) -> Response:
    """Attach to an in-flight turn or replay the latest committed tutor turn as NDJSON."""
    try:
        in_flight, latest = speaking_sessions.latest_turn_state(
            current_user.user_id, lesson_id, session_id
        )
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error

    if in_flight is not None:
        return await _await_in_flight_turn_stream(in_flight)
    if latest is not None:
        return _speaking_turn_streaming_response(latest)
    return Response(status_code=status.HTTP_204_NO_CONTENT, headers={"Cache-Control": "no-store"})


@app.post("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns")
async def create_speaking_turn(
    lesson_id: str,
    session_id: str,
    audio: bytes = Body(default=b"", media_type="audio/wav"),
    content_type: str | None = Header(default=None, alias="Content-Type"),
    speaking_turn_id: str | None = Header(default=None, alias="X-Speaking-Turn-Id"),
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> StreamingResponse:
    """Run one Speaker turn: transcribe the learner, ask the Speaker, then stream its speech as NDJSON."""
    client_turn_id = _normalize_speaking_turn_id(speaking_turn_id)
    try:
        action, conversation, in_flight, replay_buffer = speaking_sessions.claim_or_attach_turn(
            current_user.user_id,
            lesson_id,
            session_id,
            client_turn_id=client_turn_id,
            is_opening_request=not audio,
        )
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error

    if action == "replay" and replay_buffer is not None:
        return _speaking_turn_streaming_response(replay_buffer)
    if action == "attach" and in_flight is not None:
        return await _await_in_flight_turn_stream(in_flight)
    assert in_flight is not None

    timings: dict[str, int] = {}
    translation: asyncio.Task[str] | None = None
    try:
        if conversation.pending_plan is not None:
            lesson = get_learning_catalog().lesson(lesson_id)
            if lesson is None:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
            plan = await _await_speaking_plan(conversation.pending_plan, lesson)
            conversation.instructions = _plan_instructions(plan, lesson, split=conversation.split)
            conversation.pending_plan = None
            try:
                conversation.replier_instructions = build_replier_instructions(lesson, plan)
            except (SpeakingContextError, OSError) as error:
                # The hint key then answers 409; the practice itself goes on.
                logger.warning("speaking_replier_unavailable lesson_id=%s error_type=%s", lesson_id, type(error).__name__)
        transcript: str | None = None
        if conversation.is_opening:
            if audio:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail="The opening turn takes no audio.",
                )
        else:
            if not content_type or content_type.split(";", 1)[0].strip().lower() != "audio/wav":
                raise HTTPException(status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE, detail="Expected audio/wav.")
            if len(audio) > MAX_SPEAKING_TURN_AUDIO_BYTES:
                raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="Recording is too long.")
            try:
                audio_seconds = wav_duration_seconds(audio)
            except ValueError as error:
                raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(error)) from error
            if audio_seconds < MIN_TURN_AUDIO_SECONDS:
                raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Recording is too short.")
            if audio_seconds > MAX_TURN_AUDIO_SECONDS:
                raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="Recording is too long.")
            # On a correction repeat the learner says a known sentence: bias Scribe towards its words.
            keyterms = (
                sentence_keyterms(conversation.pending_sentence) if conversation.correction_pending else []
            )
            transcription = await transcribe_learner_audio(
                settings,
                wav=audio,
                context=conversation.transcription_context,
                keyterms=keyterms,
            )
            timings["stt_ms"] = transcription.elapsed_ms
            if keyterms:
                logger.info(
                    "speaker_transcription_keyterms session_id=%s model=%s keyterms=%s transcript=%r",
                    session_id,
                    transcription.model,
                    keyterms,
                    transcription.text,
                )
            database.record_openai_usage(
                speech_usage_event(
                    settings,
                    user_id=current_user.user_id,
                    lesson_id=lesson_id,
                    request_name="speaker_transcription",
                    model=transcription.model,
                    elapsed_ms=transcription.elapsed_ms,
                    audio_seconds=transcription.audio_seconds,
                    request_id=transcription.request_id,
                    raw_usage=transcription.raw_usage,
                )
            )
            if not transcription.text:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail="Inget tal hördes. Försök igen.",
                )
            transcript = transcription.text[:MAX_SPEAKER_TEXT_CHARACTERS]

        started = monotonic_time.perf_counter()
        if conversation.split:
            split_lesson = get_learning_catalog().lesson(lesson_id)
            if split_lesson is None:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
            reply = await send_split_turn(
                settings,
                user_id=current_user.user_id,
                lesson=split_lesson,
                conversation=conversation,
                transcript=transcript,
                usage_recorder=database.record_openai_usage,
            )
        else:
            reply = await send_speaker_turn(
                settings,
                user_id=current_user.user_id,
                lesson_id=lesson_id,
                instructions=conversation.instructions,
                prior_messages=list(conversation.messages),
                prior_provider_messages=list(conversation.provider_messages),
                speaker_state=conversation.state(),
                latest_learner_transcript=transcript,
                turn_note=planned_speaker_turn_note() if conversation.planned and transcript is not None else None,
                usage_recorder=database.record_openai_usage,
            )
        timings["llm_ms"] = int((monotonic_time.perf_counter() - started) * 1000)
        provider_messages = reply.pop("provider_messages", None)
        say = str(reply.get("say") or "").strip()
        learner_turn = "opening" if conversation.is_opening else str(reply.get("learner_turn"))
        correcting = reply.get("correcting") is True and not conversation.is_opening
        if not say or len(say) > MAX_SPEAKER_TEXT_CHARACTERS or learner_turn not in SPEAKER_LEARNER_TURNS:
            raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail="The tutor reply was invalid.")

        # Translated while the reply is spoken, so the translate key usually finds it ready.
        translation = start_tutor_translation(
            settings,
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            text=say,
            usage_recorder=database.record_openai_usage,
        )
        stream = await open_speech_stream(settings, text=say)
        timings["tts_first_audio_ms"] = stream.first_audio_ms
    except SpeechProviderError as error:
        if translation is not None:
            translation.cancel()
        in_flight.error_status = status.HTTP_502_BAD_GATEWAY
        in_flight.error_detail = "The speech service failed. Please try again."
        in_flight.ready.set()
        speaking_sessions.release_turn(session_id)
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="The speech service failed. Please try again.",
        ) from error
    except HTTPException as error:
        if translation is not None:
            translation.cancel()
        in_flight.error_status = error.status_code
        in_flight.error_detail = str(error.detail)
        in_flight.ready.set()
        speaking_sessions.release_turn(session_id)
        raise
    except BaseException:
        if translation is not None:
            translation.cancel()
        in_flight.error_status = status.HTTP_500_INTERNAL_SERVER_ERROR
        in_flight.error_detail = "The speaking turn failed."
        in_flight.ready.set()
        speaking_sessions.release_turn(session_id)
        raise

    # The turn is committed only once the learner is certain to hear the reply.
    turn_index = sum(1 for message in conversation.messages if message["role"] == "assistant")
    conversation.apply_turn(
        transcript=transcript,
        learner_turn=learner_turn,
        correcting=correcting,
        say=say,
        provider_messages=provider_messages,
        requested_sentence=reply.get("requested_sentence"),
        misheard=reply.get("misheard") is True,
    )
    if conversation.tutor_translation is not None:
        conversation.tutor_translation[1].cancel()
    conversation.tutor_translation = (turn_index + 1, translation)
    completed = conversation.completed
    database.record_speaking_turn(
        user_id=current_user.user_id,
        lesson_id=lesson_id,
        session_id=session_id,
        turn_index=turn_index,
        learner_transcript=transcript,
        learner_turn=learner_turn,
        correcting=correcting,
        speaker_text=say,
        counted_replies=conversation.counted_replies,
        completed=completed,
    )
    logger.info(
        "speaking_turn user_id=%s lesson_id=%s session_id=%s turn=%s learner_turn=%s correcting=%s "
        "counted=%s completed=%s stt_ms=%s llm_ms=%s tts_first_audio_ms=%s",
        current_user.user_id,
        lesson_id,
        session_id,
        turn_index,
        learner_turn,
        correcting,
        conversation.counted_replies,
        completed,
        timings.get("stt_ms"),
        timings.get("llm_ms"),
        timings.get("tts_first_audio_ms"),
    )

    previous_stream = conversation.latest_turn_stream
    if previous_stream is not None and previous_stream.drain_task is not None and not previous_stream.drain_task.done():
        previous_stream.drain_task.cancel()

    turn_buffer = TurnAudioBuffer(
        turn_number=conversation.turn_number,
        client_turn_id=client_turn_id,
        transcript=transcript,
        say=say,
        practice_complete=completed,
        sample_rate=SPEAKER_PCM_SAMPLE_RATE,
    )
    conversation.latest_turn_stream = turn_buffer
    in_flight.stream_buffer = turn_buffer
    in_flight.ready.set()
    turn_buffer.drain_task = asyncio.create_task(
        _drain_tts_stream(
            stream=stream,
            turn_buffer=turn_buffer,
            settings=settings,
            database=database,
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            session_id=session_id,
            say=say,
            completed=completed,
        )
    )
    return _speaking_turn_streaming_response(turn_buffer)


@app.post("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/reply-hint")
async def create_speaking_reply_hint(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    """The Replier: a reply the learner could give to the tutor's latest line, generated only when asked."""
    try:
        conversation = speaking_sessions.claim_reply_hint(current_user.user_id, lesson_id, session_id)
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error
    try:
        line_count = len(conversation.replier_lines)
        cached = conversation.replier_suggestion
        if cached is not None and cached[0] == line_count:
            reply = cached[1]
        else:
            started = monotonic_time.perf_counter()
            reply = await suggest_reply(
                settings,
                user_id=current_user.user_id,
                lesson_id=lesson_id,
                conversation=conversation,
                usage_recorder=database.record_openai_usage,
            )
            # A turn cannot commit meanwhile (the hint is only claimed on the learner's turn), but check anyway.
            if len(conversation.replier_lines) == line_count:
                conversation.replier_suggestion = (line_count, reply)
                if conversation.replier_translation is not None:
                    conversation.replier_translation[1].cancel()
                conversation.replier_translation = (
                    line_count,
                    start_tutor_translation(
                        settings,
                        user_id=current_user.user_id,
                        lesson_id=lesson_id,
                        text=reply,
                        usage_recorder=database.record_openai_usage,
                    ),
                )
            logger.info(
                "speaking_reply_hint user_id=%s lesson_id=%s session_id=%s lines=%s llm_ms=%s",
                current_user.user_id,
                lesson_id,
                session_id,
                line_count,
                int((monotonic_time.perf_counter() - started) * 1000),
            )
    finally:
        speaking_sessions.release_reply_hint(session_id)
    return JSONResponse(content={"reply": reply}, headers={"Cache-Control": "no-store"})


@app.get("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/translation")
async def get_speaking_tutor_translation(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    """English translation of the tutor's latest line; usually already made while the line was spoken."""
    try:
        conversation = speaking_sessions.conversation(current_user.user_id, lesson_id, session_id)
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error
    tutor_lines = [message["content"] for message in conversation.messages if message["role"] == "assistant"]
    if not tutor_lines:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="The tutor has not said anything yet.")
    line_count = len(tutor_lines)
    entry = conversation.tutor_translation
    if (
        entry is None
        or entry[0] != line_count
        or (entry[1].done() and (entry[1].cancelled() or entry[1].exception() is not None))
    ):
        # Not started, superseded, or failed: translate now.
        task = start_tutor_translation(
            settings,
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            text=tutor_lines[-1],
            usage_recorder=database.record_openai_usage,
        )
        conversation.tutor_translation = (line_count, task)
    else:
        task = entry[1]
    try:
        translation = await asyncio.wait_for(asyncio.shield(task), timeout=settings.speaker_provider_timeout_seconds)
    except asyncio.TimeoutError as error:
        raise HTTPException(status_code=status.HTTP_504_GATEWAY_TIMEOUT, detail="The translation took too long.") from error
    except asyncio.CancelledError:
        if task.cancelled():
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="The tutor has moved on.") from None
        raise
    except HTTPException:
        raise
    except Exception as error:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail="The translation failed.") from error
    return JSONResponse(
        content={"text": tutor_lines[-1], "translation": translation},
        headers={"Cache-Control": "no-store"},
    )


@app.get("/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/reply-hint/translation")
async def get_speaking_reply_hint_translation(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    """English translation of the current suggested reply; prefetched as soon as the hint is created."""
    try:
        conversation = speaking_sessions.conversation(current_user.user_id, lesson_id, session_id)
    except SpeakingTurnError as error:
        raise HTTPException(status_code=error.status_code, detail=str(error)) from error
    line_count = len(conversation.replier_lines)
    suggestion = conversation.replier_suggestion
    if suggestion is None or suggestion[0] != line_count:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="There is no suggested reply for this turn.")
    reply_text = suggestion[1]
    entry = conversation.replier_translation
    if (
        entry is None
        or entry[0] != line_count
        or (entry[1].done() and (entry[1].cancelled() or entry[1].exception() is not None))
    ):
        task = start_tutor_translation(
            settings,
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            text=reply_text,
            usage_recorder=database.record_openai_usage,
        )
        conversation.replier_translation = (line_count, task)
    else:
        task = entry[1]
    try:
        translation = await asyncio.wait_for(asyncio.shield(task), timeout=settings.speaker_provider_timeout_seconds)
    except asyncio.TimeoutError as error:
        raise HTTPException(status_code=status.HTTP_504_GATEWAY_TIMEOUT, detail="The translation took too long.") from error
    except asyncio.CancelledError:
        if task.cancelled():
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="The tutor has moved on.") from None
        raise
    except HTTPException:
        raise
    except Exception as error:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail="The translation failed.") from error
    return JSONResponse(
        content={"text": reply_text, "translation": translation},
        headers={"Cache-Control": "no-store"},
    )


@app.delete(
    "/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
    status_code=status.HTTP_204_NO_CONTENT,
)
async def end_speaking_session(
    lesson_id: str,
    session_id: str,
    current_user: CurrentUser = Depends(require_user),
) -> Response:
    speaking_sessions.finish(current_user.user_id, lesson_id, session_id)
    logger.info("speaking_session_ended user_id=%s lesson_id=%s session_id=%s", current_user.user_id, lesson_id, session_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


def _ndjson_line(value: dict[str, Any]) -> bytes:
    return (json.dumps(value, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")


@app.get("/me/lesson-sessions/{lesson_id}/audio")
async def get_lesson_audio(
    lesson_id: str,
    expected_content_hash: str | None = None,
    if_none_match: str | None = Header(default=None, alias="If-None-Match"),
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> Response:
    session = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
    if session is not None and session.lesson_artifact_id:
        artifact = database.lesson_artifact_for_user(
            artifact_id=session.lesson_artifact_id, user_id=current_user.user_id
        )
        if artifact is None:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson artifact is unavailable.")
        _, content_hash, audio_fingerprint = _artifact_audio_target(settings, database, artifact)
        audio = database.get_artifact_audio(
            lesson_artifact_id=artifact.id, audio_recipe_fingerprint=audio_fingerprint
        )
        if audio is None or audio.content_hash != content_hash:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Lesson audio not found.")
        file_path = _artifact_audio_file_path(
            settings, content_hash=content_hash, relative_path=audio.relative_file_path
        )
        if not file_path.is_file():
            database.delete_artifact_audio(
                lesson_artifact_id=artifact.id, audio_recipe_fingerprint=audio_fingerprint
            )
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Lesson audio not found.")
        if expected_content_hash is not None and expected_content_hash != content_hash:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson generation changed.")
        etag = f'"{content_hash}"'
        if if_none_match == etag:
            return Response(status_code=status.HTTP_304_NOT_MODIFIED, headers={"ETag": etag})
        audio_data = file_path.read_bytes()
        if len(audio_data) != audio.byte_count:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson audio is incomplete.")
        return Response(
            content=audio_data,
            media_type=audio.content_type,
            headers={
                "Content-Length": str(audio.byte_count),
                "ETag": etag,
                "X-Lesson-Audio-Content-Hash": content_hash,
            },
        )

    audio = database.get_lesson_audio(user_id=current_user.user_id, lesson_id=lesson_id)
    if audio is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Lesson audio not found.")
    identity = database.current_lesson_audio_identity(user_id=current_user.user_id, lesson_id=lesson_id)
    if identity is None or audio.content_hash != identity[1]:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson generation changed.")
    if expected_content_hash is not None and expected_content_hash != audio.content_hash:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson generation changed.")
    etag = f'"{audio.content_hash}"'
    headers = {
        "Content-Length": str(audio.byte_count),
        "ETag": etag,
        "X-Lesson-Audio-Content-Hash": audio.content_hash,
    }
    if if_none_match == etag:
        return Response(status_code=status.HTTP_304_NOT_MODIFIED, headers={"ETag": etag})
    logger.info(
        "lesson_audio_downloaded user_id=%s lesson_id=%s content_hash=%s bytes=%s",
        current_user.user_id, lesson_id, audio.content_hash[:12], audio.byte_count,
    )
    return Response(
        content=audio.audio_data,
        media_type=audio.content_type,
        headers=headers,
    )


@app.get(
    "/me/lesson-sessions/{lesson_id}/audio/status",
    response_model=LessonAudioStatusResponse,
)
async def get_lesson_audio_status(
    lesson_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> LessonAudioStatusResponse:
    session = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
    if session is not None and session.lesson_artifact_id:
        artifact = database.lesson_artifact_for_user(
            artifact_id=session.lesson_artifact_id, user_id=current_user.user_id
        )
        if artifact is None:
            return LessonAudioStatusResponse(lesson_id=lesson_id, status="missing", retryable=False)
        _, content_hash, audio_fingerprint = _artifact_audio_target(settings, database, artifact)
        audio_status, job, audio = database.artifact_audio_status(
            artifact=artifact,
            content_hash=content_hash,
            audio_recipe_fingerprint=audio_fingerprint,
        )
        if audio is not None:
            file_path = _artifact_audio_file_path(
                settings, content_hash=content_hash, relative_path=audio.relative_file_path
            )
            if not file_path.is_file():
                database.delete_artifact_audio(
                    lesson_artifact_id=artifact.id, audio_recipe_fingerprint=audio_fingerprint
                )
                audio_status, audio = "missing", None
        return LessonAudioStatusResponse(
            lesson_id=lesson_id,
            content_hash=content_hash,
            status="ready" if audio is not None else audio_status,
            attempt_count=job.attempt_count if job else 0,
            retryable=audio_status in {"missing", "failed"},
            updated_at=audio.updated_at if audio is not None else (job.updated_at if job else None),
            error_code=job.last_error_code if job and audio_status == "failed" else None,
        )

    audio_status, content_hash, job = database.lesson_audio_status(
        user_id=current_user.user_id,
        lesson_id=lesson_id,
    )
    public_status = "ready" if audio_status == "ready" else audio_status
    return LessonAudioStatusResponse(
        lesson_id=lesson_id,
        content_hash=content_hash,
        status=public_status,
        attempt_count=job.attempt_count if job else 0,
        retryable=public_status in {"missing", "failed"},
        updated_at=job.updated_at if job else None,
        error_code=job.last_error_code if job and public_status == "failed" else None,
    )


@app.post(
    "/me/lesson-sessions/{lesson_id}/audio/generate",
    response_model=LessonAudioStatusResponse,
)
async def generate_lesson_audio(
    lesson_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> JSONResponse:
    session = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
    if session is not None and session.lesson_artifact_id:
        artifact = database.lesson_artifact_for_user(
            artifact_id=session.lesson_artifact_id, user_id=current_user.user_id
        )
        if artifact is None:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson artifact is unavailable.")
        dialogue_hash, content_hash, audio_fingerprint = _artifact_audio_target(settings, database, artifact)
        existing = database.get_artifact_audio(
            lesson_artifact_id=artifact.id, audio_recipe_fingerprint=audio_fingerprint
        )
        if existing is not None:
            file_path = _artifact_audio_file_path(
                settings, content_hash=content_hash, relative_path=existing.relative_file_path
            )
            if not file_path.is_file():
                database.delete_artifact_audio(
                    lesson_artifact_id=artifact.id, audio_recipe_fingerprint=audio_fingerprint
                )
        try:
            job, audio = database.request_artifact_audio_job(
                artifact=artifact,
                requested_by_user_id=current_user.user_id,
                content_hash=content_hash,
                dialogue_text_hash=dialogue_hash,
                audio_recipe_fingerprint=audio_fingerprint,
                model=settings.lesson_tts_model,
                voice_config_version=dialog_voice_config_version(settings),
                max_queued_per_user=settings.lesson_audio_max_queued_per_user,
                retry_cooldown_seconds=settings.lesson_audio_retry_cooldown_seconds,
            )
        except OverflowError as error:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail=str(error)
            ) from error
        if audio is not None:
            payload = LessonAudioStatusResponse(
                lesson_id=lesson_id, content_hash=content_hash, status="ready",
                retryable=False, updated_at=audio.updated_at,
            )
            return JSONResponse(status_code=status.HTTP_200_OK, content=payload.model_dump())
        if job is None:
            raise RuntimeError("Artifact audio request returned neither audio nor a job.")
        payload = LessonAudioStatusResponse(
            lesson_id=lesson_id, content_hash=content_hash, status=job.status,
            attempt_count=job.attempt_count, retryable=job.status == "failed",
            updated_at=job.updated_at,
            error_code=job.last_error_code if job.status == "failed" else None,
        )
        return JSONResponse(
            status_code=status.HTTP_202_ACCEPTED if job.status in {"pending", "running"} else status.HTTP_429_TOO_MANY_REQUESTS,
            content=payload.model_dump(),
        )

    try:
        job, audio = database.request_lesson_audio_job(
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            max_queued_per_user=settings.lesson_audio_max_queued_per_user,
            retry_cooldown_seconds=settings.lesson_audio_retry_cooldown_seconds,
        )
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(error)) from error
    except OverflowError as error:
        raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail=str(error)) from error

    if audio is not None:
        payload = LessonAudioStatusResponse(
            lesson_id=lesson_id, content_hash=audio.content_hash, status="ready",
            attempt_count=0, retryable=False, updated_at=audio.updated_at,
        )
        return JSONResponse(status_code=status.HTTP_200_OK, content=payload.model_dump())
    if job is None:
        raise RuntimeError("Audio generation request returned neither audio nor a job.")
    if job.status == "failed":
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Please wait before retrying lesson audio.",
            headers={"Retry-After": str(settings.lesson_audio_retry_cooldown_seconds)},
        )
    logger.info(
        "lesson_audio_requested user_id=%s lesson_id=%s content_hash=%s job_id=%s attempt=%s model=%s voice_config=%s",
        current_user.user_id, lesson_id, job.content_hash[:12], job.id, job.attempt_count,
        job.model, job.voice_config_version,
    )
    payload = LessonAudioStatusResponse(
        lesson_id=lesson_id,
        content_hash=job.content_hash,
        status=job.status,
        attempt_count=job.attempt_count,
        retryable=False,
        updated_at=job.updated_at,
    )
    return JSONResponse(status_code=status.HTTP_202_ACCEPTED, content=payload.model_dump())


@app.put("/me/lesson-sessions/{lesson_id}/audio")
async def put_lesson_audio(
    lesson_id: str,
    audio_data: bytes = Body(..., media_type="audio/wav"),
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> dict[str, object]:
    if not audio_data:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Audio data is empty.")
    if len(audio_data) > MAX_LESSON_AUDIO_BYTES:
        raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="Audio file is too large.")
    if not audio_data.startswith(b"RIFF"):
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Audio must be a WAV file.")

    audio = database.store_lesson_audio(
        user_id=current_user.user_id,
        lesson_id=lesson_id,
        audio_data=audio_data,
        content_type="audio/wav",
    )
    if audio is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Lesson must be generated before audio can be stored.",
        )
    return {
        "lesson_id": audio.lesson_id,
        "has_audio": True,
        "byte_count": audio.byte_count,
        "generated_at": audio.generated_at,
        "updated_at": audio.updated_at,
        "content_hash": audio.content_hash,
    }


@app.put("/me/lesson-sessions/{lesson_id}", response_model=LessonSessionResponse)
async def put_lesson_session(
    lesson_id: str,
    request: LessonSessionUpsertRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonSessionResponse:
    _validate_lesson_session_payload(lesson_id, request)
    stored_generated_lesson = request.generated_lesson
    if request.lesson_artifact_id is not None:
        artifact = database.lesson_artifact_for_user(
            artifact_id=request.lesson_artifact_id, user_id=current_user.user_id
        )
        if artifact is None or artifact.lesson_id != lesson_id:
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Lesson artifact is not available.")
        current_session = database.get_lesson_session(user_id=current_user.user_id, lesson_id=lesson_id)
        is_existing_pin = (
            current_session is not None
            and current_session.lesson_artifact_id == request.lesson_artifact_id
        )
        if artifact.invalidated_at is not None and not is_existing_pin:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Lesson artifact is no longer current.")
        if (
            request.generated_lesson is None
            or request.generated_lesson.get("artifact_id") != artifact.id
            or lesson_content_hash(request.generated_lesson) != artifact.lesson_content_hash
        ):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Generated lesson must match the referenced artifact.",
            )
        stored_generated_lesson = artifact.generated_lesson
    evaluation_snapshot = build_lesson_evaluation_snapshot(
        database=database,
        catalog=get_learning_catalog(),
        user_id=current_user.user_id,
        lesson_id=lesson_id,
        state=request.state,
        generated_lesson=stored_generated_lesson,
        messages=request.messages,
    )
    try:
        row = database.upsert_lesson_session(
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            state=request.state,
            generated_lesson=stored_generated_lesson,
            messages=request.messages,
            chat_summary=request.chat_summary,
            client_updated_at=request.client_updated_at,
            base_server_updated_at=request.base_server_updated_at,
            reset_generation=request.reset_generation,
            lesson_artifact_id=request.lesson_artifact_id,
            evaluation_snapshot=evaluation_snapshot,
        )
    except LessonSessionConflict as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "message": "Lesson session has newer server state.",
                "current": _lesson_session_response(error.current).model_dump(by_alias=True),
            },
        ) from error
    return _lesson_session_response(row)


@app.get("/me/vocabulary-practices", response_model=VocabularyPracticesResponse)
async def list_vocabulary_practices(
    limit: int = 100,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> VocabularyPracticesResponse:
    practices = database.list_vocabulary_practices(
        user_id=current_user.user_id,
        limit=min(max(limit, 1), 500),
    )
    return VocabularyPracticesResponse(practices=[_vocabulary_practice_summary(row) for row in practices])


@app.get("/me/vocabulary-practices/{practice_id}", response_model=VocabularyPracticeResponse)
async def get_vocabulary_practice(
    practice_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> VocabularyPracticeResponse:
    practice = database.get_vocabulary_practice(user_id=current_user.user_id, practice_id=practice_id)
    if practice is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Vocabulary practice not found.")
    return _vocabulary_practice_response(practice)


@app.post("/me/vocabulary-practices", response_model=VocabularyPracticeResponse)
async def create_vocabulary_practice(
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> VocabularyPracticeResponse:
    progression, selected_targets = select_practice_targets(
        database=database,
        catalog=get_learning_catalog(),
        user_id=current_user.user_id,
    )
    practice = database.create_vocabulary_practice(
        user_id=current_user.user_id,
        progression=progression,
        selected_targets=selected_targets,
        model=settings.vocabulary_quiz_model,
        prompt_version="vocabulary_interactor_v1",
    )
    try:
        quiz = await generate_vocabulary_quiz(
            settings,
            user_id=current_user.user_id,
            practice_id=practice.id,
            progression=progression,
            selected_targets=selected_targets,
            model=settings.vocabulary_quiz_model,
            reasoning_effort=settings.vocabulary_quiz_reasoning_effort,
            usage_recorder=database.record_openai_usage,
        )
        validate_vocabulary_quiz(quiz, selected_targets)
        practice = database.activate_vocabulary_practice(
            user_id=current_user.user_id,
            practice_id=practice.id,
            quiz=quiz,
        )
    except ValueError as error:
        database.fail_vocabulary_practice(user_id=current_user.user_id, practice_id=practice.id)
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(error)) from error
    except Exception:
        database.fail_vocabulary_practice(user_id=current_user.user_id, practice_id=practice.id)
        raise
    return _vocabulary_practice_response(practice)


@app.post("/me/vocabulary-practices/{practice_id}/messages", response_model=VocabularyPracticeResponse)
async def send_vocabulary_practice_message(
    practice_id: str,
    request: VocabularyPracticeMessageRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> VocabularyPracticeResponse:
    practice = database.get_vocabulary_practice(user_id=current_user.user_id, practice_id=practice_id)
    if practice is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Vocabulary practice not found.")
    if len(practice.messages) >= 500:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Vocabulary practice chat limit reached.")
    _record_translation_lookup_if_present(
        database=database,
        user_id=current_user.user_id,
        lookup=request.translation_lookup,
        source_kind="vocabulary_practice",
        source_id=practice_id,
    )
    try:
        response = await send_vocabulary_message(
            settings,
            user_id=current_user.user_id,
            practice_id=practice.id,
            context=vocabulary_interactor_context(practice),
            latest_user_message=request.latest_user_message,
            model=settings.vocabulary_interactor_model,
            reasoning_effort=settings.vocabulary_interactor_reasoning_effort,
            usage_recorder=database.record_openai_usage,
        )
        validate_vocabulary_interaction(response)
        practice = database.append_vocabulary_interaction(
            user_id=current_user.user_id,
            practice_id=practice_id,
            user_text=request.latest_user_message,
            assistant_response=response,
        )
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(error)) from error
    return _vocabulary_practice_response(practice)


@app.post("/me/vocabulary-practices/{practice_id}/next", response_model=VocabularyPracticeResponse)
async def advance_vocabulary_practice(
    practice_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> VocabularyPracticeResponse:
    try:
        practice = database.advance_vocabulary_practice(
            user_id=current_user.user_id,
            practice_id=practice_id,
        )
    except KeyError as error:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(error)) from error
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(error)) from error
    return _vocabulary_practice_response(practice)


@app.post("/me/vocabulary-practices/{practice_id}/abandon", response_model=VocabularyPracticeResponse)
async def abandon_vocabulary_practice(
    practice_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> VocabularyPracticeResponse:
    try:
        practice = database.abandon_vocabulary_practice(
            user_id=current_user.user_id,
            practice_id=practice_id,
        )
    except KeyError as error:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(error)) from error
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(error)) from error
    return _vocabulary_practice_response(practice)


@app.post("/me/lesson-sessions/{lesson_id}/reset", response_model=LessonSessionResponse)
async def reset_lesson_session(
    lesson_id: str,
    request: LessonSessionResetRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> LessonSessionResponse:
    try:
        row = database.reset_lesson_session(
            user_id=current_user.user_id,
            lesson_id=lesson_id,
            base_server_updated_at=request.base_server_updated_at,
        )
    except LessonSessionConflict as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "message": "Lesson session has newer server state.",
                "current": _lesson_session_response(error.current).model_dump(by_alias=True),
            },
        ) from error
    return _lesson_session_response(row)


@app.post("/lessons/generate")
async def lessons_generate(
    request: LessonGenerateRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> dict:
    try:
        return await generate_lesson(
            settings,
            user_id=current_user.user_id,
            payload=request.payload,
            model=request.model,
            reasoning_effort=request.reasoning_effort,
            usage_recorder=database.record_openai_usage,
        )
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(error)) from error


def _artifact_resolve_response(
    *,
    resolution: str,
    artifact: LessonArtifact,
    database: Database,
    settings: Settings,
) -> LessonArtifactResolveResponse:
    _, content_hash, audio_fingerprint = _artifact_audio_target(settings, database, artifact)
    audio_status, _, audio = database.artifact_audio_status(
        artifact=artifact,
        content_hash=content_hash,
        audio_recipe_fingerprint=audio_fingerprint,
    )
    return LessonArtifactResolveResponse(
        resolution=resolution,
        artifact=LessonArtifactSummary(
            id=artifact.id,
            lesson_id=artifact.lesson_id,
            scope=artifact.scope,
            recipe_fingerprint=artifact.recipe_fingerprint,
            generated_lesson=artifact.generated_lesson,
        ),
        audio=LessonArtifactAudioSummary(
            status="ready" if audio is not None else audio_status,
            content_hash=content_hash,
        ),
    )


def _lesson_regeneration_response(
    *,
    operation_key: str,
    artifact: LessonArtifact,
    session: LessonSession,
    database: Database,
    settings: Settings,
) -> LessonRegenerationResponse:
    resolved = _artifact_resolve_response(
        resolution="generated", artifact=artifact, database=database, settings=settings
    )
    return LessonRegenerationResponse(
        operation_key=operation_key,
        status="succeeded",
        artifact=resolved.artifact,
        session=_lesson_session_response(session),
        audio=resolved.audio,
    )


@app.post(
    "/me/lesson-sessions/{lesson_id}/regenerate",
    response_model=LessonRegenerationResponse,
)
async def regenerate_lesson_session(
    lesson_id: str,
    request: LessonRegenerationRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> LessonRegenerationResponse | JSONResponse:
    if not settings.shared_lesson_artifacts_enabled:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Lesson artifacts are temporarily unavailable.",
        )
    catalog_lesson = get_learning_catalog().lesson(lesson_id)
    if catalog_lesson is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
    shared_prompt, generator_prompt = generator_prompt_sources()
    recipe = lesson_recipe(
        settings,
        lesson_id=catalog_lesson.lesson_id,
        payload=catalog_lesson.payload,
        shared_base_prompt=shared_prompt,
        generator_prompt=generator_prompt,
    )
    try:
        job, claimed = database.begin_lesson_generation(
            lesson_id=catalog_lesson.lesson_id,
            recipe_fingerprint=recipe.fingerprint,
            recipe=recipe.document,
            scope="private",
            requested_by_user_id=current_user.user_id,
            lease_seconds=max(int(settings.openai_timeout_seconds) + 30, 300),
            operation_key=request.operation_key,
            expected_server_updated_at=request.base_server_updated_at,
        )
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(error)) from error

    if not claimed:
        if job.status == "superseded":
            current = database.get_lesson_session(
                user_id=current_user.user_id, lesson_id=lesson_id
            )
            if current is not None:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail={
                        "message": "Lesson session has newer server state.",
                        "current": _lesson_session_response(current).model_dump(by_alias=True),
                    },
                )
        if job.status == "succeeded" and job.artifact_id:
            artifact = database.lesson_artifact_for_user(
                artifact_id=job.artifact_id, user_id=current_user.user_id
            )
            session = database.get_lesson_session(
                user_id=current_user.user_id, lesson_id=lesson_id
            )
            if (
                artifact is not None
                and session is not None
                and session.lesson_artifact_id == artifact.id
            ):
                return _lesson_regeneration_response(
                    operation_key=request.operation_key,
                    artifact=artifact,
                    session=session,
                    database=database,
                    settings=settings,
                )
        payload = LessonRegenerationResponse(
            operation_key=request.operation_key,
            status=job.status,
            retry_after_seconds=1 if job.status == "running" else None,
        )
        return JSONResponse(
            status_code=status.HTTP_202_ACCEPTED,
            content=payload.model_dump(),
        )

    metadata: dict[str, str | None] = {}
    try:
        generated = await generate_lesson(
            settings,
            user_id=current_user.user_id,
            payload=catalog_lesson.payload,
            model=settings.lesson_generator_model,
            reasoning_effort=settings.lesson_generator_reasoning_effort,
            usage_recorder=database.record_openai_usage,
            response_metadata_recorder=metadata.update,
        )
        dialogue_hash, audio_content_hash, audio_recipe = artifact_audio_identity(settings, generated)
        artifact, session, _ = database.complete_lesson_regeneration(
            job=job,
            generated_lesson=generated,
            lesson_content_hash=lesson_content_hash(generated),
            requested_model=settings.lesson_generator_model,
            provider_model=metadata.get("provider_model"),
            reasoning_effort=settings.lesson_generator_reasoning_effort,
            provider_request_id=metadata.get("provider_request_id"),
            dialogue_text_hash=dialogue_hash,
            audio_content_hash=audio_content_hash,
            audio_recipe_fingerprint=audio_recipe.fingerprint,
            audio_model=settings.lesson_tts_model,
            voice_config_version=dialog_voice_config_version(settings),
        )
    except LessonSessionConflict as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "message": "Lesson session has newer server state.",
                "current": _lesson_session_response(error.current).model_dump(by_alias=True),
            },
        ) from error
    except (Exception, asyncio.CancelledError) as error:
        database.fail_lesson_generation(
            job_id=job.id,
            attempt_count=job.attempt_count,
            error_code=type(error).__name__,
            error_summary=str(error) or "Lesson regeneration failed.",
        )
        raise
    logger.info(
        "lesson_regeneration_attached user_id=%s lesson_id=%s operation_key=%s artifact_id=%s",
        current_user.user_id, lesson_id, request.operation_key, artifact.id,
    )
    start_artifact_dialogue_translation(
        settings, database, artifact=artifact, user_id=current_user.user_id
    )
    return _lesson_regeneration_response(
        operation_key=request.operation_key,
        artifact=artifact,
        session=session,
        database=database,
        settings=settings,
    )


@app.get("/lessons/ready")
def get_ready_lessons(
    if_none_match: str | None = Header(default=None, alias="If-None-Match"),
    _: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> Response:
    """Everything that is already generated with the current setup, so the apps can open it without waiting.

    Shared lesson texts are sent in full; audio and speaking plans only as "ready" flags. Computed from the
    current recipe fingerprints on every call, so a changed prompt or model empties it by itself. Only reads:
    never starts a generation, a translation or an audio job.
    """
    document = _ready_lessons_document(settings, database)
    body = json.dumps(document, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    etag = f'"{hashlib.sha256(body).hexdigest()}"'
    headers = {"ETag": etag, "Cache-Control": "no-cache"}
    if if_none_match == etag:
        return Response(status_code=status.HTTP_304_NOT_MODIFIED, headers=headers)
    return Response(content=body, media_type="application/json", headers=headers)


def _ready_lessons_document(settings: Settings, database: Database) -> dict[str, Any]:
    catalog = get_learning_catalog()
    artifacts: list[LessonArtifact] = []
    if settings.shared_lesson_artifacts_enabled:
        shared_prompt, generator_prompt = generator_prompt_sources()
        artifacts = database.shared_lesson_artifacts_for_recipes(
            {
                lesson.lesson_id: lesson_recipe(
                    settings,
                    lesson_id=lesson.lesson_id,
                    payload=lesson.payload,
                    shared_base_prompt=shared_prompt,
                    generator_prompt=generator_prompt,
                ).fingerprint
                for lesson in catalog.lessons
            }
        )
    plan_lesson_ids: list[str] = []
    if settings.speaker_mode in PLAN_SPEAKER_MODES:
        plan_lesson_ids = database.lesson_ids_with_speaking_plan(
            {lesson.lesson_id: speaking_plan_fingerprint(lesson, settings) for lesson in catalog.lessons}
        )
    return {
        "schema_version": 1,
        "lessons": [
            {
                "lesson_id": artifact.lesson_id,
                "artifact_id": artifact.id,
                "audio_ready": _artifact_has_audio_file(settings, database, artifact),
                "generated_lesson": artifact.generated_lesson,
            }
            for artifact in artifacts
        ],
        "speaking_plan_lesson_ids": plan_lesson_ids,
    }


def _artifact_has_audio_file(settings: Settings, database: Database, artifact: LessonArtifact) -> bool:
    for audio in database.list_artifact_audio(lesson_artifact_id=artifact.id):
        try:
            file_path = _artifact_audio_file_path(
                settings, content_hash=audio.content_hash, relative_path=audio.relative_file_path
            )
        except HTTPException:
            # One lesson's broken audio row must not take the whole list down.
            continue
        if file_path.is_file():
            return True
    return False


@app.post("/lessons/artifacts/resolve", response_model=LessonArtifactResolveResponse)
async def resolve_lesson_artifact(
    request: LessonArtifactResolveRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> LessonArtifactResolveResponse | JSONResponse:
    if not settings.shared_lesson_artifacts_enabled:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Shared lesson artifacts are temporarily unavailable.",
        )
    catalog_lesson = get_learning_catalog().lesson(request.lesson_id)
    if catalog_lesson is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Curriculum lesson not found.")
    shared_prompt, generator_prompt = generator_prompt_sources()
    recipe = lesson_recipe(
        settings,
        lesson_id=catalog_lesson.lesson_id,
        payload=catalog_lesson.payload,
        shared_base_prompt=shared_prompt,
        generator_prompt=generator_prompt,
    )
    if request.mode == "shared":
        existing = database.get_shared_lesson_artifact(
            lesson_id=catalog_lesson.lesson_id,
            recipe_fingerprint=recipe.fingerprint,
        )
        if existing is not None:
            logger.info(
                "lesson_artifact_cache_hit user_id=%s lesson_id=%s recipe=%s artifact_id=%s",
                current_user.user_id, request.lesson_id, recipe.fingerprint[:12], existing.id,
            )
            start_artifact_dialogue_translation(
                settings, database, artifact=existing, user_id=current_user.user_id
            )
            return _artifact_resolve_response(
                resolution="cache_hit", artifact=existing, database=database, settings=settings
            )
    if request.only_if_cached:
        return LessonArtifactResolveResponse(resolution="not_cached")

    job, claimed = database.begin_lesson_generation(
        lesson_id=catalog_lesson.lesson_id,
        recipe_fingerprint=recipe.fingerprint,
        recipe=recipe.document,
        scope=request.mode,
        requested_by_user_id=current_user.user_id,
        lease_seconds=max(int(settings.openai_timeout_seconds) + 30, 300),
    )
    if not claimed:
        if job.status == "succeeded" and job.artifact_id:
            artifact = database.lesson_artifact_for_user(
                artifact_id=job.artifact_id, user_id=current_user.user_id
            )
            if artifact is not None:
                return _artifact_resolve_response(
                    resolution="cache_hit", artifact=artifact, database=database, settings=settings
                )
        payload = LessonArtifactResolveResponse(
            resolution="queued", job_id=job.id, status=job.status, retry_after_seconds=1
        )
        return JSONResponse(status_code=status.HTTP_202_ACCEPTED, content=payload.model_dump())

    metadata: dict[str, str | None] = {}
    logger.info(
        "lesson_artifact_cache_miss user_id=%s lesson_id=%s scope=%s recipe=%s job_id=%s",
        current_user.user_id, request.lesson_id, request.mode, recipe.fingerprint[:12], job.id,
    )
    try:
        generated = await generate_lesson(
            settings,
            user_id=current_user.user_id,
            payload=catalog_lesson.payload,
            model=settings.lesson_generator_model,
            reasoning_effort=settings.lesson_generator_reasoning_effort,
            usage_recorder=database.record_openai_usage,
            response_metadata_recorder=metadata.update,
        )
        artifact = database.complete_lesson_generation(
            job=job,
            generated_lesson=generated,
            lesson_content_hash=lesson_content_hash(generated),
            requested_model=settings.lesson_generator_model,
            provider_model=metadata.get("provider_model"),
            reasoning_effort=settings.lesson_generator_reasoning_effort,
            provider_request_id=metadata.get("provider_request_id"),
            audio_auto_generate=request.request_audio,
        )
    except (Exception, asyncio.CancelledError) as error:
        database.fail_lesson_generation(
            job_id=job.id,
            attempt_count=job.attempt_count,
            error_code=type(error).__name__,
            error_summary=str(error) or "Lesson generation failed.",
        )
        raise
    logger.info(
        "lesson_artifact_published user_id=%s lesson_id=%s scope=%s recipe=%s artifact_id=%s",
        current_user.user_id, request.lesson_id, request.mode, recipe.fingerprint[:12], artifact.id,
    )
    start_artifact_dialogue_translation(
        settings, database, artifact=artifact, user_id=current_user.user_id
    )
    return _artifact_resolve_response(
        resolution="generated", artifact=artifact, database=database, settings=settings
    )


@app.get(
    "/me/lesson-sessions/{lesson_id}/dialogue-translation",
    response_model=DialogueTranslationResponse,
)
async def get_lesson_dialogue_translation(
    lesson_id: str,
    artifact_id: str | None = None,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> DialogueTranslationResponse:
    artifact = None
    if artifact_id:
        candidate = database.lesson_artifact_for_user(
            artifact_id=artifact_id, user_id=current_user.user_id
        )
        if candidate is not None and candidate.lesson_id == lesson_id:
            artifact = candidate
    if artifact is None:
        session = database.get_lesson_session(
            user_id=current_user.user_id, lesson_id=lesson_id
        )
        if session is not None and session.lesson_artifact_id:
            artifact = database.lesson_artifact_for_user(
                artifact_id=session.lesson_artifact_id, user_id=current_user.user_id
            )
    if artifact is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Lesson dialogue artifact not found.",
        )
    result = await get_or_translate_artifact_dialogue(
        settings, database, artifact=artifact, user_id=current_user.user_id
    )
    return DialogueTranslationResponse(
        artifact_id=artifact.id,
        translations=result.translations,
        question_translations=result.question_translations,
    )


@app.get("/lessons/artifacts/jobs/{job_id}", response_model=LessonArtifactResolveResponse)
async def get_lesson_artifact_job(
    job_id: int,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> LessonArtifactResolveResponse:
    job = database.get_lesson_generation_job(job_id=job_id, user_id=current_user.user_id)
    if job is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Lesson generation job not found.")
    if job.status == "succeeded" and job.artifact_id:
        artifact = database.lesson_artifact_for_user(
            artifact_id=job.artifact_id, user_id=current_user.user_id
        )
        if artifact is not None:
            return _artifact_resolve_response(
                resolution="generated", artifact=artifact, database=database, settings=settings
            )
    return LessonArtifactResolveResponse(
        resolution="queued" if job.status == "running" else job.status,
        job_id=job.id,
        status=job.status,
        retry_after_seconds=1 if job.status == "running" else None,
    )


@app.post("/lessons/message")
async def lessons_message(
    request: LessonMessageRequest,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
    settings: Settings = Depends(get_settings),
) -> dict:
    _record_translation_lookup_if_present(
        database=database,
        user_id=current_user.user_id,
        lookup=request.translation_lookup,
        source_kind="lesson",
        source_id=str(request.payload.get("id") or ""),
    )
    try:
        return await send_lesson_message(
            settings,
            user_id=current_user.user_id,
            payload=request.payload,
            generated_lesson=request.generated_lesson,
            state=request.state,
            chat_history=request.chat_history,
            latest_user_message=request.latest_user_message,
            # Backend-owned: the request's model/effort fields are kept for older app builds but ignored.
            model=settings.lesson_interactor_model,
            reasoning_effort=settings.lesson_interactor_reasoning_effort,
            usage_recorder=database.record_openai_usage,
        )
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(error)) from error


def _lesson_session_summary(row: LessonSession) -> LessonSessionSummary:
    return LessonSessionSummary(
        lesson_id=row.lesson_id,
        status=row.status,
        is_completed=row.is_completed,
        has_audio=row.has_audio,
        audio_auto_generate=row.audio_auto_generate,
        has_speaking_complete=row.has_speaking_complete,
        has_generated_lesson=row.generated_lesson is not None,
        completed_at=row.completed_at,
        client_updated_at=row.client_updated_at,
        server_updated_at=row.server_updated_at,
    )


def _lesson_session_response(row: LessonSession) -> LessonSessionResponse:
    return LessonSessionResponse(
        **_lesson_session_summary(row).model_dump(by_alias=True),
        state=row.state,
        generated_lesson=row.generated_lesson,
        messages=row.messages,
        chat_summary=row.chat_summary,
        state_schema_version=row.state_schema_version,
        content_schema_version=row.content_schema_version,
        lesson_artifact_id=row.lesson_artifact_id,
    )


def _vocabulary_practice_summary(row: VocabularyPracticeSession) -> VocabularyPracticeSummary:
    return VocabularyPracticeSummary(
        id=row.id,
        course_level=row.course_level,
        stage_number=row.stage_number,
        status=row.status,
        current_question_index=int(row.state.get("current_question_index", 0)),
        answered_count=len(row.state.get("answered_question_ids") or []),
        created_at=row.created_at,
        updated_at=row.updated_at,
        completed_at=row.completed_at,
    )


def _vocabulary_practice_response(row: VocabularyPracticeSession) -> VocabularyPracticeResponse:
    public_quiz: dict | None = None
    if row.quiz is not None:
        public_quiz = {
            "opening_text": row.quiz.get("opening_text"),
            "questions": [
                {
                    "id": question.get("id"),
                    "sentence_en": question.get("sentence_en"),
                }
                for question in row.quiz.get("questions", [])
            ],
        }
    return VocabularyPracticeResponse(
        **_vocabulary_practice_summary(row).model_dump(),
        progress_cutoff_absolute_day=row.progress_cutoff_absolute_day,
        quiz=public_quiz,
        state=row.state,
        messages=row.messages,
    )


def _usage_period(start: str | None, end: str | None) -> tuple[datetime, datetime]:
    today = datetime.now(UTC).date()
    start_date = _parse_dashboard_date(start) if start else today.replace(day=1)
    end_date = _parse_dashboard_date(end) if end else today
    if end_date < start_date:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="End date cannot be before start date.")
    start_dt = datetime.combine(start_date, time.min, tzinfo=UTC)
    end_dt = datetime.combine(end_date + timedelta(days=1), time.min, tzinfo=UTC)
    return start_dt, end_dt


def _parse_dashboard_date(value: str) -> date:
    try:
        return date.fromisoformat(value)
    except ValueError as error:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Dates must be YYYY-MM-DD.") from error


def _dashboard_iso(value: datetime) -> str:
    return value.isoformat(timespec="microseconds").replace("+00:00", "Z")


async def _openai_org_actual_cost_usd(settings: Settings, start_dt: datetime, end_dt: datetime) -> float | None:
    if not settings.openai_admin_key:
        return None
    headers = {"Authorization": f"Bearer {settings.openai_admin_key}"}
    params = {
        "start_time": int(start_dt.timestamp()),
        "end_time": int(end_dt.timestamp()),
        "bucket_width": "1d",
        "limit": 100,
    }
    try:
        async with httpx.AsyncClient(timeout=30.0) as client:
            response = await client.get("https://api.openai.com/v1/organization/costs", headers=headers, params=params)
        if response.status_code < 200 or response.status_code > 299:
            return None
        payload = response.json()
    except (httpx.HTTPError, json.JSONDecodeError):
        return None

    total = 0.0
    for bucket in payload.get("data") or []:
        for result in bucket.get("results") or []:
            amount = result.get("amount") or {}
            value = amount.get("value")
            if isinstance(value, int | float):
                total += float(value)
    return round(total, 6)


def _usage_dashboard_html() -> str:
    role_controls = "\n".join(
        f'<label><input type="checkbox" name="role" value="{html.escape(role)}" checked> {html.escape(role)}</label>'
        for role in USAGE_DASHBOARD_ROLES
    )
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Svenska Usage</title>
  <style>
    :root {{ color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }}
    body {{ margin: 0; background: #f7f7f4; color: #191917; }}
    header, main {{ max-width: 1180px; margin: 0 auto; padding: 24px; }}
    header {{ display: flex; justify-content: space-between; gap: 16px; align-items: end; }}
    h1 {{ margin: 0; font-size: 28px; letter-spacing: 0; }}
    .muted {{ color: #66645d; font-size: 13px; }}
    .controls {{ display: flex; flex-wrap: wrap; gap: 12px; align-items: end; margin-bottom: 18px; }}
    .controls label {{ display: grid; gap: 5px; font-size: 13px; color: #4b4a45; }}
    input[type="date"] {{ height: 36px; border: 1px solid #c9c7bd; border-radius: 6px; padding: 0 10px; background: white; }}
    button {{ height: 36px; border: 0; border-radius: 6px; padding: 0 14px; background: #23231f; color: white; cursor: pointer; }}
    .segmented {{ display: inline-flex; height: 36px; border: 1px solid #c9c7bd; border-radius: 6px; overflow: hidden; background: white; }}
    .segmented button {{ border-radius: 0; background: white; color: #23231f; border-right: 1px solid #c9c7bd; }}
    .segmented button:last-child {{ border-right: 0; }}
    .segmented button.active {{ background: #23231f; color: white; }}
    .role-grid {{ display: flex; flex-wrap: wrap; gap: 8px 14px; width: 100%; margin: 4px 0 10px; }}
    .role-grid label {{ display: flex; gap: 6px; align-items: center; }}
    .metrics {{ display: grid; grid-template-columns: repeat(4, minmax(140px, 1fr)); gap: 10px; margin-bottom: 18px; }}
    .metric, section {{ background: white; border: 1px solid #ddd9cd; border-radius: 8px; }}
    .metric {{ padding: 14px; }}
    .metric strong {{ display: block; font-size: 22px; margin-top: 4px; }}
    section {{ margin-bottom: 18px; overflow: hidden; }}
    h2 {{ font-size: 16px; margin: 0; padding: 14px; border-bottom: 1px solid #e7e4d9; }}
    table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
    th, td {{ text-align: left; padding: 10px 12px; border-bottom: 1px solid #eeece4; white-space: nowrap; }}
    th {{ color: #55524b; font-weight: 600; background: #fbfaf7; }}
    th.sortable {{ cursor: pointer; user-select: none; }}
    th.sortable::after {{ color: #8a877e; content: " ↆ"; font-size: 11px; }}
    th.sorted-asc::after {{ content: " ↑"; }}
    th.sorted-desc::after {{ content: " ↓"; }}
    td.num, th.num {{ text-align: right; font-variant-numeric: tabular-nums; }}
    tfoot td {{ background: #fbfaf7; font-weight: 700; }}
    .empty {{ padding: 18px; color: #66645d; }}
    @media (max-width: 760px) {{
      header {{ display: block; }}
      .metrics {{ grid-template-columns: repeat(2, minmax(0, 1fr)); }}
      section {{ overflow-x: auto; }}
    }}
  </style>
</head>
<body>
  <header>
    <div>
      <h1>Svenska Usage</h1>
      <div class="muted" id="periodLabel">Month to date</div>
    </div>
    <div class="muted">Per-user cost is estimated from recorded tokens. Organization actual is from OpenAI billing when configured.</div>
  </header>
  <main>
    <form class="controls" id="filters">
      <label>Start <input type="date" name="start"></label>
      <label>End <input type="date" name="end"></label>
      <label>Cost Basis
        <span class="segmented" aria-label="Cost basis">
          <button type="button" data-cost-basis="estimated" class="active">Estimated</button>
          <button type="button" data-cost-basis="actual">Actual</button>
        </span>
      </label>
      <div class="role-grid">{role_controls}</div>
      <button type="submit">Refresh</button>
    </form>
    <div class="metrics">
      <div class="metric"><span class="muted">Requests</span><strong id="requests">0</strong></div>
      <div class="metric"><span class="muted">Tokens</span><strong id="tokens">0</strong></div>
      <div class="metric"><span class="muted">Estimated Cost</span><strong id="estimated">$0.00</strong></div>
      <div class="metric"><span class="muted">OpenAI Actual</span><strong id="actual">n/a</strong></div>
      <div class="metric"><span class="muted">Cache Reads</span><strong id="cacheReads">0</strong></div>
      <div class="metric"><span class="muted">Cache Writes</span><strong id="cacheWrites">0</strong></div>
      <div class="metric"><span class="muted">Ordinary Input</span><strong id="ordinaryInput">0</strong></div>
      <div class="metric"><span class="muted">Net Cache Savings</span><strong id="cacheSavings">$0.00</strong></div>
    </div>
    <section><h2>Users by Model</h2><div id="users"></div></section>
    <section><h2>Roles and Models</h2><div id="roles"></div></section>
    <section><h2>Recent Requests</h2><div id="events"></div></section>
  </main>
  <script>
    const token = new URLSearchParams(location.search).get('token') || '';
    const form = document.getElementById('filters');
    const state = {{ data: null, costBasis: 'estimated', sort: {{ key: 'total', direction: 'desc' }} }};
    const today = new Date();
    const iso = d => d.toISOString().slice(0, 10);
    form.start.value = iso(new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), 1)));
    form.end.value = iso(today);
    form.addEventListener('submit', event => {{ event.preventDefault(); load(); }});
    for (const button of document.querySelectorAll('[data-cost-basis]')) {{
      button.addEventListener('click', () => {{
        state.costBasis = button.dataset.costBasis;
        for (const item of document.querySelectorAll('[data-cost-basis]')) item.classList.toggle('active', item === button);
        render();
      }});
    }}
    const money = value => value == null ? 'n/a' : '$' + Number(value || 0).toFixed(1);
    const integer = value => Number(value || 0).toLocaleString();
    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, m => ({{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#039;'}}[m]));
    function params() {{
      const p = new URLSearchParams();
      if (token) p.set('token', token);
      p.set('start', form.start.value);
      p.set('end', form.end.value);
      for (const input of form.querySelectorAll('input[name="role"]:checked')) p.append('role', input.value);
      return p;
    }}
    async function load() {{
      const response = await fetch('/admin/usage/data?' + params().toString(), {{ headers: {{ 'X-Dashboard-Token': token }} }});
      if (!response.ok) throw new Error(await response.text());
      const data = await response.json();
      state.data = data;
      render();
    }}
    function render() {{
      const data = state.data;
      if (!data) return;
      document.getElementById('periodLabel').textContent = data.start_time + ' to ' + data.end_time;
      document.getElementById('requests').textContent = integer(data.totals.request_count);
      document.getElementById('tokens').textContent = integer(data.totals.total_tokens);
      document.getElementById('estimated').textContent = money(data.totals.estimated_cost_usd);
      document.getElementById('actual').textContent = money(data.openai_org_actual_cost_usd);
      document.getElementById('cacheReads').textContent = integer(data.totals.cached_tokens);
      document.getElementById('cacheWrites').textContent = integer(data.totals.cache_write_tokens);
      document.getElementById('ordinaryInput').textContent = integer(data.totals.ordinary_input_tokens);
      document.getElementById('cacheSavings').textContent = money(data.totals.net_cache_savings_usd);
      userPivot(data);
      table('roles', data.role_totals, ['request_role','model','request_count','input_tokens','cached_tokens','cache_write_tokens','ordinary_input_tokens','cache_read_ratio','cache_write_ratio','net_cache_savings_usd','net_cache_savings_ratio', costKey()]);
      table('events', data.events, ['created_at','email','request_role','request_name','source_id','model','input_tokens','cached_tokens','cache_write_tokens','ordinary_input_tokens','net_cache_savings_usd', costKey(),'elapsed_ms']);
    }}
    function costKey() {{
      return state.costBasis === 'actual' ? 'actual_cost_usd' : 'estimated_cost_usd';
    }}
    function userPivot(data) {{
      const target = document.getElementById('users');
      const key = costKey();
      const models = Array.from(new Set((data.user_models || []).map(row => row.model))).sort();
      const rows = (data.users || []).map(user => {{
        const row = {{
          user_id: user.user_id,
          email: user.email || 'User ' + user.user_id,
          request_count: user.request_count || 0,
          total_tokens: user.total_tokens || 0,
          total: Number(user[key] || 0),
          models: Object.fromEntries(models.map(model => [model, 0]))
        }};
        for (const item of data.user_models || []) {{
          if (item.user_id === user.user_id && item.model) row.models[item.model] = Number(item[key] || 0);
        }}
        return row;
      }});
      rows.sort((a, b) => compare(sortValue(a, state.sort.key), sortValue(b, state.sort.key), state.sort.direction));
      const totals = {{
        request_count: rows.reduce((sum, row) => sum + row.request_count, 0),
        total_tokens: rows.reduce((sum, row) => sum + row.total_tokens, 0),
        total: rows.reduce((sum, row) => sum + row.total, 0),
        models: Object.fromEntries(models.map(model => [model, rows.reduce((sum, row) => sum + Number(row.models[model] || 0), 0)]))
      }};
      const columns = [
        {{ key: 'email', label: 'User', numeric: false }},
        {{ key: 'request_count', label: 'Requests', numeric: true }},
        {{ key: 'total_tokens', label: 'Tokens', numeric: true }},
        ...models.map(model => ({{ key: 'model:' + model, label: model, numeric: true }})),
        {{ key: 'total', label: 'Total', numeric: true }}
      ];
      target.innerHTML = '<table><thead><tr>' + columns.map(col => header(col)).join('') + '</tr></thead><tbody>' +
        rows.map(row => '<tr>' + columns.map(col => userCell(row, col)).join('') + '</tr>').join('') +
        '</tbody><tfoot><tr>' + columns.map(col => totalCell(totals, col)).join('') + '</tr></tfoot></table>';
      for (const th of target.querySelectorAll('th.sortable')) {{
        th.addEventListener('click', () => {{
          const key = th.dataset.sortKey;
          if (state.sort.key === key) state.sort.direction = state.sort.direction === 'asc' ? 'desc' : 'asc';
          else state.sort = {{ key, direction: 'desc' }};
          if (key === 'email') state.sort.direction = state.sort.direction === 'desc' ? 'asc' : state.sort.direction;
          render();
        }});
      }}
    }}
    function header(col) {{
      const sorted = state.sort.key === col.key ? ' sorted-' + state.sort.direction : '';
      return '<th class="' + (col.numeric ? 'num ' : '') + 'sortable' + sorted + '" data-sort-key="' + escapeHtml(col.key) + '">' + escapeHtml(col.label) + '</th>';
    }}
    function userCell(row, col) {{
      if (col.key === 'email') return '<td>' + escapeHtml(row.email) + '</td>';
      if (col.key === 'request_count') return '<td class="num">' + integer(row.request_count) + '</td>';
      if (col.key === 'total_tokens') return '<td class="num">' + integer(row.total_tokens) + '</td>';
      if (col.key.startsWith('model:')) return '<td class="num">' + money(row.models[col.key.slice(6)] || 0) + '</td>';
      return '<td class="num">' + money(row.total) + '</td>';
    }}
    function totalCell(totals, col) {{
      if (col.key === 'email') return '<td>Total</td>';
      if (col.key === 'request_count') return '<td class="num">' + integer(totals.request_count) + '</td>';
      if (col.key === 'total_tokens') return '<td class="num">' + integer(totals.total_tokens) + '</td>';
      if (col.key.startsWith('model:')) return '<td class="num">' + money(totals.models[col.key.slice(6)] || 0) + '</td>';
      return '<td class="num">' + money(totals.total) + '</td>';
    }}
    function sortValue(row, key) {{
      if (key.startsWith('model:')) return row.models[key.slice(6)] || 0;
      return row[key] ?? '';
    }}
    function compare(a, b, direction) {{
      const multiplier = direction === 'asc' ? 1 : -1;
      if (typeof a === 'string' || typeof b === 'string') return String(a).localeCompare(String(b)) * multiplier;
      return (Number(a || 0) - Number(b || 0)) * multiplier;
    }}
    function table(id, rows, cols) {{
      const target = document.getElementById(id);
      if (!rows.length) {{ target.innerHTML = '<div class="empty">No usage recorded for this period.</div>'; return; }}
      target.innerHTML = '<table><thead><tr>' + cols.map(c => '<th class="' + (numeric(c) ? 'num' : '') + '">' + label(c) + '</th>').join('') + '</tr></thead><tbody>' +
        rows.map(row => '<tr>' + cols.map(c => '<td class="' + (numeric(c) ? 'num' : '') + '">' + cell(row[c], c) + '</td>').join('') + '</tr>').join('') +
        '</tbody></table>';
    }}
    function numeric(c) {{ return c.includes('tokens') || c.includes('cost') || c.endsWith('_count') || c.endsWith('_ratio') || c === 'elapsed_ms'; }}
    function label(c) {{ return c.replaceAll('_', ' '); }}
    function cell(v, c) {{
      if (c.includes('cost')) return money(v);
      if (c.endsWith('_ratio')) return (Number(v || 0) * 100).toFixed(1) + '%';
      if (c.includes('tokens') || c.endsWith('_count') || c === 'elapsed_ms') return integer(v);
      return escapeHtml(v);
    }}
    load().catch(error => document.body.insertAdjacentHTML('beforeend', '<pre>' + error.message + '</pre>'));
  </script>
</body>
</html>"""


def _validate_lesson_session_payload(lesson_id: str, request: LessonSessionUpsertRequest) -> None:
    state_lesson_id = request.state.get("lesson_id")
    if state_lesson_id != lesson_id:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="State lesson_id must match path.")

    phase = request.state.get("phase")
    valid_phases = {
        "notStarted",
        "not_started",
        "generated",
        "listening",
        "comprehension",
        "discussion",
        "translation",
        "completed",
    }
    if phase not in valid_phases:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Invalid lesson phase.")

    phases_requiring_generated_lesson = {"generated", "listening", "comprehension", "discussion", "translation"}
    if phase in phases_requiring_generated_lesson and request.generated_lesson is None:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="generated_lesson is required once a lesson has generated content.",
        )

    if request.generated_lesson is not None:
        try:
            project_reference_dialogue(request.generated_lesson, expected_lesson_id=lesson_id)
        except SpeakingContextError as error:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail=str(error),
            ) from error

    for message in request.messages:
        if message.get("lesson_id") != lesson_id:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Message lesson_id must match path.",
            )
        if message.get("role") not in {"user", "assistant"}:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Invalid message role.")


def _record_translation_lookup_if_present(
    *,
    database: Database,
    user_id: int,
    lookup: TranslationLookupRequest | None,
    source_kind: str,
    source_id: str,
) -> None:
    if lookup is None:
        return
    selected = lookup.selected_text.strip()
    if not selected or not source_id:
        return
    event = database.create_translation_lookup_event(
        user_id=user_id,
        source_kind=source_kind,
        source_id=source_id,
        source_surface=lookup.source_surface,
        selected_text=selected,
        normalized_text=" ".join(selected.casefold().split()),
        surrounding_text=lookup.surrounding_text,
        visible_course_level=lookup.visible_course_level,
        request_created_at=lookup.created_at,
    )
    snapshot = build_translation_lookup_evaluation_snapshot(
        database=database,
        catalog=get_learning_catalog(),
        user_id=user_id,
        lookup_event=event,
    )
    database.enqueue_translation_lookup_evaluation(
        user_id=user_id,
        lookup_event_id=int(event["id"]),
        snapshot=snapshot,
    )
