from __future__ import annotations

import json
from pathlib import Path

from fastapi.testclient import TestClient

from app import placement
from app.auth import get_database, get_settings, issue_session_token
from app.config import REPO_ROOT, Settings
from app.db import Database
from app.learning_catalog import LearningCatalog, normalize_vocabulary_text
from app.learning_service import _is_practice_grammar_eligible
from app.main import app


def make_client(tmp_path: Path):
    settings = Settings(
        openai_api_key="test-key",
        gemini_api_key="test-gemini",
        app_jwt_secret="test-secret-key-with-at-least-32-bytes",
        apple_client_id="dima.SWE-Dialogs",
        database_path=tmp_path / "test.db",
    )
    database = Database(settings.database_path)
    app.dependency_overrides[get_database] = lambda: database
    app.dependency_overrides[get_settings] = lambda: settings
    client = TestClient(app)
    return client, database, settings


def test_placement_pool_covers_all_48_weeks_a2_to_b2():
    placement._pool.cache_clear()
    pool = placement._pool()

    assert placement.POSITIONS == 48
    assert len(pool) == 96
    positions = [placement._sentence_position(sid) for sid in pool]
    for pos in range(48):
        assert positions.count(pos) == 2, f"Expected 2 sentences at position {pos}"

    assert placement._position_parts(0) == ("A2", 1, 1)
    assert placement._position_parts(15) == ("A2", 4, 4)
    assert placement._position_parts(16) == ("B1", 1, 1)
    assert placement._position_parts(32) == ("B2", 1, 1)
    assert placement._position_parts(47) == ("B2", 4, 4)


def test_placement_all_failed_places_at_a2_stage_1_week_1():
    items = [{"sentence_id": "b1s1w1a", "grade": "failed"}]
    posterior = placement._posterior(items)
    summary = placement._placement_summary(posterior, any_pass=False)
    assert summary["suggested_position"] == 0
    assert summary["suggested"] == "A2 Stage 1 Week 1"


def test_apply_placement_marks_a2_done_when_placed_at_b1_start(tmp_path):
    try:
        client, database, settings = make_client(tmp_path)
        user = database.find_or_create_user("apple-placement-a2", None)
        headers = {"Authorization": f"Bearer {issue_session_token(user.apple_sub, settings)}"}

        database.create_placement_assessment(
            assessment_id="assess-b1",
            user_id=user.id,
            state={
                "items": [],
                "current_sentence_id": None,
                "result": {
                    "level": "B1",
                    "stage": 1,
                    "week": 1,
                    "lesson_id": "b1_stage_1_week_1_day_1",
                    "message": "Bra jobbat!",
                },
                "recommendation_only": False,
            },
        )
        database.update_placement_assessment(
            assessment_id="assess-b1",
            user_id=user.id,
            status="placed",
            state={
                "items": [],
                "current_sentence_id": None,
                "result": {
                    "level": "B1",
                    "stage": 1,
                    "week": 1,
                    "lesson_id": "b1_stage_1_week_1_day_1",
                    "message": "Bra jobbat!",
                },
                "recommendation_only": False,
            },
        )

        applied = client.post("/me/placement/assess-b1/apply", headers=headers)
        assert applied.status_code == 200
        assert applied.json() == {"lesson_id": "b1_stage_1_week_1_day_1", "completed_count": 112}

        # Curriculum endpoint serves all 336 lessons ordered A2 -> B1 -> B2
        curriculum = client.get("/curriculum", headers=headers)
        assert curriculum.status_code == 200
        body = curriculum.json()
        assert body["lesson_count"] == 336
        assert body["lessons"][0]["id"] == "a2_stage_1_week_1_day_1"
        assert body["lessons"][112]["id"] == "b1_stage_1_week_1_day_1"
        assert body["lessons"][224]["id"] == "b2_stage_1_week_1_day_1"
    finally:
        app.dependency_overrides.clear()


def test_core_conversation_words_exist_in_a2_lessons():
    catalog = LearningCatalog.load()
    words_by_stage: dict[tuple[str, int], set[str]] = {}
    for lesson in catalog.lessons:
        bucket = words_by_stage.setdefault((lesson.course_level, lesson.stage_number), set())
        for target in lesson.vocabulary_targets:
            bucket.add(normalize_vocabulary_text(target.display_text))

    doc = json.loads((REPO_ROOT / "Materials/Vocabulary/Core_conversation_words.json").read_text(encoding="utf-8"))
    a2_stages = [s for s in doc["stages"] if s["course_level"] == "A2"]
    assert len(a2_stages) == 4
    for stage in a2_stages:
        stage_words = words_by_stage[(stage["course_level"], stage["stage_number"])]
        for word in stage["words"]:
            assert normalize_vocabulary_text(word) in stage_words, f"Missing core word {word!r} in A2 stage {stage['stage_number']}"


def test_practice_grammar_eligibility_across_a2_b1_b2():
    assert not _is_practice_grammar_eligible({"source_level": "A2", "stage_number": 1}, {"course_level": "A2", "stage_number": 1})
    assert _is_practice_grammar_eligible({"source_level": "A2", "stage_number": 1}, {"course_level": "A2", "stage_number": 2})
    assert _is_practice_grammar_eligible({"source_level": "A2", "stage_number": 4}, {"course_level": "B1", "stage_number": 1})
    assert _is_practice_grammar_eligible({"source_level": "B1", "stage_number": 1}, {"course_level": "B1", "stage_number": 2})
    assert _is_practice_grammar_eligible({"source_level": "B1", "stage_number": 4}, {"course_level": "B2", "stage_number": 1})
    assert not _is_practice_grammar_eligible({"source_level": "A2", "stage_number": 4}, {"course_level": "B2", "stage_number": 1})


def test_mark_completed_and_reset_preserves_content(tmp_path):
    try:
        client, database, settings = make_client(tmp_path)
        user = database.find_or_create_user("apple-reset-test", None)
        headers = {"Authorization": f"Bearer {issue_session_token(user.apple_sub, settings)}"}

        # Save one lesson with generated dialogue + chat message, completed
        put_res = client.put(
            "/me/lesson-sessions/a2_stage_1_week_1_day_1",
            headers=headers,
            json={
                "state": {
                    "lesson_id": "a2_stage_1_week_1_day_1",
                    "phase": "completed",
                    "current_question_id": None,
                    "translation_quiz": None,
                    "current_translation_index": None,
                    "translation_attempts": [],
                    "mistake_notes": [],
                    "audio_file_name": None,
                    "is_completed": True,
                    "updated_at": "2026-12-24T12:00:00Z",
                },
                "generated_lesson": {
                    "lesson_id": "a2_stage_1_week_1_day_1",
                    "dialogue": [{"speaker": "Anna" if i % 2 == 0 else "Erik", "text": f"Rad {i}"} for i in range(20)],
                    "comprehension_questions": [
                        {"id": "q1", "question_sv": "Fråga 1?"},
                        {"id": "q2", "question_sv": "Fråga 2?"},
                        {"id": "q3", "question_sv": "Fråga 3?"},
                    ],
                    "generated_at": "2026-12-24T12:00:00Z",
                    "model": "test",
                    "schema_version": 1,
                },
                "messages": [
                    {
                        "id": "11111111-1111-1111-1111-111111111111",
                        "lesson_id": "a2_stage_1_week_1_day_1",
                        "role": "assistant",
                        "content": "Hej!",
                        "created_at": "2026-12-24T12:00:00Z",
                    }
                ],
                "client_updated_at": "2026-12-24T12:00:00Z",
                "base_server_updated_at": None,
            },
        )
        assert put_res.status_code == 200

        # Bulk mark earlier lessons completed
        mark_res = client.post(
            "/me/lesson-progress/mark-completed",
            headers=headers,
            json={
                "completed_lesson_ids": [
                    "a2_stage_1_week_1_day_1",
                    "a2_stage_1_week_1_day_2",
                    "a2_stage_1_week_1_day_3",
                ]
            },
        )
        assert mark_res.status_code == 200
        assert mark_res.json()["completed_count"] == 3
        assert mark_res.json()["current_lesson_id"] == "a2_stage_1_week_1_day_4"

        # Reset completed lessons without erasing generated_lesson or messages
        reset_res = client.post("/me/lesson-progress/reset-completed", headers=headers)
        assert reset_res.status_code == 200
        assert reset_res.json()["reset_count"] == 3
        assert reset_res.json()["current_lesson_id"] == "a2_stage_1_week_1_day_1"

        # Verify Day 1 kept its generated dialogue & chat message, but is no longer completed
        day1 = client.get("/me/lesson-sessions/a2_stage_1_week_1_day_1", headers=headers)
        assert day1.status_code == 200
        body = day1.json()
        assert body["state"]["is_completed"] is False
        assert body["state"]["phase"] == "generated"
        assert len(body["generated_lesson"]["dialogue"]) == 20
        assert len(body["messages"]) == 1
        assert body["messages"][0]["content"] == "Hej!"

        # Verify Day 2 (bare session) is also uncompleted with phase notStarted
        day2 = client.get("/me/lesson-sessions/a2_stage_1_week_1_day_2", headers=headers)
        assert day2.status_code == 200
        assert day2.json()["state"]["is_completed"] is False
        assert day2.json()["state"]["phase"] == "notStarted"
    finally:
        app.dependency_overrides.clear()
