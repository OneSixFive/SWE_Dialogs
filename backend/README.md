# Svenska Backend

Small FastAPI backend for the trusted-friend TestFlight build.

## Runtime

- Bind locally: `127.0.0.1:8100`
- Public v0 route: `https://svenska-api.dima-ib.xyz:8443`
- Secrets: `/home/dima/secure-secrets/llm.env`

Required secrets:

```sh
OPENAI_API_KEY=...
GEMINI_API_KEY=...
APP_JWT_SECRET=...
APPLE_CLIENT_ID=dima.SWE-Dialogs
```

Optional vocabulary-practice overrides:

```sh
OPENAI_LESSON_GENERATOR_MODEL=gpt-5.6-sol
OPENAI_LESSON_GENERATOR_REASONING_EFFORT=medium
SVENSKA_LESSON_GENERATOR_RECIPE_VERSION=lesson_generator_v2
GEMINI_LESSON_TTS_MODEL=gemini-2.5-pro-preview-tts
SVENSKA_LESSON_TTS_VOICE_CONFIG_VERSION=anna-aoede_erik-enceladus_v1
SVENSKA_LESSON_TTS_RECIPE_VERSION=lesson_tts_v2
SVENSKA_SHARED_AUDIO_DIRECTORY=/durable/path/shared_lesson_audio
SVENSKA_SHARED_LESSON_ARTIFACTS_ENABLED=1
OPENAI_EVALUATOR_MODEL=gpt-5.6-sol
OPENAI_EVALUATOR_REASONING_EFFORT=medium
OPENAI_VOCABULARY_QUIZ_MODEL=gpt-5.6-terra
OPENAI_VOCABULARY_QUIZ_REASONING_EFFORT=medium
OPENAI_VOCABULARY_INTERACTOR_MODEL=gpt-5.6-terra
OPENAI_VOCABULARY_INTERACTOR_REASONING_EFFORT=low
SVENSKA_EVALUATION_WORKER_ENABLED=1
SVENSKA_LESSON_AUDIO_WORKER_ENABLED=1
SVENSKA_LESSON_AUDIO_WORKER_INTERVAL_SECONDS=1
SVENSKA_LESSON_AUDIO_MAX_ATTEMPTS=4
SVENSKA_LESSON_AUDIO_LEASE_SECONDS=360
SVENSKA_LESSON_AUDIO_MAX_QUEUED_PER_USER=5
SVENSKA_LESSON_AUDIO_RETRY_COOLDOWN_SECONDS=10
```

## Local Run

```sh
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:app --host 127.0.0.1 --port 8100
```

## Endpoints

- `GET /health`
- `POST /auth/apple`
- `POST /lessons/generate`
- `GET /lessons/ready`
- `POST /lessons/artifacts/resolve`
- `GET /lessons/artifacts/jobs/{job_id}`
- `POST /lessons/message`
- `GET|PUT /me/lesson-sessions[...]`
- `POST /me/lesson-progress/sync`
- `POST /me/lesson-progress/mark-completed`
- `POST /me/lesson-progress/reset-completed`
- `POST /me/lesson-sessions/{id}/regenerate`
- `POST /me/lesson-sessions/{id}/audio/generate`
- `GET /me/lesson-sessions/{id}/audio/status`
- `GET /me/lesson-sessions/{id}/audio`
- `GET|POST /me/vocabulary-practices`
- `GET /me/vocabulary-practices/{id}`
- `POST /me/vocabulary-practices/{id}/messages`
- `POST /me/vocabulary-practices/{id}/next`
- `POST /me/vocabulary-practices/{id}/abandon`

`PUT /me/lesson-sessions/{id}/audio` is a compatibility path for older app builds. New lesson clients use durable audio jobs.

`/lessons/artifacts/resolve` accepts only a canonical lesson ID and shared/private mode. The backend owns the curriculum payload and generator recipe. Shared artifacts are immutable and reused only for the exact current recipe fingerprint; private regeneration stays owner-scoped. Artifact audio is stored once as a content-addressed WAV under `SVENSKA_SHARED_AUDIO_DIRECTORY`.

`/lessons/ready` (signed-in, ETag/304) lists what is already generated with the current setup: shared lesson texts in full, plus which of them have audio and which lessons have a speaking plan. It is computed from the current recipe fingerprints on each call and never starts any generation.

Session regeneration is idempotent by a client-persisted operation key. Provider
generation remains request-driven, while the resulting private artifact,
session reset, and artifact audio job are committed atomically.

Artifact invalidation and unreferenced-private cleanup are dry-run by default:

```sh
cd backend
PYTHONPATH=. .venv/bin/python scripts/manage_lesson_artifacts.py --invalidate-artifact-id UUID --reason "reason"
PYTHONPATH=. .venv/bin/python scripts/manage_lesson_artifacts.py --gc-private-older-than-days 30
# Repeat either command with --apply after reviewing its output.
```

Protected endpoints require:

```text
Authorization: Bearer <session-token>
```
