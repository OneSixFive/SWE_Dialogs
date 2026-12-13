"""Onboarding: guest accounts and the placement test driven by the Level assessor.

A new learner gets a guest account (no sign-in): the app keeps a random device
secret and trades it for a session at `POST /auth/guest`, again whenever the
session expires. Signing in later from Mer links Apple/Google to that account
(see `android_auth._link`).

The placement test shows at most `MAX_QUESTIONS` short English sentences from
`Materials/Placement/Assessment_sentences.json`. The backend picks the first
one; after each answer the Level assessor grades it and either picks the next
sentence or places the learner at a Level, Stage and Week (Week 1 unless the
test showed the earlier weeks of that stage). Applying the placement marks
every lesson before Day 1 of that week done (lessons only, not Speaking), so
the path opens there.
"""

from __future__ import annotations

import hashlib
import json
import logging
import random
import secrets
import time
from collections import deque
from datetime import UTC, datetime, timedelta
from functools import lru_cache
from typing import Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, Field

from .auth import CurrentUser, get_database, get_settings, issue_session_token, require_user
from .config import REPO_ROOT, Settings
from .db import Database
from .learning_catalog import get_learning_catalog
from .models import AppleAuthResponse
from .openai_client import (
    json_string,
    response_input_item,
    send_structured_request,
    supports_explicit_prompt_cache,
)

logger = logging.getLogger("uvicorn.error")

PLACEMENT_DIR = REPO_ROOT / "Materials" / "Placement"
PROMPT_PATH = REPO_ROOT / "Materials" / "Level_assessor_prompt.md"
LEVEL_ASSESSOR_PROMPT_CACHE_KEY = "svenska_level_assessor_v1"
MAX_QUESTIONS = 5
MAX_ANSWER_CHARS = 400
# Placement tests one account may start per day (each costs up to MAX_QUESTIONS - 1 model calls).
MAX_TESTS_PER_DAY = 5
# New guest accounts per client IP per hour; existing guests renewing a session are not counted.
GUEST_CREATIONS_PER_HOUR = 10
GUEST_SUBJECT_PREFIX = "guest:"
# The first sentence comes from the middle of the ladder, so one answer already halves it.
FIRST_SENTENCE_IDS = ("b1s3w1a", "b1s3w2a", "b1s3w3a")
STAGES = [(level, stage) for level in ("B1", "B2") for stage in (1, 2, 3, 4)]
GRADES = ("correct", "minor_errors", "target_wrong", "failed")

guest_router = APIRouter(prefix="/auth")
router = APIRouter(prefix="/me/placement")

_guest_creations: dict[str, deque[float]] = {}
_answers_in_flight: set[str] = set()


# Guest accounts


class GuestAuthRequest(BaseModel):
    device_secret: str = Field(pattern=r"^[A-Za-z0-9_-]{43}$")


def guest_subject(device_secret: str) -> str:
    return GUEST_SUBJECT_PREFIX + hashlib.sha256(device_secret.encode("ascii")).hexdigest()


def is_guest_subject(subject: str) -> bool:
    return subject.startswith(GUEST_SUBJECT_PREFIX)


def is_guest_only(database: Database, user_id: int) -> bool:
    subjects = database.user_identity_subjects(user_id)
    return bool(subjects) and all(is_guest_subject(subject) for subject in subjects)


@guest_router.post("/guest", response_model=AppleAuthResponse)
def auth_guest(
    body: GuestAuthRequest,
    request: Request,
    settings: Settings = Depends(get_settings),
    database: Database = Depends(get_database),
) -> AppleAuthResponse:
    from .android_auth import user_summary

    subject = guest_subject(body.device_secret)
    user = database.find_user_by_apple_sub(subject)
    if user is None:
        _check_guest_rate(_client_ip(request))
        user = database.find_or_create_user(subject, None)
        logger.info("guest_account_created user_id=%s", user.id)
    return AppleAuthResponse(session_token=issue_session_token(subject, settings), user=user_summary(database, user))


def _client_ip(request: Request) -> str:
    forwarded = request.headers.get("x-forwarded-for", "")
    if forwarded:
        return forwarded.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def _check_guest_rate(ip: str) -> None:
    now = time.monotonic()
    window = _guest_creations.setdefault(ip, deque())
    while window and now - window[0] > 3600:
        window.popleft()
    if len(window) >= GUEST_CREATIONS_PER_HOUR:
        raise HTTPException(status_code=429, detail="För många nya konton. Försök igen senare.")
    window.append(now)


# Placement test


class PlacementSentence(BaseModel):
    id: str
    english: str


class PlacementResult(BaseModel):
    level: Literal["B1", "B2"]
    stage: int
    week: int = 1
    lesson_id: str
    message: str


class PlacementResponse(BaseModel):
    assessment_id: str
    status: Literal["asking", "placed", "applied"]
    question_number: int
    max_questions: int = MAX_QUESTIONS
    sentence: PlacementSentence | None = None
    result: PlacementResult | None = None


class PlacementAnswerRequest(BaseModel):
    question_number: int = Field(ge=1, le=MAX_QUESTIONS)
    answer: str = Field(default="", max_length=MAX_ANSWER_CHARS)
    skipped: bool = False


class PlacementApplyResponse(BaseModel):
    lesson_id: str
    completed_count: int


@lru_cache(maxsize=1)
def _pool() -> dict[str, dict[str, Any]]:
    document = json.loads((PLACEMENT_DIR / "Assessment_sentences.json").read_text(encoding="utf-8"))
    return {sentence["id"]: sentence for sentence in document["sentences"]}


def _requirements() -> str:
    return (PLACEMENT_DIR / "Placement_requirements.md").read_text(encoding="utf-8")


def _pool_document() -> str:
    """The pool as the assessor sees it: everything but the authoring note."""
    sentences = [
        {key: sentence[key] for key in ("id", "level", "stage", "week", "en", "sv", "tests")}
        for sentence in _pool().values()
    ]
    return json_string(sentences)


def _stage_index(level: str, stage: int) -> int:
    return STAGES.index((level, stage))


def _sentence_stage_index(sentence_id: str) -> int:
    sentence = _pool()[sentence_id]
    return _stage_index(sentence["level"], int(sentence["stage"]))


def _placed_lesson_id(level: str, stage: int, week: int) -> str:
    return f"{level.lower()}_stage_{stage}_week_{week}_day_1"


def _response(assessment_id: str, status: str, state: dict[str, Any]) -> PlacementResponse:
    items = state["items"]
    sentence = None
    if status == "asking":
        current = _pool()[state["current_sentence_id"]]
        sentence = PlacementSentence(id=current["id"], english=current["en"])
    result = PlacementResult(**state["result"]) if state.get("result") else None
    return PlacementResponse(
        assessment_id=assessment_id,
        status=status,  # type: ignore[arg-type]
        question_number=min(len(items) + 1, MAX_QUESTIONS) if status == "asking" else len(items),
        sentence=sentence,
        result=result,
    )


@router.post("", response_model=PlacementResponse)
def start_placement(
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> PlacementResponse:
    since = (datetime.now(UTC) - timedelta(days=1)).isoformat(timespec="microseconds").replace("+00:00", "Z")
    if database.count_placement_assessments_since(user_id=current_user.user_id, since=since) >= MAX_TESTS_PER_DAY:
        raise HTTPException(status_code=429, detail="Du har gjort testet många gånger idag. Försök igen imorgon.")
    assessment_id = secrets.token_urlsafe(16)
    state = {"items": [], "current_sentence_id": random.choice(FIRST_SENTENCE_IDS), "result": None}
    database.create_placement_assessment(assessment_id=assessment_id, user_id=current_user.user_id, state=state)
    return _response(assessment_id, "asking", state)


@router.get("/{assessment_id}", response_model=PlacementResponse)
def get_placement(
    assessment_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> PlacementResponse:
    found = database.placement_assessment(assessment_id=assessment_id, user_id=current_user.user_id)
    if found is None:
        raise HTTPException(status_code=404, detail="Placement test not found.")
    return _response(assessment_id, *found)


@router.post("/{assessment_id}/answers", response_model=PlacementResponse)
async def answer_placement(
    assessment_id: str,
    body: PlacementAnswerRequest,
    current_user: CurrentUser = Depends(require_user),
    settings: Settings = Depends(get_settings),
    database: Database = Depends(get_database),
) -> PlacementResponse:
    found = database.placement_assessment(assessment_id=assessment_id, user_id=current_user.user_id)
    if found is None:
        raise HTTPException(status_code=404, detail="Placement test not found.")
    status, state = found
    items: list[dict[str, Any]] = state["items"]
    # A retried request for an answer that already went through gets the stored outcome.
    if status != "asking" or body.question_number != len(items) + 1:
        if body.question_number == len(items):
            return _response(assessment_id, status, state)
        raise HTTPException(status_code=409, detail="Placement test has moved on.")
    if assessment_id in _answers_in_flight:
        raise HTTPException(status_code=409, detail="The previous answer is still being checked.")

    answer = " ".join(body.answer.split())
    skipped = body.skipped or not answer
    item = {"sentence_id": state["current_sentence_id"], "answer": None if skipped else answer, "skipped": skipped}
    _answers_in_flight.add(assessment_id)
    try:
        decision = await _assess(settings, database, current_user.user_id, assessment_id, [*items, item])
    finally:
        _answers_in_flight.discard(assessment_id)

    item["grade"] = decision["grade"]
    item["grade_note"] = decision["grade_note"]
    items.append(item)
    if decision["decision"] == "place":
        level, stage, week = decision["level"], decision["stage"], decision["week"]
        state["result"] = {
            "level": level,
            "stage": stage,
            "week": week,
            "lesson_id": _placed_lesson_id(level, stage, week),
            "message": decision["learner_message"],
        }
        state["current_sentence_id"] = None
        status = "placed"
    else:
        state["current_sentence_id"] = decision["next_sentence_id"]
    database.update_placement_assessment(
        assessment_id=assessment_id, user_id=current_user.user_id, status=status, state=state
    )
    logger.info(
        "placement_answer assessment=%s n=%s sentence=%s grade=%s decision=%s next=%s placed=%s",
        assessment_id,
        len(items),
        item["sentence_id"],
        item["grade"],
        decision["decision"],
        decision.get("next_sentence_id"),
        f"{decision.get('level')}S{decision.get('stage')}W{decision.get('week')}" if status == "placed" else None,
    )
    return _response(assessment_id, status, state)


@router.post("/{assessment_id}/apply", response_model=PlacementApplyResponse)
def apply_placement(
    assessment_id: str,
    current_user: CurrentUser = Depends(require_user),
    database: Database = Depends(get_database),
) -> PlacementApplyResponse:
    found = database.placement_assessment(assessment_id=assessment_id, user_id=current_user.user_id)
    if found is None:
        raise HTTPException(status_code=404, detail="Placement test not found.")
    status, state = found
    if status not in {"placed", "applied"} or not state.get("result"):
        raise HTTPException(status_code=409, detail="Placement test is not finished.")
    lesson_id = state["result"]["lesson_id"]
    catalog = get_learning_catalog()
    order = catalog.lesson_order.get(lesson_id)
    if order is None:
        raise HTTPException(status_code=500, detail="Placed lesson is missing from the curriculum.")
    earlier = [lesson.lesson_id for lesson in catalog.lessons[:order]]
    changed = database.mark_lessons_completed_by_placement(user_id=current_user.user_id, lesson_ids=earlier)
    if status != "applied":
        database.update_placement_assessment(
            assessment_id=assessment_id, user_id=current_user.user_id, status="applied", state=state
        )
    logger.info("placement_applied assessment=%s lesson=%s marked=%s", assessment_id, lesson_id, changed)
    return PlacementApplyResponse(lesson_id=lesson_id, completed_count=len(earlier))


# The Level assessor


def level_assessor_schema() -> dict[str, Any]:
    return {
        "type": "json_schema",
        "name": "level_assessor_decision",
        "strict": True,
        "schema": {
            "type": "object",
            "additionalProperties": False,
            "properties": {
                "grade": {"type": "string", "enum": list(GRADES)},
                "grade_note": {"type": "string"},
                "decision": {"type": "string", "enum": ["ask", "place"]},
                "next_sentence_id": {"type": ["string", "null"]},
                "level": {"type": ["string", "null"]},
                "stage": {"type": ["integer", "null"]},
                "week": {"type": ["integer", "null"]},
                "learner_message": {"type": ["string", "null"]},
            },
            "required": [
                "grade",
                "grade_note",
                "decision",
                "next_sentence_id",
                "level",
                "stage",
                "week",
                "learner_message",
            ],
        },
    }


async def _assess(
    settings: Settings,
    database: Database,
    user_id: int,
    assessment_id: str,
    items: list[dict[str, Any]],
) -> dict[str, Any]:
    pool = _pool()
    must_place = len(items) >= MAX_QUESTIONS
    test_so_far = [
        {
            "sentence_id": item["sentence_id"],
            "stage": f"{pool[item['sentence_id']]['level']} Stage {pool[item['sentence_id']]['stage']}",
            "week": pool[item["sentence_id"]]["week"],
            "english": pool[item["sentence_id"]]["en"],
            **({"skipped": True} if item["skipped"] else {"answer": item["answer"]}),
            **({"your_grade": item["grade"]} if "grade" in item else {}),
        }
        for item in items
    ]
    test_state = {
        "answers_given": len(items),
        "answers_left": MAX_QUESTIONS - len(items),
        "must_place": must_place,
    }
    model = settings.level_assessor_model
    explicit_cache = supports_explicit_prompt_cache(model)
    # Stable prefix first (prompt, requirements, pool), then this test's answers and state.
    input_value = [
        response_input_item("PLACEMENT_REQUIREMENTS", _requirements()),
        response_input_item("ASSESSMENT_SENTENCES", _pool_document(), cache_breakpoint=explicit_cache),
        response_input_item("TEST_SO_FAR", json_string(test_so_far)),
        response_input_item("TEST_STATE", json_string(test_state)),
    ]
    decision = await send_structured_request(
        settings,
        request_role="Level Assessor",
        user_id=user_id,
        request_name="level_assessor",
        lesson_id=assessment_id,
        model=model,
        reasoning_effort=settings.level_assessor_reasoning_effort,
        instructions=PROMPT_PATH.read_text(encoding="utf-8"),
        input_value=input_value,
        schema=level_assessor_schema(),
        max_output_tokens=3_000,
        prompt_cache_key=LEVEL_ASSESSOR_PROMPT_CACHE_KEY,
        explicit_prompt_cache=explicit_cache,
        prompt_version="level_assessor_v1",
        usage_recorder=database.record_openai_usage,
    )
    return _checked_decision(decision, items, must_place)


def _checked_decision(decision: dict[str, Any], items: list[dict[str, Any]], must_place: bool) -> dict[str, Any]:
    """Keeps the assessor inside the rules; repairs a bad pick instead of failing the learner's test."""
    grade = decision.get("grade") if decision.get("grade") in GRADES else ("failed" if items[-1]["skipped"] else "target_wrong")
    checked = {
        "grade": grade,
        "grade_note": str(decision.get("grade_note") or "")[:300],
        "decision": "place" if must_place or decision.get("decision") == "place" else "ask",
        "next_sentence_id": None,
        "level": None,
        "stage": None,
        "week": None,
        "learner_message": None,
    }
    graded = [*items[:-1], {**items[-1], "grade": grade}]
    if checked["decision"] == "ask":
        used = {item["sentence_id"] for item in items}
        next_id = decision.get("next_sentence_id")
        if next_id not in _pool() or next_id in used:
            next_id = _fallback_next_sentence(graded, used)
            logger.warning("level_assessor_bad_next_sentence got=%r using=%s", decision.get("next_sentence_id"), next_id)
        checked["next_sentence_id"] = next_id
        return checked

    level, stage = decision.get("level"), decision.get("stage")
    if (level, stage) not in STAGES:
        level, stage = STAGES[_fallback_stage_index(graded)]
        logger.warning("level_assessor_bad_placement got=%r/%r using=%sS%s", decision.get("level"), decision.get("stage"), level, stage)
    checked["level"], checked["stage"] = level, stage
    week = decision.get("week")
    checked["week"] = week if week in (1, 2, 3, 4) and (level, stage) == (decision.get("level"), decision.get("stage")) else 1
    message = str(decision.get("learner_message") or "").strip()
    checked["learner_message"] = message[:400] or "Bra jobbat! Vi börjar där du kan lära dig mest."
    return checked


def _passed(item: dict[str, Any]) -> bool:
    return item.get("grade") in {"correct", "minor_errors"}


def _fallback_stage_index(items: list[dict[str, Any]]) -> int:
    """Just above the highest stage passed, but never above the lowest stage failed."""
    passed = [_sentence_stage_index(item["sentence_id"]) for item in items if _passed(item)]
    failed = [_sentence_stage_index(item["sentence_id"]) for item in items if not _passed(item)]
    index = max(passed) + 1 if passed else 0
    if failed:
        index = min(index, min(failed))
    return max(0, min(index, len(STAGES) - 1))


def _fallback_next_sentence(items: list[dict[str, Any]], used: set[str]) -> str:
    last = items[-1]
    step = 2 if _passed(last) else -2
    target = max(0, min(_sentence_stage_index(last["sentence_id"]) + step, len(STAGES) - 1))
    candidates = sorted(
        (sentence_id for sentence_id in _pool() if sentence_id not in used),
        key=lambda sentence_id: (abs(_sentence_stage_index(sentence_id) - target), sentence_id),
    )
    return candidates[0]
