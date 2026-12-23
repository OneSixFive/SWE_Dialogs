from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from app.auth import get_database, get_settings, issue_session_token
from app.config import Settings
from app.db import Database
from app.main import app


LESSON_ID = "b1_stage_1_week_1_day_1"


def _make_client(tmp_path: Path) -> tuple[TestClient, Database, Settings]:
    db_path = tmp_path / "dialogue-translation-test.db"
    settings = Settings(
        openai_api_key="test-openai-key",
        gemini_api_key="",
        app_jwt_secret="test-jwt-secret",
        apple_client_id="dima.SWE-Dialogs",
        database_path=db_path,
        shared_audio_directory=tmp_path / "shared_audio",
        shared_lesson_artifacts_enabled=True,
    )
    database = Database(db_path)
    app.dependency_overrides[get_settings] = lambda: settings
    app.dependency_overrides[get_database] = lambda: database
    return TestClient(app), database, settings


def _auth_header(settings: Settings, subject: str) -> dict[str, str]:
    token = issue_session_token(subject, settings)
    return {"Authorization": f"Bearer {token}"}


def _generated_lesson() -> dict:
    return {
        "lesson_id": LESSON_ID,
        "dialogue": [
            {"speaker": "Anna", "text": "Hej Erik! Ska vi ta bussen i dag?"},
            {"speaker": "Erik", "text": "Ja gärna, det regnar ju ute."},
        ],
        "comprehension_questions": [
            {"id": "q1", "question_sv": "Vad ska de ta?", "answer_key_sv": "Bussen"},
        ],
    }


def test_dialogue_translation_prefetched_and_cached(tmp_path: Path, monkeypatch):
    client, database, settings = _make_client(tmp_path)
    try:
        user_a = database.find_or_create_user("trans-user-a", None)
        user_b = database.find_or_create_user("trans-user-b", None)
        translation_calls = 0

        async def fake_generate(*_args, **_kwargs):
            return _generated_lesson()

        async def fake_structured(*_args, **kwargs):
            nonlocal translation_calls
            translation_calls += 1
            assert kwargs["model"] == settings.speaker_translation_model
            assert kwargs["reasoning_effort"] == settings.speaker_translation_reasoning_effort
            assert kwargs["request_name"] == "dialogue_translation"
            return {
                "translations": [
                    "Hi Erik! Shall we take the bus today?",
                    "Yes please, it's raining outside.",
                ],
                "question_translations": [
                    "What are they going to take?",
                ],
            }

        monkeypatch.setattr("app.main.generate_lesson", fake_generate)
        monkeypatch.setattr("app.dialogue_translation.send_structured_request", fake_structured)

        resolved = client.post(
            "/lessons/artifacts/resolve",
            json={"lesson_id": LESSON_ID, "mode": "shared", "request_audio": False},
            headers=_auth_header(settings, user_a.apple_sub),
        )
        assert resolved.status_code == 200
        artifact_id = resolved.json()["artifact"]["id"]

        # First user fetches translation (awaits or reads the prefetched result).
        first = client.get(
            f"/me/lesson-sessions/{LESSON_ID}/dialogue-translation",
            params={"artifact_id": artifact_id},
            headers=_auth_header(settings, user_a.apple_sub),
        )
        assert first.status_code == 200
        assert first.json() == {
            "artifact_id": artifact_id,
            "translations": [
                "Hi Erik! Shall we take the bus today?",
                "Yes please, it's raining outside.",
            ],
            "question_translations": [
                "What are they going to take?",
            ],
        }

        # Second user shares the same artifact and hits the SQLite cache without another LLM call.
        second = client.get(
            f"/me/lesson-sessions/{LESSON_ID}/dialogue-translation",
            params={"artifact_id": artifact_id},
            headers=_auth_header(settings, user_b.apple_sub),
        )
        assert second.status_code == 200
        assert second.json()["translations"] == first.json()["translations"]
        assert translation_calls == 1
    finally:
        app.dependency_overrides.clear()


def test_dialogue_translation_rejects_mismatched_count(tmp_path: Path, monkeypatch):
    client, database, settings = _make_client(tmp_path)
    try:
        user = database.find_or_create_user("trans-mismatch-user", None)

        async def fake_generate(*_args, **_kwargs):
            return _generated_lesson()

        async def bad_structured(*_args, **_kwargs):
            return {"translations": ["Only one line"], "question_translations": ["Q1"]}

        monkeypatch.setattr("app.main.generate_lesson", fake_generate)
        monkeypatch.setattr("app.dialogue_translation.send_structured_request", bad_structured)

        resolved = client.post(
            "/lessons/artifacts/resolve",
            json={"lesson_id": LESSON_ID, "mode": "shared", "request_audio": False},
            headers=_auth_header(settings, user.apple_sub),
        )
        assert resolved.status_code == 200
        artifact_id = resolved.json()["artifact"]["id"]

        response = client.get(
            f"/me/lesson-sessions/{LESSON_ID}/dialogue-translation",
            params={"artifact_id": artifact_id},
            headers=_auth_header(settings, user.apple_sub),
        )
        assert response.status_code == 502
    finally:
        app.dependency_overrides.clear()


def test_dialogue_translation_returns_404_when_missing(tmp_path: Path):
    client, database, settings = _make_client(tmp_path)
    try:
        user = database.find_or_create_user("trans-missing-user", None)
        response = client.get(
            f"/me/lesson-sessions/{LESSON_ID}/dialogue-translation",
            headers=_auth_header(settings, user.apple_sub),
        )
        assert response.status_code == 404
    finally:
        app.dependency_overrides.clear()
