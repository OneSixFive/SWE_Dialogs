# Android Migration Roadmap

Goal: bring the Jaha iOS app (`SWE_Dialogs/`) to Android (`android/`, package `se.jaha.android`) with the same learner experience, against the same backend.

Status as of 2026-12-09: steps 1 (Foundation, d48faa7) and 2 (Lektioner path, 9556516) done and verified on the emulator. Step 3 (Lesson screen, bf4318c + fixes 39e8498, 965bdd4) done: one full paid lesson verified on the emulator for $0.056. Step 4 (Ord, 46b0a95 + fixes b3733fc) done: one full paid practice verified for $0.029. Step 5 (Speaking, 6bd5950 + 9f1575e) done: paid tests on lesson 37 passed, including real spoken turns on a Xiaomi 12 (Android 15) on 2026-12-09. Step 6 (Mer, 3d87c75) done and verified on the emulator. Step 7 (Release) in progress: Play Console internal testing live since 2026-12-14 with release 1 (0.1), release signing (d99c70d) and the Play signing SHA-1 registered for Google sign-in; see [Google Play Internal Testing](../RUNBOOK.md#google-play-internal-testing). Still open: R8, Apple sign-in finish, app icon.

## Decisions so far

- **Thin client, server-first.** Android loads sessions, lessons, audio and practices from the backend. It does not copy the iOS offline-first sync (local file stores, dirty-upload queue, local/remote conflict adoption, uploading phone-made audio, pre-server progress backfill via `/me/lesson-progress/sync`). Those exist because iOS started local-only; Android has no old data to migrate.
- **Lesson step logic stays in the apps.** The phase machine (`notStarted → generated → listening → comprehension → discussion → translation → completed`), active question / translation index, translation attempts, mistake notes (cap 30) and completion are owned by the client, as on iOS (`LessonSessionStore`, `LessonState.apply`). Android re-implements them. No backend move planned.
- **Answer grading is server-side** (LLM on the VM). `LessonValidator` on iOS only repeats format checks the backend already does; Android skips it.
- **Curriculum comes from `GET /curriculum`** (signed-in, ETag / `If-None-Match`, 304 when unchanged). Android caches the last good copy; it never bundles `curriculum.json`. Lesson briefs live only in `Materials/Lessons/`.
- **Not ported:** legacy `Stage4*` files, `LessonValidator`.
- **UI:** Jetpack Compose, following `docs/design/README.md` (graphite device direction, `07-*` variants are the build target). Learner-facing labels uppercase Swedish; no curriculum metadata shown.
- **Git:** commit and push straight to `main` (no PRs). Backend changes deploy with `scripts/vm-sync.sh --restart-backend`.

## Steps

| # | Step | Scope | Main iOS reference | Depends on |
|---|------|-------|--------------------|------------|
| 1 ✅ | **Foundation** | Compose + navigation, app container, backend client (auth header, JSON, errors, 401 → sign-out), session/auth moved into it, retro theme tokens + assets, tab shell (`LEKTIONER`, `ORD`, `MER`), curriculum fetch + cache | `RetroTheme.swift`, `RetroObjects.swift`, `BackendClient.swift`, `AppSessionStore.swift`, `CurriculumStore.swift` | – |
| 2 ✅ | **Lektioner path** | Step sequencer (one row of 7 keys per week, lamps for finished days), per-level numbering, folding, jump to active lesson, lesson summaries from `GET /me/lesson-sessions?summary_only=true` | `LessonView.swift` (`LessonsHomeView`, `LessonPathWeek`) | 1 |
| 3 ✅ | **Lesson screen** | Artifact resolve + job polling (`/lessons/artifacts/resolve`, `/lessons/artifacts/jobs/{id}`), dialogue tape player (audio status/generate/download), Interactor chat (`/lessons/message`, client-built payload), comprehension → discussion → translation flow, session upsert (`PUT /me/lesson-sessions/{id}`, concurrency token), regenerate, text-selection translation lookup | `LessonView.swift` (`LessonDetailView`), `LessonSessionStore.swift`, `LessonModels.swift`, `AudioPlayerController.swift`, `TranslatableTextView.swift` | 1, 2 |
| 4 ✅ | **Ord** | Vocabulary practices: list/history, generate, chat, next, abandon (`/me/vocabulary-practices…`) | `VocabularyPracticeView.swift`, `VocabularyPracticeStore.swift`, `VocabularyPracticeModels.swift` | 1 |
| 5 ✅ | **Speaking** | Push-to-talk WAV recording (min 0.5 s, max 60 s), NDJSON turn stream with base64 24 kHz s16le PCM playback, loading strip with `expected_wait_seconds`, 3-2-1 countdown, reveal/replay/EN keys, "Hjälp mig svara" reply hint, 10-minute limit, end on background | `SpeakingPracticeView.swift`, `SpeakingPracticeViewModel.swift`, `SpeakingTurnClient.swift` | 1, 3 |
| 6 ✅ | **Mer** | Account plate, sign-out, linked accounts | `ContentView.swift` (Mer) | 1 |
| 7a | **Apple or Google + linking** | Apple sign-in on Android done 2026-12-10 (Services ID `se.jaha.android.signin`, callback on :8443). Account linking in both apps + Google on iOS: see [07-account-linking.md](./07-account-linking.md) | `AppSessionStore.swift`, `ContentView.swift` (Mer) | 6 |
| 8 | **Onboarding: placement test** | No login wall: welcome, guest account, Level assessor placement test, path opens on the placed lesson, sign-in in Mer. Both apps; see [08-onboarding-placement.md](./08-onboarding-placement.md). Code done 2026-12-13, not yet built or tested | `OnboardingView.swift` | 7a |
| 9 | **Onboarding: explainer cards** | One-off paper cards with an EN key (path, new vs already-written lesson, lesson steps, translation, Speaking with/without a stored plan). Both apps; see [09-onboarding-walkthrough.md](./09-onboarding-walkthrough.md). Bead `svenska-55u`. Code done 2026-12-13, not yet built | `WalkthroughCards.swift`, `ui/onboarding/Walkthrough.kt` | 8 |
| 7 | **Release** | Enable R8 minification for release (strips the unused debug test sign-in code), release signing key + its SHA-1 in Google Auth Platform, Apple sign-in finish (Services ID + HTTPS callback, account continuity check), app icon, Play Console internal testing | `android/README.md` | 1–6 |

Follow-ups found so far: cache the last lesson progress locally so an offline start shows the right current lesson (step 2 keeps it in memory only); consider a bundled monospace font for digits, since system monospace looks lighter than iOS. From step 3: a failed chat send stays in the chat with no retry key (can leave a duplicate answer); remove the now-unused `TranslateTextToolbar`/`SelectionMenu` code (Compose 1.9 uses its own text menu, Översätt is added through that API, so the menu shows the system "Copy" label). From step 4: Översätt now clears the selection (b3733fc), not yet verified live; check it in the next paid test. From step 5: the emulator's virtual mic delivers silence even with host audio on, so test spoken turns on a real phone (dima's Xiaomi 12 over USB); backend "No speech was detected" text is English.

Apple sign-in on Android (bead `svenska-b97`) can be finished any time once the Apple Services ID and `/auth/android/apple/callback` URL are registered in the Apple developer portal; it does not block steps 1–6.

## Working notes

- **Paid API calls need dima's OK first.** Before any test that triggers paid LLM/TTS calls (lesson generation, lesson chat, lesson audio, Speaking, vocabulary practice, evaluator jobs with real evidence), stop and ask dima with a cost estimate. Free: path, progress, marking lessons done without chat or translation answers (the evaluator job is skipped for no evidence).
- **Pick cache-hit lessons for paid tests.** A saved lesson only resolves for free if it was made with the current generation model and audio setup; older saved versions (e.g. B1 weeks 1–2, made with gpt-5.6-sol) regenerate. Check the cache key on the VM first. Stop and ask dima if a test loops, retries, or drifts above its estimate.
- Emulator tests use the debug test sign-in (account `dev:android-test`, user id 8); see `android/README.md`.

- Detailed plans live next to this file, one per step: [01-foundation.md](./01-foundation.md), [02-lektioner.md](./02-lektioner.md), [03-lesson-screen.md](./03-lesson-screen.md), [04-ord.md](./04-ord.md), [05-speaking.md](./05-speaking.md), [06-mer.md](./06-mer.md). Workflow per step: write the plan, update this roadmap, implement, verify on the Pixel 8 emulator with the debug test sign-in, push to main.
- Build: JDK 21, Android SDK 36, `cd android && ./gradlew assembleDebug`. Emulator: Pixel 8.
- Keep this roadmap's status line and the step table up to date as steps finish.
