# Step 3: Lesson screen

Part of the [Android migration roadmap](./ROADMAP.md). Goal: tapping a lesson on the path opens the real lesson (iOS `LessonDetailView` in `SWE_Dialogs/SWE_Dialogs/LessonView.swift`, design `docs/design/07-lesson-variants.png` variant B): create/load the dialogue, play its audio, answer the 3 comprehension questions in the chat, discuss, translate 5 sentences, finish.

**Paid calls:** lesson generation (Claude Opus), lesson audio (ElevenLabs), every chat turn and the translation quiz (Interactor), and the evaluator after a completed lesson with answers. Before testing any of these, ask dima with a cost estimate (see ROADMAP). Prefer lessons whose shared artifact and audio already exist on the server: resolving them is a cache hit and costs nothing.

## Data and backend calls (all exist; no backend change)

- **Open:** `GET /me/lesson-sessions/{id}` (404 = no session yet). Gives `state`, `messages`, `generated_lesson`, `lesson_artifact_id`, `server_updated_at`, `has_audio`, `audio_auto_generate`.
- **Create lesson** (`SKAPA LEKTION`, or `BARA TAL` = no audio): `POST /lessons/artifacts/resolve {lesson_id, mode: "shared", request_audio}`. 200 with `artifact` = done (cache hit or generated); 202 with `job_id` = poll `GET /lessons/artifacts/jobs/{job_id}` every `retry_after_seconds` (≥1 s, max 180 tries) until `artifact`, or `status == "failed"`. Then set `phase = "generated"` and upsert the session with `generated_lesson = artifact.generated_lesson` **verbatim** and `lesson_artifact_id = artifact.id` (the server checks the content hash).
- **Audio:** `GET /me/lesson-sessions/{id}/audio/status` → `missing | pending | running | ready | failed` + `content_hash`. If `missing` and `audio_auto_generate`, `POST …/audio/generate`. Poll status with backoff 1 s → 8 s while pending/running. When ready, `GET …/audio?expected_content_hash=<hash>` (check header `X-Lesson-Audio-Content-Hash`), cache the WAV in `cacheDir/lesson_audio/<lesson>-<hash>.wav`, reuse it when the hash matches. When audio is ready, `phase` moves from `generated` to `listening`. `GET /me/loading-estimates` gives `lesson_text_seconds` / `lesson_audio_seconds` for the loading strips.
- **Chat turn:** `POST /lessons/message {payload (curriculum brief verbatim), generated_lesson, state, chat_history, latest_user_message, model: "gpt-6.1-sol", reasoning_effort: "low", translation_lookup?}` → `{assistant_text, state_patch: {phase?, current_question_id?, mistake_notes_add[]}, translation_quiz?: {sentences_en[5]}}`. `model`/`reasoning_effort` are ignored by the server but required.
- **Session sync:** after every local change, `PUT /me/lesson-sessions/{id}` with the whole `state`, `generated_lesson`, `messages`, `client_updated_at`, `base_server_updated_at`, `lesson_artifact_id`, `reset_generation`. One upload at a time per lesson; if more changes arrive meanwhile, upload again after. On 409 the body's `detail.current` is the server session: adopt it and show "Lektionen ändrades på en annan enhet." Mark the path progress map when `is_completed` flips.
- **Regenerate** (`NY DIALOG`, confirm first): `POST /me/lesson-sessions/{id}/regenerate {operation_key (random, kept until success), base_server_updated_at}`; repeat while `status == "running"` (wait `retry_after_seconds`); on `succeeded` adopt `session` and `artifact.generated_lesson`, then reconcile audio.

## Client state machine (port of `LessonSessionStore` + `LessonDetailView`; no server equivalent)

State JSON is the iOS `LessonState`: `lesson_id, phase, current_question_id, translation_quiz, current_translation_index, translation_attempts[{id, sentence_index, answer, created_at}], mistake_notes[{category, note}], audio_file_name (always sent null), is_completed, updated_at`. Messages: `{id (UUID), lesson_id, role: user|assistant, content, created_at}`.

- Phases: `notStarted → generated → listening → comprehension → discussion → translation → completed`.
- When audio is ready (or the lesson is text-only) and there are no messages, append the opening tutor message: `"Lyssna på lektionens ljud och svara sedan på förståelsefrågorna här. Du kan också fråga om ord eller grammatik från dialogen.\n\nFråga 1: **<q1>**"`.
- Question prompt: `"Fråga N: **<question_sv>**"`. Discussion prompt: `"Läs dialogen en gång till. Fråga om ord, uttryck eller något som är oklart."`. Translation prompt: `"Översätt i/5: **<sentence_en>**"`. Finish: `"Klart. Lektionen är markerad som färdig."`.
- Sending: before the first send in an early phase set `phase = comprehension`, `current_question_id = current or first`. Append the user message, call the Interactor with the history including it, then apply the response: append `mistake_notes_add` (keep the last 30); if `translation_quiz` is present set it, `current_translation_index = 0`, `phase = translation`. Ignore other patch fields (the app owns transitions). Append a translation attempt when sending during the translation phase (keep 50). Append the assistant text.
- NEXT key (enabled when the active question/sentence has a user reply after its prompt, or in discussion): next question → set `current_question_id`, append its prompt; after question 3 → `phase = discussion`, append the discussion prompt and flash the DIALOG key; in discussion → request the quiz with `latest_user_message = "SYSTEM_UI_ACTION: start_translation_quiz"` (sent with a synthetic user message appended to the history, not stored), append the reply and the first translation prompt; in translation → next sentence prompt, or after the last mark completed and append the finish line.
- A lesson is finished when `is_completed && translation_quiz != null`; completed-from-path lessons still run their questions.
- Stage headings in the chat (`LYSSNA OCH SVARA`, `SAMTAL OM DIALOGEN`, `ÖVERSÄTT`) derive from tutor messages as iOS `LessonChatStage` does.
- Translation lookup: long-press-select text in the dialogue or chat → "Översätt" → send `"Please translate <selection>."` with `translation_lookup {selected_text, source_kind: "lesson", source_id, source_surface: generated_dialogue | lesson_chat | lesson_practice_panel, visible_course_level, created_at}`.
- Menu: `NY DIALOG` (regenerate), `KLAR` (mark completed), `NOLLSTÄLL` (fresh state with `phase = listening` if audio exists else `generated`, no messages; then the opening message), `SKAPA LJUD` when audio is missing/failed.

## UI (Compose, `ui/lesson/`)

- **Pre-generation:** back key, cassette (drawn: body, two reels that turn while generating), amber readout `TOMT BAND` / `SPELAR IN…`, `SKAPA LEKTION` (rust, 70 dp) and `BARA TAL` (graphite), a loading strip "Skriver lektionen · ca N s" from the estimate, error on a rust note.
- **Lesson:** top strip in one recess: back, divider, `DIALOG` / `ÖVA` / `⋯` keys that latch (rust) and open one panel, divider, `TALA` bone key (disabled until step 5). Under it the tape strip: play/pause, −5 s, progress bar with elapsed/total in amber, states "Skapar ljud… ca N s" / failed with retry. Panels: Dialog = paper sheet with `ANNA`/`ERIK` names in rust label font and lines in reading font, scrollable, half the area; Öva = current translation sentence or the 3 questions; Menu = the keys above in a recess.
- **Chat paper** fed from under a steel roller: tutor lines left in dark-brown ink under `LÄRAREN`, learner lines right in orange under `DU`, `**bold**` rendered bold, stage headings ruled across, typing indicator, errors in pencil red. Scrolls to the bottom on new messages.
- **Input ledge** (walnut): text field on paper, `NÄSTA` key (arrow, enabled per the rules above), `SKICKA` (return-key glyph); disabled until audio is ready (or text-only).
- Media: `MediaPlayer` on the cached WAV; pause when leaving the screen.
- The path refreshes progress when returning.

## Verification

Free (emulator, test account): open a lesson with no session → pre-generation screen; back works; layout of all states with fake/offline data; reopen a lesson that has a server session from earlier (if any) and see its chat.
Paid, only after dima's OK with an estimate: create one lesson (prefer a cache hit), play audio, answer 3 questions, discussion, translation quiz with 5 answers, finish; check the path shows it done and iOS shows the same chat for that account if signed in there.
