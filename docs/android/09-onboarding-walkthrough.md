# 09 — Onboarding step 2: one-off explainer cards (iOS + Android)

Asked by dima on 2026-12-13 (bead `svenska-55u`). Follows step 1 ([08-onboarding-placement.md](./08-onboarding-placement.md)): welcome, placement test, Lektioner opens on the placed lesson. This step explains what to do next.

## Shape

Short paper cards laid over the screen, one at a time, each shown once. Swedish text with an **EN** key in the corner that reveals the English translation underneath (same key and look as the tutor's text in Speaking), and one **Okej** key to close. No tour up front: each card appears the first time the learner reaches the thing it explains (from the onboarding guide dima shared: "teach in context", "use the wait", "primer before a system permission prompt"; the rest of that guide, paywalls, goal quizzes, founder notes, does not apply here).

Only learners who finish onboarding on this device see the cards (`walkthrough_active`, set when onboarding completes). Existing accounts never see them. Each card has its own "seen" flag; signing out clears them together with the onboarding flag. The texts are fixed in the apps (no model calls, no cost).

## The tree

The branch is the first lesson the learner opens: was it already written by someone else (shared artifact, opens at once), or must it be written now (Skapa lektion, ~N s wait)? Speaking branches the same way on whether the lesson's Speaking plan exists.

```
Lektioner ── card 1 "Din väg"
   │
   tap a lesson
   ├─ lesson already written (shared) ──────────► card 3 "Så går en lektion till" (+ "ljudet spelas in" if audio in flight, + "tryck på SKAPA LJUD" if the shared copy has no audio)
   └─ lesson not written yet ── card 2 "Ny lektion" (Skapa lektion / Bara tal, ~N s)
                                   │ tap Skapa lektion / Bara tal
                                   └─ while it writes ──► card 3 "Så går en lektion till" (uses the wait)
   │
   first translation sentence ── card 4 "Översätt"
   │
   TALA (Speaking screen)
   ├─ plan exists ── card 5a "Prata med läraren"
   └─ no plan yet ── card 5b "Prata med läraren" + "first time takes up to a minute"
```

## Copy

1. **Din väg** — Varje ruta är en lektion. Den som lyser är din nästa lektion. Tryck på den för att börja.
   EN: *Your path.* Each tile is a lesson. The lit one is your next lesson. Tap it to start.
2. **Ny lektion** — Ingen har gjort den här lektionen än, så den skrivs nu bara för dig. Tryck på Skapa lektion. Texten tar ungefär N sekunder, sedan spelas ljudet in. Vill du hoppa över ljudet och bara prata? Välj Bara tal.
   EN: *A new lesson.* Nobody has done this lesson yet, so it is written now, just for you. Tap Skapa lektion. The text takes about N seconds, then the audio is recorded. Want to skip the audio and just talk? Choose Bara tal.
3. **Så går en lektion till** — 1. Lyssna på dialogen. Under DIALOG finns texten. 2. Svara på lärarens frågor i chatten, på svenska. Korta svar räcker, och misstag är okej. 3. Översätt några meningar. 4. Tryck på TALA och prata med läraren. Markera ett ord för att översätta det.
   (+ audio being recorded: Ljudet spelas in just nu, det tar ungefär N sekunder. / + shared text without audio: Den här dialogen har inget ljud än. Tryck på SKAPA LJUD, det tar ungefär N sekunder.)
   EN: *How a lesson works.* 1. Listen to the dialogue. DIALOG has the text. 2. Answer the teacher's questions in the chat, in Swedish. Short answers are fine, and mistakes are okay. 3. Translate a few sentences. 4. Tap TALA and talk with the teacher. Select a word to translate it.
4. **Översätt** — Nu får du fem meningar på engelska. Skriv dem på svenska, en i taget. Läraren rättar och förklarar.
   EN: *Translate.* Now you get five sentences in English. Write them in Swedish, one at a time. The teacher corrects and explains.
5. **Prata med läraren** — Tryck på Starta. Telefonen frågar om mikrofonen, svara Tillåt. Tryck på luren för att svara, och tryck igen när du är klar. Visa lärarens ord visar texten, och Hjälp mig svara ger ett förslag. Övningen är ungefär tio svar.
   5b adds: Första gången förbereder läraren samtalet. Det kan ta upp till en minut efter Starta.
   EN: *Talk with the teacher.* Tap Starta. Your phone asks about the microphone: choose Allow. Tap the handset to answer, and tap again when you are done. Visa lärarens ord shows the text, and Hjälp mig svara suggests a reply. The practice is about ten replies. (5b: The first time, the teacher prepares the conversation. It can take up to a minute after Starta.)

EN scrolls the card to the English text (long cards scroll; iOS also flashes the scroll bar).

## Code

- iOS: `WalkthroughCards.swift` (card ids, texts, seen flags in UserDefaults, `WalkthroughCardOverlay` view); hooks in `LessonsHomeView`, `LessonDetailView`, `SpeakingPracticeView`; flag set in `OnboardingView`, cleared in `AppSessionStore` sign-out.
- Android: `ui/onboarding/Walkthrough.kt` (same ids and texts, `SharedPreferences`, `WalkthroughCardOverlay` composable); hooks in `LessonsScreen`, `LessonScreen`, `SpeakingScreen`; flag set in `SessionStore.completeOnboarding()`, cleared on sign-out.

## Later

- Cards for Ord and Mer, if wanted.
- A persistent "first steps" checklist on Lektioner (from the guide) instead of, or next to, the cards.
