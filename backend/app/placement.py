"""Onboarding: guest accounts and the placement test driven by the Level assessor.

A new learner gets a guest account (no sign-in): the app keeps a random device
secret and trades it for a session at `POST /auth/guest`, again whenever the
session expires. Signing in later from Mer links Apple/Google to that account
(see `android_auth._link`).

The placement test shows at most `MAX_QUESTIONS` short English sentences from
`Materials/Placement/Assessment_sentences.json`. The backend picks the first
one; after each answer the Level assessor grades it and either picks the next
sentence or places the learner at a Level, Stage and Week. Applying the
placement marks every lesson before Day 1 of that week done (lessons only, not
Speaking), so the path opens there.

Adaptive testing: the backend keeps a Bayesian posterior over the 48 course
weeks (where the learner should start), updated from each grade with a simple
item-response model. For every grade the assessor might give, it works out the
next sentences that would shrink the posterior's entropy the most (expected
information gain) and the placement the posterior would support. The assessor
judges the Swedish, then picks from the options that match its grade. The LLM
does the language judgment; the arithmetic stays in code.
"""

from __future__ import annotations

import hashlib
import json
import logging
import math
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
LEVEL_ASSESSOR_PROMPT_CACHE_KEY = "svenska_level_assessor_v2"
MAX_QUESTIONS = 5
MAX_ANSWER_CHARS = 400
# Placement tests one account may start per day (each costs up to MAX_QUESTIONS - 1 model calls).
MAX_TESTS_PER_DAY = 5
# New guest accounts per client IP per hour; existing guests renewing a session are not counted.
GUEST_CREATIONS_PER_HOUR = 10
GUEST_SUBJECT_PREFIX = "guest:"
# The first sentence is one of the few most informative ones under the flat prior.
FIRST_SENTENCE_CHOICES = 3
STAGES = [(level, stage) for level in ("A2", "B1", "B2") for stage in (1, 2, 3, 4)]
GRADES = ("correct", "other_structure", "minor_errors", "target_wrong", "failed")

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
    level: Literal["A2", "B1", "B2"]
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
    recommendation_only: bool = False,
) -> PlacementResponse:
    since = (datetime.now(UTC) - timedelta(days=1)).isoformat(timespec="microseconds").replace("+00:00", "Z")
    if database.count_placement_assessments_since(user_id=current_user.user_id, since=since) >= MAX_TESTS_PER_DAY:
        raise HTTPException(status_code=429, detail="Du har gjort testet många gånger idag. Försök igen imorgon.")
    assessment_id = secrets.token_urlsafe(16)
    # The most informative first sentence under the flat prior; ties broken at random
    # so learners do not all see the same opening sentence.
    first = random.choice(_ranked_candidates(_posterior([]), set(), None)[:FIRST_SENTENCE_CHOICES])[0]
    state = {
        "items": [],
        "current_sentence_id": first,
        "result": None,
        "recommendation_only": recommendation_only,
    }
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
        if skipped and len(items) + 1 < MAX_QUESTIONS:
            # "Jag vet inte" needs no judging; the model is only called when a placement message is due.
            decision = _skipped_decision([*items, item])
        else:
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
    if state.get("recommendation_only"):
        raise HTTPException(status_code=409, detail="This placement test only provides a recommendation.")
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
            "position": _week_label(_sentence_position(item["sentence_id"])),
            "english": pool[item["sentence_id"]]["en"],
            **({"skipped": True} if item["skipped"] else {"answer": item["answer"]}),
            **({"your_grade": item["grade"]} if "grade" in item else {}),
        }
        for item in items
    ]
    options = _options_by_grade(items)
    test_state = {
        "answers_given": len(items),
        "answers_left": MAX_QUESTIONS - len(items),
        "must_place": must_place,
    }
    model = settings.level_assessor_model
    explicit_cache = supports_explicit_prompt_cache(model)
    # Stable prefix first (prompt, requirements, pool), then this test's answers, options and state.
    input_value = [
        response_input_item("PLACEMENT_REQUIREMENTS", _requirements()),
        response_input_item("ASSESSMENT_SENTENCES", _pool_document(), cache_breakpoint=explicit_cache),
        response_input_item("TEST_SO_FAR", json_string(test_so_far)),
        response_input_item("OPTIONS_BY_GRADE", json_string(options)),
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
        max_output_tokens=4_000,
        prompt_cache_key=LEVEL_ASSESSOR_PROMPT_CACHE_KEY,
        explicit_prompt_cache=explicit_cache,
        prompt_version="level_assessor_v3",
        usage_recorder=database.record_openai_usage,
    )
    return _checked_decision(decision, items, options)


def _skipped_decision(items: list[dict[str, Any]]) -> dict[str, Any]:
    option = _options_by_grade(items)["failed"]
    return {
        "grade": "failed",
        "grade_note": "skipped",
        "decision": "ask",
        "next_sentence_id": option["next_sentence_choices"][0]["sentence_id"],
        "level": None,
        "stage": None,
        "week": None,
        "learner_message": None,
    }


def _checked_decision(
    decision: dict[str, Any], items: list[dict[str, Any]], options: dict[str, dict[str, Any]]
) -> dict[str, Any]:
    """Keeps the assessor inside the options for its grade; repairs a bad pick instead of failing the test."""
    grade = decision.get("grade") if decision.get("grade") in GRADES else ("failed" if items[-1]["skipped"] else "target_wrong")
    option = options[grade]
    checked: dict[str, Any] = {
        "grade": grade,
        "grade_note": str(decision.get("grade_note") or "")[:300],
        "decision": "ask",
        "next_sentence_id": None,
        "level": None,
        "stage": None,
        "week": None,
        "learner_message": None,
    }
    wants_place = decision.get("decision") == "place"
    if option["must_place"] or (wants_place and option["may_place"]):
        allowed = range(option["placement"]["earliest_position"], option["placement"]["latest_position"] + 1)
        chosen = _position_of(decision.get("level"), decision.get("stage"), decision.get("week"))
        if chosen not in allowed:
            if chosen is not None:
                logger.warning("level_assessor_placement_outside_range got=%s allowed=%s", chosen, allowed)
            chosen = option["placement"]["suggested_position"]
        level, stage, week = _position_parts(chosen)
        message = str(decision.get("learner_message") or "").strip()
        checked.update(
            decision="place",
            level=level,
            stage=stage,
            week=week,
            learner_message=message[:400] or "Bra jobbat! Vi börjar där du kan lära dig mest.",
        )
        return checked

    choices = [candidate["sentence_id"] for candidate in option["next_sentence_choices"]]
    next_id = decision.get("next_sentence_id")
    if next_id not in choices:
        logger.warning("level_assessor_next_sentence_not_offered got=%r using=%s", next_id, choices[0])
        next_id = choices[0]
    checked["next_sentence_id"] = next_id
    return checked


# Adaptive testing: a posterior over the 48 course weeks.
#
# theta = the week the learner should start at (0 = A2 Stage 1 Week 1, 47 = B2 Stage 4 Week 4).
# A learner at theta controls the sentences of earlier weeks. An item-response curve
# with guessing and slipping turns that into a pass probability, so one surprising
# answer moves the estimate without ruling anything out.

POSITIONS = len(STAGES) * 4
IRT_SLOPE = 1.1  # how sharply mastery switches on around a week
IRT_GUESS = 0.08  # passing a sentence from beyond one's level (cognates, luck)
IRT_SLIP = 0.12  # failing a sentence one does know (slips, an unknown word)
# How much each grade counts as a pass (minor errors mostly pass, a wrong target structure mostly fails).
# "other_structure": correct, natural Swedish that says the same thing without the tested
# structure; it shows general level but not the structure, so it counts as a weak pass.
GRADE_PASS_WEIGHT = {"correct": 1.0, "other_structure": 0.6, "minor_errors": 0.75, "target_wrong": 0.2, "failed": 0.0}
NEXT_SENTENCE_CHOICES = 3
# Stop early once this much of the posterior lies within one week either side of the suggestion.
EARLY_STOP_MIN_ANSWERS = 3
EARLY_STOP_MASS = 0.85
# Place a little low: going over known material is cheap, a stage that is too hard makes learners quit.
PLACEMENT_QUANTILE = 0.4
ALLOWED_RANGE_QUANTILES = (0.2, 0.6)


def _sentence_position(sentence_id: str) -> int:
    sentence = _pool()[sentence_id]
    return _stage_index(sentence["level"], int(sentence["stage"])) * 4 + int(sentence["week"]) - 1


def _position_parts(position: int) -> tuple[str, int, int]:
    level, stage = STAGES[position // 4]
    return level, stage, position % 4 + 1


def _position_of(level: Any, stage: Any, week: Any) -> int | None:
    if (level, stage) not in STAGES or week not in (1, 2, 3, 4):
        return None
    return _stage_index(level, stage) * 4 + week - 1


def _week_label(position: int) -> str:
    level, stage, week = _position_parts(position)
    return f"{level} Stage {stage} Week {week}"


def _pass_probability(theta: int, item_position: int) -> float:
    mastery = 1.0 / (1.0 + math.exp(-IRT_SLOPE * (theta - item_position - 0.5)))
    return IRT_GUESS + (1.0 - IRT_GUESS - IRT_SLIP) * mastery


def _update(posterior: list[float], item_position: int, pass_weight: float) -> list[float]:
    updated = []
    for theta, mass in enumerate(posterior):
        p = _pass_probability(theta, item_position)
        updated.append(mass * (p**pass_weight) * ((1.0 - p) ** (1.0 - pass_weight)))
    total = sum(updated)
    return [mass / total for mass in updated]


def _posterior(items: list[dict[str, Any]]) -> list[float]:
    posterior = [1.0 / POSITIONS] * POSITIONS
    for item in items:
        posterior = _update(posterior, _sentence_position(item["sentence_id"]), GRADE_PASS_WEIGHT[item["grade"]])
    return posterior


def _entropy(posterior: list[float]) -> float:
    return -sum(mass * math.log2(mass) for mass in posterior if mass > 0)


def _ranked_candidates(posterior: list[float], used: set[str], last_week: int | None) -> list[tuple[str, float]]:
    """Unused sentences by expected information gain (entropy drop, in bits) for a pass/fail answer."""
    current = _entropy(posterior)
    ranked = []
    for sentence_id in _pool():
        if sentence_id in used:
            continue
        position = _sentence_position(sentence_id)
        if position == last_week:
            continue  # vary the weeks; the same week twice tells little new
        p_pass = sum(mass * _pass_probability(theta, position) for theta, mass in enumerate(posterior))
        expected = p_pass * _entropy(_update(posterior, position, 1.0)) + (1 - p_pass) * _entropy(
            _update(posterior, position, 0.0)
        )
        ranked.append((sentence_id, current - expected))
    ranked.sort(key=lambda entry: (-entry[1], entry[0]))
    return ranked


def _quantile(posterior: list[float], q: float) -> int:
    running = 0.0
    for theta, mass in enumerate(posterior):
        running += mass
        if running >= q:
            return theta
    return POSITIONS - 1


def _placement_summary(posterior: list[float], any_pass: bool = True) -> dict[str, Any]:
    suggested = _quantile(posterior, PLACEMENT_QUANTILE)
    earliest = min(_quantile(posterior, ALLOWED_RANGE_QUANTILES[0]), suggested)
    latest = max(_quantile(posterior, ALLOWED_RANGE_QUANTILES[1]), suggested)
    # Measured before the all-fail guard below, so the guard never stops a test early.
    near = sum(posterior[max(0, suggested - 1) : suggested + 2])
    if not any_pass:
        # Nothing translated well: start at the very beginning (the posterior alone leaves
        # some mass above Week 1 because a failed sentence never fully rules a week out).
        suggested = earliest = latest = 0

    return {
        "suggested_position": suggested,
        "suggested": _week_label(suggested),
        "earliest_position": earliest,
        "earliest": _week_label(earliest),
        "latest_position": latest,
        "latest": _week_label(latest),
        "probability_within_one_week": round(near, 2),
    }


def _options_by_grade(items: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """For each grade of the newest answer: the posterior's placement and the best next sentences."""
    used = {item["sentence_id"] for item in items}
    graded_before = items[:-1]
    last_week = _sentence_position(items[-1]["sentence_id"])
    options = {}
    for grade in GRADES:
        graded = [*graded_before, {**items[-1], "grade": grade}]
        posterior = _posterior(graded)
        any_pass = any(GRADE_PASS_WEIGHT[item["grade"]] >= 0.5 for item in graded)
        placement = _placement_summary(posterior, any_pass)
        must_place = len(items) >= MAX_QUESTIONS
        may_place = must_place or (
            len(items) >= EARLY_STOP_MIN_ANSWERS and placement["probability_within_one_week"] >= EARLY_STOP_MASS
        )
        choices = [] if must_place else _ranked_candidates(posterior, used, last_week)[:NEXT_SENTENCE_CHOICES]
        options[grade] = {
            "placement": placement,
            "may_place": may_place,
            "must_place": must_place,
            "next_sentence_choices": [
                {
                    "sentence_id": sentence_id,
                    "position": _week_label(_sentence_position(sentence_id)),
                    "information_gain_bits": round(gain, 2),
                }
                for sentence_id, gain in choices
            ],
        }
    return options
