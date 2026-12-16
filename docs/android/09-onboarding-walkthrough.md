# 09 — Onboarding step 2: one-off explainer cards (iOS + Android)

Asked by dima on 2026-12-13 (bead `svenska-55u`). Follows step 1 ([08-onboarding-placement.md](./08-onboarding-placement.md)): welcome, placement test, Lektioner opens on the placed lesson. This step explains what to do next.

## Shape

Small one-off tips shown in sequence, one short sentence each, pointing at the control they explain: the screen is dimmed with a lit amber cut-out around the control, and a small paper bubble sits above or below it with the sentence, an **EN** key that shows the English (same key as the tutor's text in Speaking), and **Vidare** (or **Okej** on the last tip; not "Nästa", which is a lesson key). Each tip shows once. dima on 2026-12-13 (after the first version, one big card per screen): no single overwhelming guide, several popups in the order a lesson is done, each tied to its UI element, and the lesson tips only once the lesson is ready on the lesson screen, not after Skapa lektion.

Only learners who finish onboarding on this device see the tips (`walkthrough_active`), and Mer's "Introduktion" replays them. Signing out clears them. The texts are fixed in the apps (no model calls).

## The tree

```
Lektioner ── "Här är din nästa lektion…" (lit lesson tile)
   │ tap a lesson
   ├─ nobody has written it ── "Den här lektionen är ny… ca N s" (Skapa lektion) → "Vill du bara prata?…" (Bara tal)
   │                               (nothing while it is written)
   ├─ written, no audio yet ── "Tryck på SKAPA LJUD här, ca N s" (tape deck)
   └─ ready on the lesson screen (text + audio, or Bara tal):
        "Börja med att lyssna på dialogen." (tape deck)
        "Här kan du läsa dialogen." (DIALOG key)
        "Svara på lärarens frågor här, på svenska." (input)
        "Markera ett ord för att översätta det." (chat paper)
        "Till sist pratar du med läraren här." (TALA)
   first accepted answer ── "Tryck på Nästa för att gå vidare. Håll in den om du vill gå tillbaka." (Nästa)
   first translation ── "Skriv de engelska meningarna på svenska, en i taget." (input)
   TALA (Speaking), before Starta:
        "Här börjar du samtalet med läraren." (Starta)
        "Telefonen frågar om mikrofonen, svara Tillåt." (Starta)
        + no stored plan: "Första gången tar det upp till en minut innan läraren börjar."
   first learner turn in a call:
        "Tryck här för att svara, och igen när du är klar." (talk key)
        "Här ser du vad läraren sa." (Visa lärarens ord)
        "Här hör du läraren igen." (↺)
        "Här får du ett förslag på svar." (Hjälp mig svara)
```

## Code

- iOS: `WalkthroughCards.swift`: step ids, texts, seen flags (UserDefaults), `.coachAnchor(_:)` (anchor preference) on the controls and `.coachMarks($queue)` (overlay reading the anchors) on each screen; hooks in `LessonsHomeView`, `LessonDetailView`, `SpeakingPracticeView`.
- Android: `ui/onboarding/Walkthrough.kt`: same ids and texts, `Modifier.coachAnchor` (window bounds) and `CoachMarkHost` (full-window popup); hooks in `LessonsScreen`, `LessonScreen`, `SpeakingScreen`.

## Later

- Cards for Ord and Mer, if wanted.
- A persistent "first steps" checklist on Lektioner (from the guide) instead of, or next to, the cards.
