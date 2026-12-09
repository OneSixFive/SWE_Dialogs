# Step 5: Speaking

Part of the [Android migration roadmap](./ROADMAP.md). Goal: the lesson screen's `TALA` key opens the speaking practice. This ports iOS `SpeakingPracticeView`, `SpeakingPracticeViewModel` and `SpeakingTurnClient`, all in `SWE_Dialogs/SWE_Dialogs/`. It's a push-to-talk phone call with the tutor (the operator scene) about the lesson.

**Paid calls:**
- The lesson's speaking plan: claude-opus-5-5. It is made once per lesson and recipe fingerprint, shared by all users, and stored in `speaking_plans`.
- Every learner turn: speech-to-text, the Speaker (claude-sonnet-5-5) and ElevenLabs TTS.
- The opening turn: Speaker plus TTS.
- "Hjälp mig svara" (the Replier) and the "EN" translation: one LLM call each.

Ask dima with a cost estimate before testing.

**Test lesson:** B1 week 6, lesson 37. dima wants to do this speaking session himself later, so the test generates and keeps its plan. The plan is shared per lesson, so a test on the debug account saves it for dima too. Don't press the "recreate plan" key, because that would throw it away. Speaking completion is stored per user, so the test doesn't touch dima's progress.

## Backend calls (all exist; no backend change)

1. `POST /me/lesson-sessions/{lesson}/speaking/sessions` (no body):
   - Returns 201 `{session_id, timeout_seconds (600), expected_wait_seconds}`.
   - Returns 409 if the user's lesson session has no generated lesson. That means the lesson must be created first (SKAPA LEKTION or BARA TAL).
   - Returns 429 with `Retry-After` on start cooldown (10 s), and 503 if speaking is unavailable.
   - If the lesson has no stored plan yet, the server starts writing it, and the opening turn waits for it.
2. `POST …/speaking/sessions/{sid}/turns`:
   - The opening turn has an empty body. Every other turn sends `Content-Type: audio/wav` with 16 kHz mono 16-bit PCM, 0.5–60 s, max 4 MB.
   - The response is NDJSON, one JSON object per line:
     - `{"type":"turn","say":"…","practice_complete":bool}`
     - `{"type":"audio","pcm":"<base64 s16le 24 kHz mono>"}` (many)
     - `{"type":"done"}`
     - `{"type":"error","detail":"…"}`
   - Errors before the stream: 404 (session ended), 422 (too short / no speech), 413, 503 (plan still preparing).
   - Timeout: 90 s for the opening, 60 s otherwise.
3. `POST …/speaking/sessions/{sid}/reply-hint` returns `{reply}`.
4. `GET …/speaking/sessions/{sid}/translation` returns `{text, translation}`, the English for the tutor's latest line. Drop it if `text` isn't the line on screen.
5. `DELETE …/speaking/sessions/{sid}` ends the session. This is best effort; the server also expires it at the timeout.
6. `GET …/speaking/plan` returns `{exists, generating}`. The recreate key (`POST …/speaking/plan/regenerate`) shows only when idle and `exists && !generating`. Port it, but don't press it in tests.

A practice whose final turn has `practice_complete` marks the lesson's speaking done for that user. It shows as `has_speaking_complete` in the lesson-session summaries, which is the path's speaking mark. Refresh progress when the speaking screen closes.

## Client state (port of `SpeakingPracticeViewModel`)

- Connection state: `idle → preparing → active → completed`, with `ending` and `failed(msg)` besides. Turn phase: `waitingForTutor | tutorSpeaking | learnerTurn | recording`.
- **Starta:**
  1. Ask for the RECORD_AUDIO permission. If it's denied, fail with "Microphone access is required…" and show an "Öppna inställningar" key that opens the app settings.
  2. Start the session, schedule the hard timeout (min(timeout, 600) s → fail "…10-minute safety limit."), then set state active and run the opening turn with no audio.
- **Opening countdown:** when the opening's first audio arrives, hold playback and count 3, 2, 1 in the talk key (1 s each), then play.
- **Turn playback:**
  - Queue the PCM into an `AudioTrack` (24 kHz mono, PCM16, streaming).
  - Start playing after 250 ms of audio is buffered, 250 ms have passed, or `done` arrives. At that point show the tutor text and set phase to `tutorSpeaking`, which also clears the hint and translation.
  - When playback has drained, move to `learnerTurn`, or complete if `practice_complete`.
  - Keep the last reply's PCM for "Lyssna igen" (replay).
- **Talk key:**
  - On `learnerTurn`, start recording (AudioRecord 16 kHz mono PCM16 into memory, max 60 s, then auto-send).
  - On `recording`, stop, and if the clip is under 0.5 s show the notice "That was too short. Tap, speak, then tap again."; otherwise wrap it in a WAV header and run the turn.
- **Failures:**
  - A 404 on a turn fails the practice: "This Speaking practice has ended. Please start again."
  - An opening failure also fails the practice.
  - A failed learner turn shows the notice and goes back to `learnerTurn`.
- **Completion:** set state completed, fetch the final line's translation (8 s cap), then end the transport (DELETE).
- **Leaving:** the close/back key and the app going to the background end the session (DELETE), like iOS on `.background`.

## UI (`ui/speaking/SpeakingScreen.kt`, full screen over the lesson; route `lesson/{id}/speaking`)

- **Top row:**
  - `AVSLUTA` key, labelled `STÄNG` when idle or completed.
  - The recreate-plan key (↻, idle only).
  - The amber status readout: REDO, FÖRBEREDER…, GÖR DIG REDO, DIN TUR, LYSSNAR…, LÄRAREN TÄNKER…, LÄRAREN TALAR, AVSLUTAR…, KLART!, FEL.
- **Operator scene:**
  - Port the iOS artwork (`OperatorShadow`, `OperatorBase`, `OperatorWork`/`OperatorWork2`, `OperatorTalk` + `OperatorMouth`; 932×1456 px source; mouth rect 647,197,196×154) into `res/drawable-nodpi`, converted to WebP to save space.
  - Poses:
    - working: frames alternate every 0.2 s in the iOS pattern.
    - talking: the mouth flaps every 0.11 s with the iOS hash rule.
    - listening: the talk frame with the mouth closed.
    - resting: the work frame, still.
  - The cross-fade between the work and talk frames takes 0.22 s.
  - The oscilloscope glass (152,189,116×136) is drawn with an animated amber trace.
  - The coiled cord can be a simple dark bezier from the key to the cord exit (415,1456) for now.
- **Talk key:** 96 dp round key inside a lit collar ring.
  - Ring colour: green on your turn, rust while recording (breathing ring), amber while the tutor talks, ochre while waiting, olive when completed, pencil red on failure.
  - The key shows the countdown digit, a progress spinner while waiting, or "TALA" with a mic/stop mark.
- **Detail line**, 2 lines, fixed height:
  - Idle: "Mikrofonen startar först när du trycker på Starta."
  - Your turn: "Tryck på TALA, svara på svenska och tryck igen när du är klar."
  - Recording: "Tryck igen när du är klar."
  - Otherwise: notices, the failure message, or "Läraren har avslutat övningen."
- **Control slot**, 100 dp:
  - `STARTA` (rust); `FÖRSÖK IGEN`; or the loading strip "Läraren förbereder samtalet · ca N s".
  - Once there is tutor text: `VISA LÄRARENS ORD` / `DÖLJ TEXTEN` (bone, latches), `↺` replay, and `HJÄLP MIG SVARA` / `DÖLJ FÖRSLAGET`.
- **Revealed text** lays over the top of the scene:
  - A paper sheet with the tutor's line and a small `EN` key that shows the translation under a rule.
  - Below it, a "Du kan säga:" sheet with the hint.
  - Tapping outside the keys hides both.
- **Lesson screen:** `TALA` is enabled when the lesson is generated (it no longer needs audio). It pauses the tape and opens the speaking route. On return, refresh progress.
- **Manifest:** add `RECORD_AUDIO`. Keep the screen on while active.

## Verification (Pixel 8 emulator; host mic or a scripted input)

Free:
1. TALA opens the speaking screen, idle, with the scene, REDO and the idle text. STÄNG returns.
2. Microphone permission denied leads to the failure state with the settings key.
3. No crashes.

Paid (ask dima first, lesson 37):
4. Open lesson 37 on the debug account and create it (cache hit if a current shared artifact exists; BARA TAL avoids audio).
5. STARTA. The plan generates once, then the countdown, then the opening plays with the talking pose.
6. Two or three learner turns. Feed speech through the emulator's host microphone, for example macOS `say -v Alva "…"` while recording.
7. Try each of these once: replay, show text, EN, and Hjälp mig svara.
8. End with AVSLUTA. Check that the plan is stored for lesson 37 (`speaking/plan` exists).

Get the cost estimate from the usage records (SpeakingPlan, speaker, transcription, TTS, replier, translation) before asking.
