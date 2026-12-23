# Project Runbook

This repo is an iOS SwiftUI app for Swedish listening and lesson practice, plus the small backend used by the TestFlight build. Keep this file short: it should preserve non-obvious architecture and operating context, not duplicate what filenames or `rg` can show.

## Current Shape

- Minimum iOS is 18.0 (`IPHONEOS_DEPLOYMENT_TARGET`). Gate iOS 26-only APIs (Liquid Glass etc.) with `#available`, and check UI changes on an iOS 18 simulator as well as iOS 26.
- The app no longer stores OpenAI/Gemini keys on device. There is no login wall: a new learner gets onboarding (welcome, optional placement test) on a guest account, and signs in with Apple or Google from Mer. See `docs/android/08-onboarding-placement.md`.
- Backend base URL is in `SWE_Dialogs/SWE_Dialogs/BackendConfig.swift`: `https://svenska-api.dima-ib.xyz:8443`.
- `OpenAITutorService` is a compatibility wrapper now: it calls `BackendClient`, not provider APIs directly.
- Main tabs are `Lektioner`, `Ord` (vocabulary), and `Mer`, drawn as a custom key bar (`retroTabBar()` on each root screen; the system tab bar is hidden). `Ord` provides backend-owned five-question translation practices and practice history. `Mer` holds the account plate, sign-out, and linked accounts.
- UI follows the retro design in [docs/design/README.md](./design/README.md): shared tokens/components live in `RetroTheme.swift` and `RetroObjects.swift`. Learner-facing labels are Swedish; curriculum metadata (level/stage/week, goals, grammar focus) is not shown to learners. Lesson numbers restart at 1 for each level.
- Legacy hardcoded dialog-plan files (`Stage4Plan.swift`, `Stage4PlanView.swift`, `Stage4ProgressStore.swift`) remain in the project but are not shown in the tab bar.

## Backend

- FastAPI backend lives under `backend/app`.
- VM service: `svenska-api.service`, bound locally on `127.0.0.1:8100`; Caddy exposes it publicly on `https://svenska-api.dima-ib.xyz:8443`.
  The same backend also serves the usage dashboard through Caddy at `https://jahausage.dima-ib.xyz:8443/admin/usage`.
- Runtime secrets are loaded from `/home/dima/secure-secrets/llm.env`: `OPENAI_API_KEY`, `GEMINI_API_KEY`, `APP_JWT_SECRET`, `APPLE_CLIENT_ID`.
- The usage dashboard is served by the backend at `/admin/usage` and is enabled with `SVENSKA_USAGE_DASHBOARD_TOKEN`.
  Per-user estimated cost is based on the actual model string recorded for each OpenAI request plus `OPENAI_USAGE_PRICE_OVERRIDES_JSON`; when adding or changing model IDs, update that price JSON too or token counts will still record but estimated dollars for the new model will be zero/blank. See `docs/BILLING.md`.
- Auth flow: iOS sends Apple `id_token` plus nonce to `/auth/apple`; backend verifies Apple JWKS/claims, finds or creates the account through `user_identities` (one row per sign-in subject: Apple `sub`, `google:<sub>`), then returns an app JWT (subject = that sign-in) stored in iOS Keychain. Android signs in with Google or Apple via `android_auth.py`; iOS can also use Google (PKCE, iOS OAuth client). `/me/identities/{apple,apple/android,google}` link another sign-in to the signed-in account (an empty account folds into the other; two accounts with progress → 409). See `docs/android/07-account-linking.md`. Guests: `POST /auth/guest` trades a random device secret for a session (subject `guest:<sha256>`); linking from a guest returns a `session_token` for the real sign-in, or `switched` when that sign-in's account already has progress (`app/placement.py`, `android_auth._link`).
- Placement test (`app/placement.py`): adaptive, up to 5 English sentences from `Materials/Placement/Assessment_sentences.json`. The backend keeps a Bayesian posterior over the 32 course weeks (item-response curve with guess/slip, grade weights in `GRADE_PASS_WEIGHT`) and, for each grade the newest answer could get, precomputes the placement range (0.2-0.6 posterior quantiles, suggestion at 0.4) and the next sentences with the highest expected information gain. The Level assessor (`Materials/Level_assessor_prompt.md` + `Materials/Placement/Placement_requirements.md`, `level_assessor_model` `gpt-6.2-sol`/medium) grades the answer and picks from the options for its grade; the backend clamps anything outside them. Early stop after 3 answers when 85% of the posterior lies within a week of the suggestion. `POST /me/placement/{id}/apply` marks every earlier lesson completed server-side (no evaluator jobs, no Speaking). gpt-6.2-sol needs a price in `OPENAI_USAGE_PRICE_OVERRIDES_JSON`.
- Protected routes include `/lessons/artifacts/resolve`, its job-status route, legacy `/lessons/generate`, `/lessons/message`, and authenticated lesson-session/Speaking routes.
- Speaking (the "Speaker") is turn-based: `POST /me/lesson-sessions/{lesson_id}/speaking/sessions` builds the server-owned Speaker instructions and returns a process-local session ID; each `POST .../speaking/sessions/{session_id}/turns` takes one learner WAV (no body for the tutor's opening) and streams NDJSON back: a `turn` line (`transcript`, `say`, `practice_complete`) followed by base64 24 kHz s16le `audio` lines and `done`; `DELETE .../speaking/sessions/{session_id}` ends it. Sessions also expire after 10 minutes. The deployed service is intentionally one Uvicorn worker because Speaking leases and conversation state are process-local.
- Routine VM work should use SSH user `codex`; that user can work in the repo and restart/status/log `svenska-api.service`, but cannot read secrets or Caddy config.

## Lesson Engine

- Curriculum authoring source lives under `Materials/` (lesson briefs in `Materials/Lessons/*/Lesson_brief_JSONs/`). The apps bundle no curriculum.
- Lesson payload JSONs are curriculum briefs only. Do not put generated dialogues, answer keys, audio text, or learner chat history in them.
- `GET /curriculum` (signed-in) serves all lesson briefs as one document (`schema_version`, `generated_from`, `lesson_count`, `lessons`), built once per process from the learning catalog, with an ETag; the backend must be restarted to pick up brief edits. iOS (`CurriculumStore`) fetches it when the Lektioner tab first configures a user, sends `If-None-Match`, and caches the last good copy in Application Support (`curriculum.json`, ETag in UserDefaults) so the path works offline. It currently contains 224 lessons: 112 B1 and 112 B2, with a 4 stage x 4 week x 7 day grid per level.
- Prompt source files live only in `Materials/`: `Shared_base_prompt.md` plus the Generator, lesson Interactor, Vocabulary Interactor, Evaluator, `Speaker_prompt.md` (classic Speaker), `Speaking_plan_creator_prompt.md`, `Speaker_planned_prompt.md`, and `Speaker_replier_prompt.md` role prompts. The backend reads them directly from `Materials/`; do not add duplicate bundled prompt copies.
- Generated dialogue TTS text is derived from parsed dialogue lines (`Anna: ...\nErik: ...`). Do not store `tts_text` as independent model output.

## Model Boundaries

- OpenAI Responses/transcription, ElevenLabs TTS, and Gemini TTS calls happen on the backend.
- Lesson dialog audio (`app/dialog_tts.py`) picks the provider from `lesson_tts_model` in `config.py` (`SVENSKA_LESSON_TTS_MODEL`, legacy `GEMINI_LESSON_TTS_MODEL`): `gemini-2.5-pro-preview-tts` (multi-speaker Aoede/Enceladus) or an ElevenLabs `eleven_*` model, currently `eleven_v4_turbo` (default), which synthesizes each line with its speaker's voice and joins them with a 0.4 s pause. Before joining, each voice's lines get one gain-only adjustment so both voices land on one common loudness: `DIALOG_TARGET_LUFS` (−19 LUFS, BS.1770 in `app/audio_loudness.py`, numpy + scipy), or lower when a voice cannot reach it even with `DIALOG_LIMITER_MAX_DB` (2 dB) of its peaks shaved, in which case the other voice is turned down to match. After the gain, a lookahead peak limiter (`DIALOG_LIMITER_LOOKAHEAD_SECONDS`, 5 ms, Hann-smoothed, no hard clipping) keeps every line at or below `DIALOG_PEAK_CEILING_DBFS` (−1 dBFS); it only touches the rare peaks above the ceiling. The worker logs `dialog_tts_loudness voice=… measured_lufs=… peak_dbfs=… gain_db=… common_lufs=…`. Already stored audio is not re-leveled. Anna and Erik voices come from the shared ElevenLabs voice bank (see below). With `DIALOG_RANDOM_VOICES = True` (default; env `SVENSKA_LESSON_TTS_RANDOM_VOICES`) each lesson gets Anna from the bank's `_f` voices and Erik from its `_m` voices, minus `DIALOG_RANDOM_EXCLUDED_VOICES` (currently `skanska_m`, `dushnila_m`), weighted by `DIALOG_RANDOM_VOICE_WEIGHTS` in `config.py` (currently Anna `pushy_but_pleasant_f` 60%, Erik `pacanchik_m` 60% and `skazochnik_m` 10%; each role's remaining probability is split evenly across its other voices, so a new bank voice joins that share), picked from a hash of the dialogue text, so a lesson always keeps the same pair and a regenerated lesson gets a new one; the worker logs the pick (`dialog_tts_elevenlabs_succeeded anna=… erik=…`). Adding a voice to the bank widens the pool for new audio without regenerating existing audio. With it off, the fixed `DIALOG_ANNA_VOICE` / `DIALOG_ERIK_VOICE` (`babka_f`, `pacanchik_m`) are used. Provider, model and voice IDs are part of the audio recipe fingerprint, but a lesson artifact that already has audio keeps it (its newest stored file wins, `_artifact_audio_target` in `main.py`); the current recipe applies only to artifacts with no audio yet. To switch, change the default in both places in `config.py`, commit, sync, and restart `svenska-api.service`.
- ElevenLabs voices for Speaking and dialog audio live in one bank, `ELEVENLABS_VOICES` in `config.py` (`isterichka_f` = `4xkUqaR9MYOJHoaC1Nak`, the Speaking voice; `tomnaya_f`, `casual_millenial_f`, `pushy_but_pleasant_f`, `babka_f`, `dushnila_m`, `skazochnik_m`, `skanska_m`, `krivlyaka_m`, `pacanchik_m`); any voice works in either mode. To flip a voice, change `SPEAKER_VOICE`, `DIALOG_ANNA_VOICE` or `DIALOG_ERIK_VOICE` right below it (one place each), then commit, sync, and restart `svenska-api.service`. Env overrides `SVENSKA_SPEAKER_TTS_VOICE_ID`, `SVENSKA_LESSON_TTS_ANNA_VOICE`, `SVENSKA_LESSON_TTS_ERIK_VOICE` take a bank name or a raw voice ID; old names `default`, `default_speaker`, `mumbly`, `casual_millenial`, `pushy_but_pleasant`, `babka`, `dushnila` and `elin` still resolve.
- A Speaking turn runs speech-to-text with `speaker_transcription_model` (default ElevenLabs `scribe_v3`, Swedish with Russian and English secondary language hints, no prompt, `ELEVENLABS_API_KEY`; on a split-mode correction repeat only, the requested sentence goes to Scribe as `keyterms` (`sentence_keyterms` in `speech_clients.py`: the whole sentence if ≤5 words, else overlapping 4-word pieces), which biases it towards those words and costs 20% more for that call, logged as `speaker_transcription_keyterms … keyterms=[…] transcript=…`; normal turns and the OpenAI fallback get none; set `gpt-transcribe` to use OpenAI with Swedish, Russian and English language hints and a verbatim prompt preserving the original script instead, chosen by the `scribe` name prefix; backup: `speaker_transcription_fallback_model`, default `gpt-transcribe`, env `SVENSKA_SPEAKER_TRANSCRIPTION_FALLBACK_MODEL`, `none` turns it off, starts at once if the main model fails with a provider or HTTP error, or in parallel if the main model has not answered within `speaker_transcription_hedge_seconds` (5 s, env `SVENSKA_SPEAKER_TRANSCRIPTION_HEDGE_SECONDS`; Scribe p99 was 2.1 s, max 4.7 s over 226 turns in Nov 2026), and the first success wins and the other call is cancelled; the worker logs `speaker_transcription_fallback primary=… fallback=… error=<status|exception|slow>` and `speaker_transcription_backup_done winner=… total_ms=…`, failures log the provider's `reason=…`, `stt_ms` is the learner's total wait, and usage is recorded under the model that actually transcribed) → Speaker `claude-sonnet-5-5` at medium effort → ElevenLabs `eleven_v4_turbo` with the voice `SPEAKER_VOICE` (`isterichka_f`) (needs a paid ElevenLabs plan and `ELEVENLABS_API_KEY`). Models are `SVENSKA_SPEAKER_*` settings; the voice comes from the shared voice bank. The Speaker prompt receives a focused projection containing only difficulty, communicative goal, scenario, grammar-focus name/description, and rough opening/middle/ending, plus the validated `{speaker,text}` reference-dialogue projection; Speaker requests follow the same cache-first input order as the Interactor (instructions, append-only history chunks, `speaker_state_json`, latest transcript). The Speaker provider follows the model name: `claude-*` goes through `app/anthropic_client.py` (Messages API, `ANTHROPIC_API_KEY`), anything else through OpenAI Responses; switch by changing the `speaker_model` default in `config.py`. The Claude path uses native turns: Speaker instructions as top-level `system`, each learner transcript as a user turn followed by a `role: "system"` `speaker_state_json` message, and earlier tutor turns replayed verbatim from `SpeakerConversation.provider_messages` (thinking blocks included). The history is append-only, so `cache_control` on the system instructions and on the latest user turn reads back the previous turn's prefix; editing any earlier message would break both the cache and replayed thinking. Mid-conversation system messages need a model that supports them (Sonnet 5.5, Opus 5/5.5, Fable, Haiku 5.5; not Sonnet 5). It logs `anthropic_response_usage` and records usage in the shared usage table. A turn is committed to conversation state only after the first TTS audio arrives, so provider failures can be retried without double counting.
- Speaker mode is `speaker_mode` in `config.py` (`SVENSKA_SPEAKER_MODE`): `split` (default), `planned` or `classic`. To switch, change the value in both places in `config.py`, the `Settings` dataclass default and the `load_settings()` fallback (an `SVENSKA_SPEAKER_MODE` in `llm.env` would override both), then commit, sync, and restart `svenska-api.service`; stored plans stay in the DB for switching back. Classic mode uses `Speaker_prompt.md` with the `target_form_turn` schedule and no plan creator call; both modes share the Speaker model, effort, native-turn history, and caching. In planned mode a Speaking plan creator (`speaking_plan_model`, default `claude-opus-5-5` at medium) turns a cut-down view of the curriculum lesson (`creator_lesson_payload`: level, `lesson_intent` without `real_life_context`, the scenario, and the target form's name and description; no vocabulary, example sentences, `dialogue_shape`, or quiz fields, whose concrete objects otherwise land in the plan whatever the scene) into a shared per-lesson plan: a minimal scene card (`scene_matters`, decided first: false for talk about the learner's own life such as the weekend, which then gets no setting, only a relationship and situation, and `tutor_scene` drops the empty setting and the flag before the tutor, planned Speaker and Replier see the scene; one-sentence setting, one-sentence situation saying why the two talk about the lesson's subject, roles in a few words; no prop lists, since the tutor brings up whatever the plan contains) and exactly 4 loose topics (`focus` only, no prepared questions, no opening or closing), which the tutor prompts treat as a menu, not a checklist: the tutor stays on a live thread and need not use every topic. The lesson's level, communicative goal, target form, allowed/avoided grammar, vocabulary and target complexity go to the Speaker straight from the curriculum (`planned_lesson_context`), not through the creator. The creator also gets `PREVIOUS_SCENES`, the setting and situation of the latest plan of each of the 7 preceding lessons in course order, to prefer a fresh setting only among settings that fit equally well (a recent setting that fits clearly better is reused); roles are not passed, so the relationship is not varied on purpose; keep these out of the fingerprint and after `LESSON_JSON` in the user message. Plans live in `speaking_plans`, keyed by lesson and a recipe fingerprint (lesson payload, creator prompt, schema, model, effort, `SPEAKING_PLAN_RECIPE_VERSION`), so a prompt or model change regenerates them lazily. A plan is generated only when a learner taps Starta and no stored plan matches: the start returns immediately, generation runs as a shielded background task (one per lesson recipe at a time), and the opening turn waits up to 82 s for it (`SPEAKING_PLAN_WAIT_SECONDS`, under the app's 90 s opening request timeout; 503 if still running; the plan is still stored for the next start). The start response's `expected_wait_seconds` estimates the opening wait: the median of the last 5 recorded `SpeakingPlan` call durations (minus time already spent if another learner's generation is running) plus ~4 s for the opening reply, or just the ~4 s when the plan is stored. The Speaker then gets `Speaker_planned_prompt.md` plus `LESSON` and `SPEAKING_PLAN` as its system prompt, and per-turn state `learner_reply`/`replies_left`/`closing_if_accepted` instead of `target_form_turn`. After every learner reply the state message also carries `Speaker_planned_turn_note.md`, a short per-turn decision prompt (correct? follow this thread or bring in a topic, given replies left?); edit that file to steer turn-level behaviour. Classic mode is unchanged.
- Split mode (`speaking_split.py`) uses the same stored plan as planned mode but two model calls per learner reply, run in parallel. Each has its own model and effort in `config.py`: `speaker_conversation_model`/`speaker_conversation_reasoning_effort` (default `gpt-6.1-sol` at low) and `speaker_check_model`/`speaker_check_reasoning_effort` (default `gpt-6.1-sol` at low; Sonnet 5.5 at medium before); env `SVENSKA_SPEAKER_CONVERSATION_MODEL` etc. override. The provider follows the name (`claude-*` = Anthropic Messages, anything else = OpenAI Responses), so switching the conversationalist back to Sonnet is just `claude-sonnet-5-5` + `medium` in both places in `config.py`, then commit, sync, restart. On OpenAI the conversationalist sends native turns (user transcript, a `developer` turn note, the assistant's spoken text) append-only under a per-lesson `prompt_cache_key`, relying on implicit caching; the checker uses strict JSON schema output. Add a price for any new model to `OPENAI_USAGE_PRICE_OVERRIDES_JSON`. A checker (`Speaker_check_prompt.md`, structured output) gets the learner's sentence, up to three recent learner–tutor exchanges including corrections, any pending sentence, the level and the mishearing setting, and decides answer/help/unclear and whether a native speaker would hear anything wrong (judged by everyday spoken Swedish). A conversationalist (`Speaker_conversation_prompt.md`, English prompt, plain-text reply) gets only the level, the grammar to avoid, the scene and the topic focuses, never the target form, examples or curriculum drill fields, plus a per-turn note with the replies left ("end with something the learner can answer" until the last one). A correction is the fixed template `Nästan. Säg: "…" Försök igen.` built from the checker's sentence (at most two requests in a row; a likely mishear gets a fixed "say it again"), and the conversationalist's draft for that turn is dropped. Corrections never enter the conversationalist's history: it sees accepted sentences and clarification exchanges, so its cached, append-only history reads as a plain conversation. Reply counting and completion stay in `SpeakerConversation`.
- The split checker translates embedded foreign words in corrections. On a repeat it distinguishes an attempt to repeat from a revision of the intended meaning and can replace a mistaken correction. A specific Swedish clarification question shares the two-attempt mishearing limit and leaves the reply count unchanged. During a repeat it also clears the disputed sentence so the next transcription has no keyterm bias.
- In split mode, `SVENSKA_SPEAKER_MISHEARD_RETRY_MODE` defaults to `ON WHEN LAST` (the live setting). A single out-of-place word can trigger a repeat at the end of its sentence, and words that fit the context or occur mid-sentence use the usual correction rules. Set `ON` to allow misheard retries anywhere or `OFF` to use the usual correction rules throughout. Restart `svenska-api.service` after changing it. If the mode is unset, the legacy `SVENSKA_SPEAKER_MISHEARD_RETRY_ENABLED` still maps `0` to `OFF` and `1` to `ON`.
- Speaking is strict guided/passive answer mode. The Speaker returns `learner_turn`, `correcting`, and `say`; the backend counts 10 substantive learner replies (requested correction repetitions excluded), tells the model `closing_if_accepted` and `target_form_turn` (true for the opening and every third reply, so most tutor turns vary within the situation instead of repeating the target pattern), and marks the practice complete when the closing reply needs no correction. The closing turn is two sentences (reaction + farewell) with no new question. After Starta, iOS shows an amber LED loading strip with a "ca N s" caption that fills over `expected_wait_seconds` and then creeps towards full; when the opening's first audio arrives, the talk key counts down 3-2-1 (audio held meanwhile) before the tutor speaks. iOS uses one push-to-talk handset button: olive with a green-tinted ring on the learner's turn, tap to record (orange, breathing ring), tap again to send, disabled while waiting for and playing the tutor, with no flashing effects; a "Visa lärarens ord" key reveals the latest reply text, hidden again on each new turn, and a replay key beside it replays the latest reply from cached audio on the learner's turn. A "Hjälp mig svara" key below them asks the Replier for a reply the learner could give (see below) and shows it in a second paper bubble under the tutor's text; it hides the same way (tap elsewhere, cleared on each new tutor line), and a second tap on the same line reuses the cached suggestion. Recordings under 0.5 s are discarded, recording auto-stops at 60 s, a failed learner turn returns the button without ending practice, and the screen ends on backgrounding or the 10-minute limit.
- The Replier (`speaking_replier.py`, `Speaker_replier_prompt.md`, `speaker_replier_model`/`speaker_replier_reasoning_effort`, default `gpt-6.1-sol` at low like the conversationalist; env `SVENSKA_SPEAKER_REPLIER_*`) runs only on `POST .../speaking/sessions/{session_id}/reply-hint` (learner's turn only, returns `{reply}`), in every Speaker mode. Its system prompt (prompt, `planned_lesson_context`, the plan's scene or the curriculum scenario) is built when the Speaker's instructions are, and every committed turn appends numbered `Tutor:`/`Learner:` lines (corrections and "say it again" included) to `SpeakerConversation.replier_lines`, so a request sends the cached prefix plus one closing ask under a per-lesson `prompt_cache_key`. The suggestion is cached per tutor line in the session.
- Tutor-line translation (`speaking_translation.py`, `Speaker_translation_prompt.md`, `speaker_translation_model`/`speaker_translation_reasoning_effort`, default `gpt-6-luna` at low; env `SVENSKA_SPEAKER_TRANSLATION_*`): as soon as a turn's tutor text is valid, a background task translates it to English while the TTS stream opens and plays, and the committed turn stores it as `SpeakerConversation.tutor_translation` (keyed by the tutor-line count; a newer line or the session ending cancels it). `GET .../speaking/sessions/{session_id}/translation` returns `{text, translation}` for the latest tutor line, awaiting the prefetched task (or starting a new one if it is missing or failed); it does not claim the session, so it works while the tutor is speaking. The app shows an "EN" key in the corner of the tutor's text popup; opening the popup also fetches the translation quietly, so the key is usually instant. Logs `speaking_translation … llm_ms=…` / `speaking_translation_failed`.
- Every committed Speaking turn is stored in `speaking_turns` (learner transcript, `learner_turn`, `correcting`, Speaker text, counted replies, completion); no evaluator consumes these records yet. Logs carry per-turn `stt_ms`, `llm_ms`, and `tts_first_audio_ms`.
- Active model defaults are: Lesson Generator `claude-opus-5-5`/medium, Lesson Interactor `gpt-6.1-sol`/low, Vocabulary Quiz `gpt-5.6-terra`/medium, Vocabulary Interactor `gpt-5.6-terra`/low, Evaluator `gpt-6.1-sol`/medium, Speaker `claude-sonnet-5-5`/medium, and Speaking plan creator `claude-opus-5-5`/medium, Level assessor `gpt-6.2-sol`/medium. All of these are backend-owned settings. The Lesson Interactor is `lesson_interactor_model`/`lesson_interactor_reasoning_effort` (env `OPENAI_LESSON_INTERACTOR_MODEL`/`_REASONING_EFFORT`); `/lessons/message` still accepts the `model`/`reasoning_effort` fields older app builds send, but ignores them.
- New lesson generation resolves the canonical lesson ID through immutable `lesson_artifacts`. Shared reuse requires an exact backend-computed recipe fingerprint covering the canonical curriculum payload, prompts, schema/validator contract, model, reasoning effort, token limit, and manual recipe version. `Regenerate Lesson` requests a private owner-scoped artifact. Existing sessions remain pinned to their artifact when configuration changes; legacy null-artifact sessions are not backfilled.
- `Regenerate Lesson` uses the session-specific regeneration endpoint with a client-persisted operation key and the opaque session concurrency token. Provider generation remains request-driven; successful finalization atomically publishes the private artifact, resets and attaches the session, and queues its artifact audio job before responding. An interrupted request can reclaim its expired lease with the same operation key.
- Generator input is one lesson payload. Output is only a 20-line Anna/Erik dialogue plus 3 Swedish comprehension questions, then `LessonValidator` checks it in the app.
- The Generator provider follows `lesson_generator_model` (`OPENAI_LESSON_GENERATOR_MODEL`, default `claude-opus-5-5`): `claude-*` goes through `send_structured_anthropic_request`, `gemini-*` (e.g. `gemini-4-neon`) through `send_structured_gemini_request` in `app/gemini_client.py` (generateContent with `responseJsonSchema`, effort mapped to `thinkingLevel`, `GEMINI_API_KEY`, logs `gemini_response_usage`), anything else through OpenAI Responses. Non-OpenAI generators get a 16k output budget for thinking. On Claude the shared+generator instructions go in `system` with a 5-minute `cache_control` breakpoint and the lesson payload is the user turn, so generations close together read the instruction prefix (`anthropic_response_usage` shows `cached_tokens`/`cache_write_tokens`); `response.model`/`response.id` are stored as the artifact's `provider_model`/`provider_request_id`. The recipe's `provider` follows the model, so switching model regenerates lessons lazily as before.
- Interactor calls are fresh Responses API requests, not Conversations API threads and not `previous_response_id` chains.
- Prompt-cache reuse is a design invariant: keep shared/stable context first, append-only prior history next, and per-turn state/latest input last; avoid duplicated context, preserve stable cache keys/retention, and verify changes with `openai_response_usage`. The cache scheme follows the model family: OpenAI's "GPT-5.6 and later" family (`supports_explicit_prompt_cache` in `openai_client.py`, version-parsed, so gpt-6.x is included) gets explicit input-block breakpoints plus `prompt_cache_options={mode: explicit, ttl: 30m}` with the instructions moved into a leading developer message (on gpt-6.2+ top-level `instructions` sit after the input and never cache); older OpenAI models keep automatic caching and `prompt_cache_retention=24h`; Claude uses `cache_control` breakpoints. The Lesson Generator (OpenAI path), Interactor, Evaluator and vocabulary roles use this gate. The Evaluator rarely reads cache: its only stable prefix is the ~1k-token instructions, at or under the 1,024-token minimum, and everything after it is per-event. Speaking (conversationalist, checker, replier, translation, Speaker) still uses the legacy `gpt-5.6`-prefix gate, so on gpt-6.x it stays on implicit caching under its `prompt_cache_key`.
- Interactor `prompt_cache_key` values are source-scoped by lesson/practice id hash to keep related turns routed together; `openai_response_usage.input_sections[].prompt_prefix_sha256` helps identify which stable prefix stopped matching without logging prompt text.
- Interactor input order is intentional for prompt caching:
  1. `course_context_json`
  2. `lesson_payload_json`
  3. `generated_dialogue_json`
  4. zero or more immutable `prior_lesson_chat_history_chunk_####_json` items
  5. `active_comprehension_questions_json`
  6. `active_translation_sentence_json`
  7. `lesson_state_json`
  8. `latest_user_message`
- `generated_dialogue_json` and prior chat history are sent before dynamic lesson state to preserve prompt-cache reuse as the conversation grows. History is split deterministically after assistant turns so completed chunks remain byte-stable; the current latest user message is excluded and sent separately as `latest_user_message`. `active_comprehension_questions_json` contains only the current learner-visible comprehension question until the app enters discussion. `active_translation_sentence_json` contains only the current learner-visible translation sentence; `lesson_state_json.translation_quiz.sentences_en` is trimmed to that same single active sentence for Interactor calls.
- `course_context_json` includes the app course level and the target Swedish explanation level: B2 lessons explain at B1, B1 lessons explain at A2.
- Interactor output is `assistant_text`, `state_patch`, and optional `translation_quiz`. The app validates patches and owns state transitions; the interactor cannot mark a lesson completed directly.
- After the third comprehension question, the app waits for the learner to tap Next before entering the `discussion` phase. That phase shows a local chat invitation to reread the dialog and ask clarification questions; the next Next tap requests the translation quiz.
- Vocabulary Interactor input keeps progression/selected targets/quiz/history before the active question, state, and latest learner message. The backend derives the first incomplete lesson and sends its level, stage, and cutoff; iOS cannot supply target IDs or progression.
- Evaluator input keeps metadata, bounded candidate catalog, current user state, source context, optional quiz, optional lookup events, and turn-numbered evidence in that order. The v3 candidate projection contains only target key, kind, display text, and description; its separate user-state projection contains only status and success streak for already-tracked keys. Lookup events are only for manual translation lookup jobs.
- Evaluator v3 returns every candidate key in `checked_target_keys` but emits `updates` only for results capable of changing persisted learning state. It omits no-evidence candidates and positive demonstrations for untracked candidates; demonstrations for tracked candidates remain actionable. The backend validates complete checked-key coverage before applying any update. Queued v1/v2 snapshots retain their legacy full-results schema and validation path.
- Lesson and vocabulary-practice completion enqueue immutable evaluator snapshots transactionally. Manual text-selection translation requests enqueue bounded `translation_lookup` Evaluator snapshots with `lookup_events_json`. A background worker validates bounded Evaluator results and applies deterministic active/resolved mastery transitions; evaluation never blocks completion.
- `lookup_requested` is a non-punitive vocabulary signal used for practice priority; it does not count as failed production, increment struggle count, reset success streak, or resolve mastery.
- On app launch, iOS additively reconciles locally completed curriculum lesson IDs through `/me/lesson-progress/sync`. The backend validates IDs and still derives level/stage itself; this backfills pre-server progress without creating historical Evaluator jobs.

## Persistence

- iOS document files:
  - `generated_lessons.json`: generated lessons keyed by lesson ID.
  - `lesson_sessions.json`: lesson state plus per-lesson chat history.
  - `lesson_audio/*.wav`: generated lesson audio.
- Backend SQLite file: `backend/data/svenska.db`.
- Speaking turn rows are keyed by user, lesson, practice session, and turn index. They survive lesson regeneration and are deleted with the owning user.
- Shared artifact WAV files: `SVENSKA_SHARED_AUDIO_DIRECTORY`, defaulting beside the SQLite file at `shared_lesson_audio/`. Back up this directory together with SQLite; DB metadata and files are one logical backup set.
- User learning state is relational in `user_learning_targets` with append-only `learning_evidence_events`; `evaluation_jobs` is the durable outbox, and `vocabulary_practice_sessions` stores the five-question quiz/chat lifecycle. Do not use the older migration-3 vocabulary/grammar tables for this loop.
- `Regenerate Lesson` replaces the generated dialogue/questions and resets that lesson session; this can orphan old chat/audio references by design.
- Treat `server_updated_at` in lesson-session responses as an opaque concurrency token on iOS. Preserve it byte-for-byte, allow one in-flight upload per lesson, coalesce newer local saves, and recover a `409` using the structured current-session payload before retrying newer local state.

## Audio

- Lesson audio uses authenticated, durable jobs: `POST /me/lesson-sessions/{lesson_id}/audio/generate` idempotently queues/resumes work, `GET .../audio/status` exposes durable state, and `GET .../audio` returns hash-bound WAV data with `ETag` and `X-Lesson-Audio-Content-Hash`. Artifact-pinned sessions share one global artifact audio job/file; legacy sessions retain the per-user BLOB path.
- `lesson_audio_jobs` uses leased claims, bounded retry/backoff, and `(user_id, lesson_id, content_hash)` uniqueness. The service-owned worker survives client cancellation and reclaims expired leases after restarts.
- Artifact `content_hash` is derived server-side from canonical Anna/Erik TTS text and the full current audio recipe fingerprint. A TTS recipe change reuses the lesson but queues one new matching WAV. iOS treats the server-returned hash as authoritative.
- Lesson creation loading strips: `GET /me/loading-estimates` returns `lesson_text_seconds` and `lesson_audio_seconds`, the median of the last 5 succeeded `lesson_generation_jobs` and the slowest of the last 8 succeeded `artifact_audio_jobs` plus 5 s (audio varies widely, so its strip aims to finish early rather than stall; about 70 s as of 2026-10-31; queue to completion; defaults 25 s and 70 s). iOS fetches them when a lesson opens and shows the shared `EstimatedLoadStrip` (also used by Speaking start) under "Skapa lektion"/"Bara tal" while the text is written, and in the cassette player's readout while lesson audio is queued or recording. A lesson another learner already generated returns sooner than the estimate.
- Generated lesson audio is stored in the authenticated lesson-audio cache. Pruning retains the five newest completed lesson audios plus any active incomplete lesson or audio protected by an active job.
- Lesson-session state deliberately omits the local audio filename; iOS uses `has_audio` plus the authenticated audio endpoint to restore audio, while preserving or recovering a matching local lesson WAV when server metadata is temporarily absent.
- iOS persists the matching content hash with its local cache reference, automatically requests missing audio once, polls only while foregrounded, and exposes Generate/Retry without gating Back or Menu.
- The legacy lesson `PUT .../audio` compatibility path remains until the minimum supported app version uses durable jobs.
- Audio operations: authenticated dashboard-token metrics are at `/admin/audio/metrics` and include shared artifact/job/file counts. Preview a bounded recent-user legacy backfill with `cd backend && PYTHONPATH=. .venv/bin/python scripts/backfill_lesson_audio_jobs.py --active-days 30 --limit 100`; add `--apply` to enqueue. Artifact invalidation/private GC uses `scripts/manage_lesson_artifacts.py`, which is dry-run unless `--apply` is present. Do not backfill legacy lessons into the shared cache.
- Background playback depends on `SWE_Dialogs/Info.plist` containing `UIBackgroundModes = [audio]`. The target uses the explicit plist (`GENERATE_INFOPLIST_FILE = NO`).
- `ContentView.swift` keeps separate audio controllers for lesson/custom/history flows to avoid playback state leaking between screens.

## Encoding

- Preserve real Swedish characters and valid UTF-8. Lesson JSONs may be UTF-8 without BOM.
- On Windows, default PowerShell reads can misrender Swedish characters. Validate with explicit UTF-8 decoding before reporting mojibake.
- Do not reintroduce old Deep Research citation artifacts such as `turn...`, `cite`, or special citation marker glyphs into curriculum files.

## Verification

```bash
# iOS quick build
cd SWE_Dialogs
xcodebuild -scheme SWE_Dialogs -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' build

# Simulator design review without Sign in with Apple (DEBUG builds only):
# launch with -UIPreviewUser; it uses local user 990001 and no backend token,
# so seed Documents/users/990001/{generated_lessons,lesson_sessions}.json to see lesson screens.
xcrun simctl launch --terminate-running-process booted dima.SWE-Dialogs -UIPreviewUser

# iOS full validation
xcodebuild -scheme SWE_Dialogs -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' test

# backend tests
cd ../backend
PYTHONPATH=. .venv/bin/pytest -q tests

# audio worker/storage diagnostics (requires dashboard token)
curl -fsS -H "X-Dashboard-Token: $SVENSKA_USAGE_DASHBOARD_TOKEN" \
  https://svenska-api.dima-ib.xyz:8443/admin/audio/metrics

# live backend health
curl -fsS https://svenska-api.dima-ib.xyz:8443/health
```

## TestFlight Release

- Open [Jaha → TestFlight in App Store Connect](https://appstoreconnect.apple.com/apps/6772139426/testflight/ios). Jaha's bundle ID is `dima.SWE-Dialogs` and its Apple app ID is `6772139426`.
- Increment the app target's `CURRENT_PROJECT_VERSION` before each upload. Keep `CODE_SIGN_STYLE = Automatic`; do not add `CODE_SIGN_IDENTITY = Apple Distribution` to the project or pass it to the archive command. With automatic signing, the archive may show `Apple Development`—that is expected; the App Store Connect export re-signs it for distribution.
- Run the iOS tests, then archive with automatic provisioning:

```bash
release_dir=$(mktemp -d /tmp/jaha-testflight.XXXXXX)
xcodebuild -project SWE_Dialogs/SWE_Dialogs.xcodeproj \
  -scheme SWE_Dialogs -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$release_dir/Jaha.xcarchive" \
  -allowProvisioningUpdates archive
```

### Upload with the App Store Connect API key

The Mac credential directory is `~/.appstoreconnect/jaha/`. It holds `KeyID`, `IssuerID`, and `AuthKey_<KeyID>.p8` with file mode `600`. The AWS Zurich backup is `/home/dima/secure-secrets/app-store-connect-jaha/`, owned by `dima` with directory mode `700`. If the Mac copy is missing, restore the three files over SSH using `ibtrading-zurich` after the owner authorizes that access. Keep the key and any generated tokens out of Git and command output.

Export the signed IPA with a temporary plist at `$release_dir/ExportOptions.plist` containing `destination=export`, `method=app-store-connect`, `signingStyle=automatic`, `teamID=77FQ75SS6P`, and `manageAppVersionAndBuildNumber=false`. Upload it with the key. This flow was verified for build 26 when the Xcode account token was unavailable.

```bash
xcodebuild -exportArchive \
  -archivePath "$release_dir/Jaha.xcarchive" \
  -exportPath "$release_dir/export" \
  -exportOptionsPlist "$release_dir/ExportOptions.plist" \
  -allowProvisioningUpdates

asc_dir="$HOME/.appstoreconnect/jaha"
asc_key_id=$(cat "$asc_dir/KeyID")
asc_auth=(
  --api-key "$asc_key_id"
  --api-issuer "$(cat "$asc_dir/IssuerID")"
  --p8-file-path "$asc_dir/AuthKey_$asc_key_id.p8"
)
xcrun altool --upload-app -f "$release_dir/export/SWE_Dialogs.ipa" -t ios \
  "${asc_auth[@]}" --output-format json
```

Confirm `UPLOAD SUCCEEDED` and check the returned Delivery UUID with `xcrun altool --build-status --delivery-id "<Delivery UUID>" "${asc_auth[@]}" --output-format normal`. The normal format worked for build 26. The JSON status command crashed in altool 26.10.1. Once the build appears, use its entry in App Store Connect for the tester-facing status and the build link. Apple can validate a build while TestFlight still shows `Missing Compliance` for the export compliance questionnaire.

With an active Xcode sign-in, `xcodebuild -exportArchive` also supports uploading directly by setting `destination=upload` in the same plist.

Commit and push the build-number change after a successful upload, then pull it to the VM with `scripts/vm-sync.sh`. An iOS-only release needs no backend restart.

If simulator test launch fails with `NSMachErrorDomain Code=-308`, `FBSOpenApplicationErrorDomain Code=6`, `Busy`, or "Application failed preflight checks", recover with `xcrun simctl shutdown all`, boot the target simulator, wait for `bootstatus -b`, then rerun tests with `-parallel-testing-enabled NO` if needed.

## Google Play Internal Testing

Android's equivalent of TestFlight. Testers install from the Play Store through an opt-in link, and updates arrive automatically.

- Open [Jaha → Internal testing in Play Console](https://play.google.com/console/u/1/developers/6176251415373910773/app/4974060369297285314/tracks/internal-testing). The developer account "Jaha App" (personal, ID `6176251415373910773`) is owned by `jaha.support@gmail.com`. The package is `se.jaha.android` and the Play app ID is `4974060369297285314`. The `u/1` index depends on the browser's signed-in accounts; switch to jaha.support if the page says no access. Claude's built-in browser on the Mac is already signed in to every account this section needs.
- Tester opt-in link: https://play.google.com/apps/internaltest/4700796440441253017. Only emails on the **Friends** tester list can join.
- Google sign-in uses the Google Auth Platform project `gen-lang-client-0624175150` (number `188787889453`, shown as "SWE-dialogs"), owned by dima's personal Google account. Its consent screen is in **Testing**, so only listed test users can sign in with Google (cap 100 over the project's lifetime). Apple sign-in doesn't depend on either list.
- The Android OAuth client "Jaha Android Play" holds the Play app signing key SHA-1 `E4:3B:B6:86:D8:ED:BA:C8:65:C5:13:F4:67:A7:9A:EB:C9:9B:37:F3`; "Jaha Android Debug" holds the debug key. If Play's app signing key changes, register the new SHA-1 the same way.

### Add a friend

The friend needs a Google account and an Android phone. Do both lists: the first lets them install, the second lets them sign in with Google.

1. Play Console → Jaha → Test and release → Testing → Internal testing → **Testers** tab → open the **Friends** email list → add the email → Save changes. Keep the Friends list ticked, and click **Save** on the Testers tab if it lights up.
2. [Google Auth Platform → Audience](https://console.cloud.google.com/auth/audience?project=gen-lang-client-0624175150) (dima's account) → Test users → **Add users**. Type one email and press Enter for each address; a pasted comma-separated list becomes one invalid chip. Click **Save**.
3. Send the friend the opt-in link. They open it on the phone with the same Google account, tap **Become a tester**, and install Jaha from the Play Store link on that page. It can take up to an hour after they are added. Until the store listing is reviewed, the app is named "se.jaha.android (unreviewed)".

### Upload a new build

The upload key is `~/.android-keys/jaha-upload.jks` on the Mac (alias `upload`, SHA-1 `FD:D1:88:3E:A4:CA:07:4C:DA:A7:5E:B5:AC:F0:32:D5:88:EF:8A:27`). Its passwords are only in `~/.gradle/gradle.properties` as `jahaUpload*`. Keep both out of Git and command output. Play re-signs installs with its own app signing key.

- Increment `versionCode` (and `versionName`) in `android/build.gradle.kts` before each upload; Play rejects a versionCode it has already seen.
- Build the signed bundle on the Mac:

```bash
cd android
export JAVA_HOME="$(/usr/libexec/java_home -v 21)"
export ANDROID_HOME="$HOME/Library/Android/sdk"
./gradlew bundleRelease
# -> android/build/outputs/bundle/release/Jaha-release.aab
```

- Upload and publish straight to Internal testing via the Google Play Developer API (`androidpublisher` v3) using the service account `play-publisher@gen-lang-client-0624175150.iam.gserviceaccount.com` (JSON key at `~/.android-keys/play-publisher.json`, mode `600`, kept out of Git):

```bash
backend/.venv/bin/python scripts/play-upload.py \
  android/build/outputs/bundle/release/Jaha-release.aab \
  --notes "Short release notes for testers."
```

- Use `--check-only` to verify credentials and inspect the current `internal` track without publishing.
- The "no deobfuscation file" and "no native debug symbols" warnings are expected while R8 is off.

Commit and push the version bump after a successful upload. An Android-only release needs no backend restart.

The account is declared a non-trader (2026-12-12). Switch to trader before charging for subscriptions; Google then shows the address and phone publicly. A public release from a personal account first needs a closed test with at least 12 testers for 14 days, and the Google sign-in consent screen published (complete its Branding page first).
