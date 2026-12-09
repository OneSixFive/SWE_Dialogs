# Step 4: Ord (vocabulary practice)

Part of the [Android migration roadmap](./ROADMAP.md). Goal: the Ord tab works like iOS `VocabularyHomeView` and `VocabularyPracticeDetailView` (`SWE_Dialogs/SWE_Dialogs/VocabularyPractice*.swift`). Show a history of practices, start a new one (5 English sentences built from words the learner has met), answer each in Swedish in a tutor chat, step through with NÄSTA, end early from the menu.

Unlike lessons, the **server owns all state** here (quiz, current index, answered ids, messages, status). The client only shows the returned practice and posts actions, so there's no step machine to port.

**Paid calls:**
- `POST /me/vocabulary-practices` generates the quiz (gpt-5.6-terra, medium).
- Each `POST …/messages` is one interactor call (gpt-5.6-terra, low). This includes a selection "Översätt".

`next`, `abandon`, the list and `GET` are free. Ask dima with a cost estimate before testing the paid calls (see ROADMAP).

## Backend calls (all exist; no backend change)

| Call | Body | Returns |
|---|---|---|
| `GET /me/vocabulary-practices` | none | `{practices: [summary]}`, newest first |
| `GET /me/vocabulary-practices/{id}` | none | full practice; 404 if missing |
| `POST /me/vocabulary-practices` | empty | full practice (`active`); 502 if generation failed (practice saved as `failed`) |
| `POST /me/vocabulary-practices/{id}/messages` | `{latest_user_message, translation_lookup?}` | full practice with both new messages appended; 409 on chat limit or invalid state |
| `POST /me/vocabulary-practices/{id}/next` | empty | full practice; on the last sentence this completes it |
| `POST /me/vocabulary-practices/{id}/abandon` | empty | full practice (`abandoned`) |

- A summary holds `id, course_level, stage_number, status (generating|active|completed|abandoned|failed), current_question_index, answered_count, created_at, updated_at, completed_at`.
- A full practice adds `progress_cutoff_absolute_day`, `quiz {opening_text?, questions:[{id, sentence_en}]}`, `state {current_question_index, answered_question_ids, completed?}` and `messages [{id, role, content, created_at}]`.
- Client rule from iOS: `canAdvance = status == active && answered_question_ids contains the current question id`. The NÄSTA label reads "Avsluta övningen" on index 4 and "Nästa mening" otherwise.
- A translation lookup uses source_kind `vocabulary_practice`, source_id = practice id, surface `vocabulary_practice_message`, and the practice's course level. The message text is the same "Please translate X." as in lessons.

## Code

- `data/VocabularyModels.kt`: DTOs above (kotlinx.serialization, ignoreUnknownKeys). Reuse `ChatMessage`-like rendering, but keep separate DTOs because the server fills the messages.
- `data/VocabularyRepository.kt` (in AppContainer):
  - It holds `practices: StateFlow<List<Summary>>` and `sessions: StateFlow<Map<id, Practice>>`.
  - Calls: `refresh()`, `create()`, `load(id)`, `send(id, text, lookup)` (adds the user message optimistically), `advance(id)` and `abandon(id)`.
  - Each response updates both maps and keeps the list sorted newest first.
  - It clears on sign-out and refreshes on sign-in, like progress.
- `ui/words/WordsScreen.kt`: the home screen.
  - Wordmark, `NY ÖVNING` rust key (68 dp) that shows "Skapar övning…" while generating, and an error note.
  - Empty text: "Inga övningar ännu. Tryck på NY ÖVNING för fem meningar att översätta."
  - Slips (paper with three punch holes): date `d MMM` (sv) plus time in digits, an amber `n/5`, and a rotated stamp: GODKÄND (olive) / PÅGÅR (rust) / AVBRUTEN / FEL (soft ink).
  - Pull to refresh; it also refreshes on resume.
- `ui/words/PracticeScreen.kt` (route `words/practice/{id}`, tab bar hidden):
  - Top strip: back key, CounterWheels 1–5 with answered and current lit (tap opens the Meningar panel), and a `⋯` key.
  - Meningar panel: paper list of the 5 sentences with ✓ / ● / ○ marks.
  - Menu panel: `AVSLUTA ÖVNINGEN` (dark key, confirm dialog "Avsluta övningen?" / "Den ofärdiga övningen sparas i historiken som avbruten."). When not active it reads "Den här övningen är avslutad och kan bara läsas."
  - The chat paper reuses the lesson `ChatLine`, `TypingDots` and bold rendering, plus the Compose 1.9 text-menu Översätt (only while active).
  - Input ledge only while active: text field, NÄSTA (enabled by canAdvance), SKICKA.
- Share the chat and input pieces with the lesson screen where it's easy. Move them into `ui/common/` if both use them.

## Verification (Pixel 8 emulator, debug test account)

Free:
1. The Ord tab shows the list: empty text for the test account, or slips if practices exist.
2. If a practice exists (check the DB read-only), open it and check the panels, the counter wheels, read-only mode for finished ones, and back navigation with the tab bar coming back.
3. No crashes in logcat.

Paid (ask dima first):
4. NY ÖVNING (1 generation), answer 5 sentences (5 calls), NÄSTA to the end, plus one Översätt (1 call). Check the slip reads GODKÄND 5/5.
5. Start a second practice to test AVSLUTA ÖVNINGEN? Only if dima agrees, since it costs another generation. Otherwise check that the confirm dialog opens and Avbryt closes it.

Get the cost estimate from the usage records (vocabulary quiz and interactor roles) before asking.
