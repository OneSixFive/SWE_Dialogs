from __future__ import annotations

import asyncio
import base64
import json
import struct
from pathlib import Path

import httpx
from fastapi.testclient import TestClient

from app import main
from app.auth import get_database, get_settings, issue_session_token
from app.config import Settings
from app.db import Database
from app.main import app
from app.speaking_service import (
    SPEAKER_TARGET_REPLIES,
    SpeakingContextError,
    SpeakingSessionLimitError,
    SpeakingSessionRegistry,
    build_speaker_instructions,
    project_reference_dialogue,
    project_speaking_lesson_context,
)
from app.speech_clients import Transcription


def test_reference_dialogue_projection_is_bounded_and_drops_unrelated_fields():
    generated = generated_lesson("b1_stage_1_week_1_day_1")
    generated["unrelated_injection"] = "must-not-reach-speaking"
    generated["dialogue"][0]["hidden"] = "also-must-not-reach-speaking"
    generated["dialogue"][0]["text"] = "  Hej!  "

    projected = project_reference_dialogue(
        generated,
        expected_lesson_id="b1_stage_1_week_1_day_1",
    )

    assert len(projected) == 20
    assert projected[0] == {"speaker": "Anna", "text": "Hej!"}
    assert all(set(line) == {"speaker", "text"} for line in projected)


def test_reference_dialogue_projection_rejects_invalid_shape():
    generated = generated_lesson("b1_stage_1_week_1_day_1")
    generated["dialogue"][4]["speaker"] = "System"

    try:
        project_reference_dialogue(generated, expected_lesson_id="b1_stage_1_week_1_day_1")
    except SpeakingContextError as error:
        assert "invalid speaker" in str(error)
    else:
        raise AssertionError("Expected invalid dialogue speaker to be rejected.")


def test_speaking_lesson_context_keeps_only_conversation_guidance():
    lesson = main.get_learning_catalog().lesson("b1_stage_1_week_1_day_2")
    assert lesson is not None

    context = project_speaking_lesson_context(lesson)

    assert set(context) == {
        "id",
        "difficulty",
        "communicative_goal",
        "scenario",
        "grammar_focus",
        "rough_structure",
    }
    assert set(context["grammar_focus"]) == {"name", "description"}
    assert set(context["rough_structure"]) == {"opening", "middle", "ending"}
    assert context["grammar_focus"]["name"] == "V2 word order after time expressions"
    assert "model_examples" not in context["grammar_focus"]
    assert "desired_presence" not in context["grammar_focus"]


def test_speaking_instructions_include_only_projected_lesson_and_dialogue():
    lesson = main.get_learning_catalog().lesson("b1_stage_1_week_1_day_2")
    assert lesson is not None
    generated = generated_lesson(lesson.lesson_id)
    generated["unrelated_injection"] = "must-not-reach-speaking"
    generated["dialogue"][0]["hidden"] = "also-must-not-reach-speaking"

    instructions = build_speaker_instructions(lesson, generated)

    assert "The practice is tightly led" in instructions
    assert "`closing_if_accepted`" in instructions
    assert "exactly two short sentences" in instructions
    assert "Stop right after the prompt" in instructions
    assert "ROLE_GUIDANCE" not in instructions
    assert '"communicative_goal"' in instructions
    assert '"grammar_focus"' in instructions
    assert '"rough_structure"' in instructions
    assert '"translation_quiz"' not in instructions
    assert '"comprehension_questions"' not in instructions
    assert '"model_examples"' not in instructions
    assert '"desired_presence"' not in instructions
    assert '"useful_chunks"' not in instructions
    assert '"repetition"' not in instructions
    assert "Använd två eller tre korta meningar per vanlig tur" not in instructions
    assert "Använd lektionens grammatik, ord och fraser naturligt" not in instructions
    assert "gestalta den själv" not in instructions
    assert '"speaker":"Anna"' in instructions
    assert "must-not-reach-speaking" not in instructions
    assert "also-must-not-reach-speaking" not in instructions


def test_registry_enforces_active_lease_cooldown_and_window():
    now = [100.0]
    registry = SpeakingSessionRegistry(clock=lambda: now[0])
    lease = registry.begin(
        7,
        lesson_id="lesson-a",
        instructions="test",
        transcription_context="test",
        timeout_seconds=600,
        cooldown_seconds=10,
        window_seconds=600,
        max_starts_per_window=2,
    )

    try:
        registry.begin(
            7,
            lesson_id="lesson-a",
            instructions="test",
            transcription_context="test",
            timeout_seconds=600,
            cooldown_seconds=10,
            window_seconds=600,
            max_starts_per_window=2,
        )
    except SpeakingSessionLimitError as error:
        assert error.status_code == 409
    else:
        raise AssertionError("Expected active lease rejection.")

    registry.finish(7, "lesson-a", lease.session_id)
    try:
        registry.begin(
            7,
            lesson_id="lesson-a",
            instructions="test",
            transcription_context="test",
            timeout_seconds=600,
            cooldown_seconds=10,
            window_seconds=600,
            max_starts_per_window=2,
        )
    except SpeakingSessionLimitError as error:
        assert error.status_code == 429
    else:
        raise AssertionError("Expected cooldown rejection.")

    now[0] += 11
    second = registry.begin(
        7,
        lesson_id="lesson-a",
        instructions="test",
        transcription_context="test",
        timeout_seconds=600,
        cooldown_seconds=10,
        window_seconds=600,
        max_starts_per_window=2,
    )
    registry.finish(7, "lesson-a", second.session_id)
    now[0] += 11
    try:
        registry.begin(
            7,
            lesson_id="lesson-a",
            instructions="test",
            transcription_context="test",
            timeout_seconds=600,
            cooldown_seconds=10,
            window_seconds=600,
            max_starts_per_window=2,
        )
    except SpeakingSessionLimitError as error:
        assert error.status_code == 429
    else:
        raise AssertionError("Expected rolling-window rate rejection.")


def test_registry_abort_does_not_charge_failed_start_against_cooldown():
    registry = SpeakingSessionRegistry(clock=lambda: 100.0)
    failed = registry.begin(
        7,
        lesson_id="lesson-a",
        instructions="test",
        transcription_context="test",
        timeout_seconds=600,
        cooldown_seconds=30,
        window_seconds=600,
        max_starts_per_window=1,
    )

    assert registry.abort(7, "lesson-a", failed.session_id) == failed
    retry = registry.begin(
        7,
        lesson_id="lesson-a",
        instructions="test",
        transcription_context="test",
        timeout_seconds=600,
        cooldown_seconds=30,
        window_seconds=600,
        max_starts_per_window=1,
    )

    assert retry.session_id != failed.session_id


def test_normal_session_upload_rejects_invalid_generated_dialogue(tmp_path):
    client, database, settings = make_client(tmp_path)
    user = database.find_or_create_user("apple-speaking", None)
    payload = session_payload("b1_stage_1_week_1_day_1")
    payload["generated_lesson"]["dialogue"] = payload["generated_lesson"]["dialogue"][:-1]

    response = client.put(
        "/me/lesson-sessions/b1_stage_1_week_1_day_1",
        headers=auth_headers(settings, user.apple_sub),
        json=payload,
    )

    assert response.status_code == 422
    assert "exactly 20 lines" in response.text


def make_client(tmp_path: Path):
    settings = Settings(
        openai_api_key="test-openai",
        gemini_api_key="test-gemini",
        elevenlabs_api_key="test-elevenlabs",
        app_jwt_secret="test-secret",
        apple_client_id="test-client",
        database_path=tmp_path / "svenska.db",
        speaker_mode="classic",
        speaking_start_cooldown_seconds=0,
    )
    database = Database(settings.database_path)
    app.dependency_overrides[get_settings] = lambda: settings
    app.dependency_overrides[get_database] = lambda: database
    main.speaking_sessions = SpeakingSessionRegistry()
    return TestClient(app), database, settings


def make_wav_bytes(duration_seconds: float = 0.6, sample_rate: int = 16_000) -> bytes:
    frame_count = int(duration_seconds * sample_rate)
    pcm = b"\x10\x00" * frame_count
    byte_rate = sample_rate * 2
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + len(pcm),
        b"WAVE",
        b"fmt ",
        16,
        1,
        1,
        sample_rate,
        byte_rate,
        2,
        16,
        b"data",
        len(pcm),
    )
    return header + pcm


class FakeSpeechStream:
    def __init__(self, chunks: list[bytes], *, chunk_delay: float = 0.0) -> None:
        self._chunks = chunks
        self._chunk_delay = chunk_delay
        self.first_audio_ms = 25
        self.closed = False

    async def pcm_chunks(self):
        for chunk in self._chunks:
            if self._chunk_delay:
                await asyncio.sleep(self._chunk_delay)
            yield chunk

    async def aclose(self) -> None:
        self.closed = True


def test_speaking_turn_buffers_audio_on_disconnect_and_supports_recovery_and_idempotency(tmp_path, monkeypatch):
    _, database, settings = make_client(tmp_path)
    user = database.find_or_create_user("apple-speaking-recovery", None)
    lesson_id = "b1_stage_1_week_1_day_1"
    headers = auth_headers(settings, user.apple_sub)

    calls = {"stt": 0, "llm": 0, "tts": 0}
    expected_chunks = [b"\x01\x02" * 200, b"\x03\x04" * 200, b"\x05\x06" * 200]

    async def fake_transcribe(*args, **kwargs):
        calls["stt"] += 1
        return Transcription(
            text="Jag går till jobbet.",
            audio_seconds=0.6,
            elapsed_ms=12,
            request_id="stt-1",
            raw_usage={},
            model="scribe_v3",
        )

    async def fake_speaker_turn(*args, **kwargs):
        calls["llm"] += 1
        is_opening = kwargs.get("latest_learner_transcript") is None
        return {
            "learner_turn": "opening" if is_opening else "substantive",
            "correcting": False,
            "say": "Hej och välkommen!" if is_opening else "Bra sagt! Vad gör du sedan?",
        }

    def fake_translation(*args, **kwargs):
        async def _done():
            return "English translation"

        return asyncio.create_task(_done())

    async def fake_open_speech_stream(*args, **kwargs):
        calls["tts"] += 1
        return FakeSpeechStream(expected_chunks, chunk_delay=0.02)

    monkeypatch.setattr(main, "transcribe_learner_audio", fake_transcribe)
    monkeypatch.setattr(main, "send_speaker_turn", fake_speaker_turn)
    monkeypatch.setattr(main, "start_tutor_translation", fake_translation)
    monkeypatch.setattr(main, "open_speech_stream", fake_open_speech_stream)

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            put_res = await client.put(
                f"/me/lesson-sessions/{lesson_id}",
                headers=headers,
                json=session_payload(lesson_id),
            )
            assert put_res.status_code == 200

            start_res = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions",
                headers=headers,
            )
            assert start_res.status_code == 201
            session_id = start_res.json()["session_id"]

            # Before opening turn runs, /turns/latest is 204 and status is awaiting_learner (turn 0).
            latest_empty = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns/latest",
                headers=headers,
            )
            assert latest_empty.status_code == 204

            status_before = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                headers=headers,
            )
            assert status_before.status_code == 200
            assert status_before.json()["turn_number"] == 0
            assert status_before.json()["status"] == "awaiting_learner"

            # Simulate client disconnecting right after the opening 'turn' header line arrives!
            async with client.stream(
                "POST",
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns",
                headers=headers,
            ) as stream_res:
                assert stream_res.status_code == 200
                lines_iter = stream_res.aiter_lines()
                first_line = await anext(lines_iter)
                first_event = json.loads(first_line)
                assert first_event["type"] == "turn"
                assert first_event["turn_number"] == 1
                assert first_event["say"] == "Hej och välkommen!"
                # Close stream early before all audio chunks finish arriving!

            # Let background _drain_tts_stream finish draining all chunks.
            await asyncio.sleep(0.1)

            snap = (
                await client.get(
                    f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                    headers=headers,
                )
            ).json()
            assert snap["status"] == "awaiting_learner"
            assert snap["turn_number"] == 1
            assert snap["has_latest_audio"] is True
            assert snap["latest_tutor_text"] == "Hej och välkommen!"

            # Recover full opening turn via GET /turns/latest.
            recovered = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns/latest",
                headers=headers,
            )
            assert recovered.status_code == 200
            events = [json.loads(line) for line in recovered.text.splitlines() if line.strip()]
            assert events[0]["type"] == "turn"
            assert events[0]["turn_number"] == 1
            recovered_pcm = b"".join(base64.b64decode(e["pcm"]) for e in events if e["type"] == "audio")
            assert recovered_pcm == b"".join(expected_chunks)
            assert events[-1] == {"type": "done"}

            # Learner turn with X-Speaking-Turn-Id, then retry same X-Speaking-Turn-Id -> zero extra STT/LLM/TTS calls!
            wav = make_wav_bytes()
            turn_headers = {**headers, "Content-Type": "audio/wav", "X-Speaking-Turn-Id": "client-turn-1"}
            res1 = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns",
                headers=turn_headers,
                content=wav,
            )
            assert res1.status_code == 200
            assert calls == {"stt": 1, "llm": 2, "tts": 2}

            res2 = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns",
                headers=turn_headers,
                content=wav,
            )
            assert res2.status_code == 200
            assert calls == {"stt": 1, "llm": 2, "tts": 2}
            events2 = [json.loads(line) for line in res2.text.splitlines() if line.strip()]
            assert events2[0]["turn_number"] == 2
            assert events2[-1] == {"type": "done"}

            # Starting a brand-new session replaces the abandoned active session instead of locking out with 409.
            replaced = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions",
                headers=headers,
            )
            assert replaced.status_code == 201
            assert replaced.json()["session_id"] != session_id

            old_snap = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                headers=headers,
            )
            assert old_snap.status_code == 404

    asyncio.run(scenario())


def test_speaking_status_prefers_turn_in_progress_over_preparing_plan_and_keeps_completed_readable(
    tmp_path, monkeypatch
):
    _, database, settings = make_client(tmp_path)
    user = database.find_or_create_user("apple-speaking-status", None)
    lesson_id = "b1_stage_1_week_1_day_1"
    headers = auth_headers(settings, user.apple_sub)

    async def fake_speaker_turn(*args, **kwargs):
        return {"learner_turn": "substantive", "correcting": False, "say": "Tack för idag! Hej då!"}

    async def fake_transcribe(*args, **kwargs):
        return Transcription(
            text="Sista svaret.",
            audio_seconds=0.6,
            elapsed_ms=10,
            request_id="stt-last",
            raw_usage={},
            model="scribe_v3",
        )

    def fake_translation(*args, **kwargs):
        async def _done():
            return "Thanks for today! Goodbye!"

        return asyncio.create_task(_done())

    async def fake_open_speech_stream(*args, **kwargs):
        return FakeSpeechStream([b"\x07\x08" * 100])

    monkeypatch.setattr(main, "transcribe_learner_audio", fake_transcribe)
    monkeypatch.setattr(main, "send_speaker_turn", fake_speaker_turn)
    monkeypatch.setattr(main, "start_tutor_translation", fake_translation)
    monkeypatch.setattr(main, "open_speech_stream", fake_open_speech_stream)

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            await client.put(
                f"/me/lesson-sessions/{lesson_id}",
                headers=headers,
                json=session_payload(lesson_id),
            )
            start_res = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions",
                headers=headers,
            )
            session_id = start_res.json()["session_id"]

            # Attach an unfinished pending_plan AND mark turn_in_progress: status MUST report turn_in_progress.
            pending = asyncio.create_task(asyncio.sleep(10))
            try:
                main.speaking_sessions.attach_pending_plan(session_id, pending)
                conv = main.speaking_sessions.conversation(user.id, lesson_id, session_id)
                assert (
                    await client.get(
                        f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                        headers=headers,
                    )
                ).json()["status"] == "preparing_plan"

                conv.turn_in_progress = True
                assert (
                    await client.get(
                        f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                        headers=headers,
                    )
                ).json()["status"] == "turn_in_progress"
                conv.turn_in_progress = False
                conv.pending_plan = None
            finally:
                pending.cancel()

            # Fast-forward to the final substantive reply so practice completes.
            conv.apply_turn(transcript=None, learner_turn="opening", correcting=False, say="Hej!")
            conv.counted_replies = SPEAKER_TARGET_REPLIES - 1

            final_res = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns",
                headers={**headers, "Content-Type": "audio/wav", "X-Speaking-Turn-Id": "final-turn"},
                content=make_wav_bytes(),
            )
            assert final_res.status_code == 200
            final_events = [json.loads(line) for line in final_res.text.splitlines() if line.strip()]
            assert final_events[0]["practice_complete"] is True

            # Completed session stays readable for status, final audio, and translation until DELETE!
            completed_snap = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}",
                headers=headers,
            )
            assert completed_snap.status_code == 200
            assert completed_snap.json()["status"] == "completed"
            assert completed_snap.json()["practice_complete"] is True

            latest_final = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/turns/latest",
                headers=headers,
            )
            assert latest_final.status_code == 200

            tr_res = await client.get(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions/{session_id}/translation",
                headers=headers,
            )
            assert tr_res.status_code == 200
            assert tr_res.json()["translation"] == "Thanks for today! Goodbye!"

            # And starting a new session works immediately while the completed one was detached from _active!
            next_start = await client.post(
                f"/me/lesson-sessions/{lesson_id}/speaking/sessions",
                headers=headers,
            )
            assert next_start.status_code == 201

    asyncio.run(scenario())


def auth_headers(settings: Settings, apple_sub: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {issue_session_token(apple_sub, settings)}"}


def generated_lesson(lesson_id: str) -> dict:
    return {
        "lesson_id": lesson_id,
        "dialogue": [
            {"speaker": "Anna" if index % 2 == 0 else "Erik", "text": f"Line {index + 1}"}
            for index in range(20)
        ],
        "comprehension_questions": [
            {"id": "q1", "question_sv": "Vad händer?"},
            {"id": "q2", "question_sv": "Varför?"},
            {"id": "q3", "question_sv": "Hur slutar det?"},
        ],
        "generated_at": "2026-08-21T10:00:00Z",
        "model": "gpt-test",
        "schema_version": 1,
    }


def session_payload(lesson_id: str) -> dict:
    return {
        "state": {
            "lesson_id": lesson_id,
            "phase": "generated",
            "current_question_id": None,
            "translation_quiz": None,
            "current_translation_index": None,
            "translation_attempts": [],
            "mistake_notes": [],
            "audio_file_name": None,
            "is_completed": False,
            "updated_at": "2026-08-21T10:00:00Z",
        },
        "generated_lesson": generated_lesson(lesson_id),
        "messages": [],
        "client_updated_at": "2026-08-21T10:00:00Z",
        "base_server_updated_at": None,
    }
