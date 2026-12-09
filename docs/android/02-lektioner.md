# Step 2: Lektioner path

Part of the [Android migration roadmap](./ROADMAP.md). Goal: the `LEKTIONER` tab shows the lesson path as on iOS (`LessonsHomeView` in `SWE_Dialogs/SWE_Dialogs/LessonView.swift`, design `docs/design/07-path-variants.png`, variant 1: step sequencer).

Done when: on the emulator, signed in with the debug test account, the path shows both levels with per-level week rows of 7 keys, completed lessons lit from server progress, the current lesson in rust with `SPELA`, the `DAG` counter showing its number, folding works and persists, the jump key scrolls to the current lesson, a long-press can mark a lesson or week done (synced to the backend), and tapping a lesson opens a placeholder lesson screen (the real one is step 3).

## Data

- **Progress:** `GET /me/lesson-sessions?summary_only=true&limit=1000` returns `{sessions: [{lesson_id, status, is_completed, has_speaking_complete, has_audio, …}]}`. Keep a `LessonProgressRepository` with a map `lessonId → (isCompleted, speakingComplete)`, refreshed when a user signs in and when the tab resumes. No local persistence beyond memory (server-first); the cached curriculum still draws the path offline, with everything unlit.
- **Active lesson:** the first lesson in curriculum order that is not completed, else the first lesson (iOS `activeLesson`).
- **Mark complete** (long-press menu "Markera lektionen som klar" / "Markera veckan som klar"): for each lesson, `GET /me/lesson-sessions/{id}`; on 404 send a fresh state; otherwise copy the session and set `state.phase = "completed"`, `state.is_completed = true`, `state.updated_at = now`. Then `PUT /me/lesson-sessions/{id}` with `state`, the session's own `generated_lesson`, `messages`, `chat_summary`, `lesson_artifact_id`, `base_server_updated_at = server_updated_at`, `client_updated_at = now`, `reset_generation = false`. Always round-trip the existing fields: the upsert replaces `messages` and `generated_lesson`. A completion is accepted even when the base timestamp is stale. Update the map optimistically and refresh afterwards. Fresh state shape (iOS `LessonState`): `lesson_id, phase, current_question_id: null, translation_quiz: null, current_translation_index: null, translation_attempts: [], mistake_notes: [], audio_file_name: null, is_completed, updated_at` (ISO 8601).

## Path model

- Group lessons into weeks (level, stage, week), weeks into level groups (B1, B2), in curriculum order. Week id `"<LEVEL>-stage-<s>-week-<w>"`, level id `"level-<LEVEL>"` (same ids as iOS, used as fold keys).
- Lesson and week numbers restart at 1 per level (already in `CurriculumLesson.number` / `weekNumber`).

## Folding

- Default: a level other than the active lesson's level is folded; a week is folded when all its lessons are done, unless it holds the active lesson.
- A tap toggles; store only overrides that differ from the default, as `"id=1;id=0"` in SharedPreferences (key `lessons_path_fold_overrides`, as iOS `@AppStorage`).
- On first show and on the jump key, unfold the active lesson's level and week.

## UI (Compose, `ui/lessons/`)

- **Header strip** pinned over the list on a faceplate band with an engraved bottom edge: `Wordmark(34.sp)` left, `CounterWheels(prefix = "DAG", digits = "%03d" of the active lesson's number or "---")` right.
- **Level strip** (shallow pocket): bone level tag, either `N VECKOR` or (folded) one lamp per week, an engraved rule, readout `ddd/ddd` completed/total, toggle lever (up when folded).
- **Week module** (`retroRecess`: near-black inset, inner shadow, 4 steel screws): header row with level tag, `VECKA n` (min width so folded lamps line up), folded lamps with speaking marks, readout `x/7` or `KLAR`. Unfolded: 7 step keys in a row, each with a lamp (amber done, rust-amber active, dark ahead) and a speaking mark above. Keys: rust for the active lesson (number plus `SPELA`), bone for done, graphite ahead (label at 70 % opacity), corner 5 dp, edge 3 dp, height 46 dp.
- **Jump key**: 56 dp graphite key bottom-left above the tab bar, arrow up or down depending on whether the active lesson is above or below the visible rows; tap unfolds and smooth-scrolls to its week.
- Light from the top-left, amber glow on lamps and readouts, no Material chrome.
- Reuse `RetroKeyFrame` from `ui/theme`; add `RetroRecess`, `SteelScrew`, `CounterWheels`, `AmberReadout`, `LevelTag`, `ToggleLever`, `Lamp`, `SpeakingMark` to `ui/theme` so later steps can share them.

## Navigation

- Lessons tab gets a nested route `lesson/{id}`: placeholder screen with a back key, `LEKTION n`, level tag, and "Kommer i nästa steg". The tab bar stays visible only on tab roots (as iOS `retroTabBar()` on root screens).

## Verification (emulator, debug test account)

1. Fresh account: B1 open, B2 folded, B1 week 1 open, lesson 1 rust with `SPELA`, `DAG 001`.
2. Long-press lesson 1 and mark it done: its lamp turns amber, lesson 2 becomes active, `DAG 002`; relaunch, and the state comes back from the server.
3. Mark B1 week 1 done: the week folds by default, the readout shows `KLAR`, and the active lesson moves to week 2.
4. Fold/unfold a level and a week; relaunch keeps the overrides.
5. Scroll far down; the jump key points up and brings the active lesson back.
6. Tap a lesson: the placeholder opens; back returns to the path at the same scroll position.
7. Airplane mode cold start: the path draws from the cached curriculum.
