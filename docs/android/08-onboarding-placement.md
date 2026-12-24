# 08 — Onboarding step 1: no login wall, placement test (iOS + Android)

Asked by dima on 2026-12-13. A2 was added below B1 on 2026-12-24, so the ladder is now A2 to B2. First part of onboarding only; the rest of onboarding and how guest progress is kept long term come later.

## What a new learner sees

1. Welcome: "Gör nivåtestet", "Börja från början", and a small "Har du redan ett konto? Logga in" for returning learners (reinstall, sign-out).
2. Placement test: at most 5 English sentences, one at a time, translated into Swedish ("Svara" or "Jag vet inte").
3. Result: "Du börjar på nivå B1, lektion 64." plus the assessor's short Swedish note. "Börja här" marks every earlier lesson done (lessons only, never Speaking) and opens Lektioner on the placed lesson; "Börja från början istället" skips the placement.
4. Sign-in lives in Mer: a guest sees "LOGGA IN" with Apple/Google instead of "Kopplade konton", and no sign-out switch.

## Decisions

- **Placement granularity: Level + Stage + Week, Week 1 by default.** The Level assessor (an LLM) judges each whole answer, so slips do not decide anything and an answer shows more than the one tested structure. Still, 5 sentences cannot test every week, weeks inside a stage are not a strict difficulty ladder, and later stages recycle earlier structures. So the assessor first finds the stage, then places at a later week only when the test directly showed the learner controls the earlier weeks of that stage (dima pushed for week placement on 2026-12-13; first version was stage-only).
- **Adaptive questioning (computerized adaptive testing).** The backend keeps a probability distribution over the 48 weeks and, after each answer, picks the sentences with the largest expected information gain; the LLM grades and chooses among the top 3 for its grade, and places within the posterior's 0.2-0.6 quantile range (suggestion at 0.4, leaning low). Simulated on the 48-week ladder with a perfect grader, about 90% of learners land within one week of their true start after 5 answers; with 10% of answers flipped (slips, lucky guesses), about 62% within one week and 88% within four. dima asked for this and for gpt-6.2-sol on 2026-12-13.
- **Guest accounts, not local-only progress.** Lessons, curriculum and progress all live on the backend, so a learner without sign-in gets a server account: the app makes a random 32-byte device secret (Keychain on iOS, Keystore-encrypted prefs on Android) and trades it for a normal session at `POST /auth/guest` (subject `guest:<sha256(secret)>`), again whenever the 14-day session expires. Guests can do everything a signed-in learner can. New guest accounts are limited to 10 per IP per hour (in-process).
- **Sign-in from Mer = linking.** `/me/identities/*` from a guest links the Apple/Google sign-in to the guest's account and returns a `session_token` for the real sign-in; the app keeps it and forgets the device secret. If that Apple/Google account already has its own progress, the outcome is `switched`: the app moves to that account and the guest's progress stays behind (returning learners' history wins). Plain sign-in from the welcome screen also forgets any guest on the device.
- **Signing out** clears the guest secret and the onboarding flag, so the device starts at the welcome again.

## Backend

- `Materials/Placement/Placement_requirements.md`: condensed per Stage/Week requirements, marking what is new per stage.
- `Materials/Placement/Assessment_sentences.json`: 96 short sentences, 2 per Stage/Week, each with a reference translation and the structure it tests.
- `Materials/Level_assessor_prompt.md`: the Level assessor role.
- `app/placement.py`: `POST /auth/guest`; `POST /me/placement` (start, first sentence = one of the 3 most informative under a flat prior, no model call; max 5 tests per account per day), `POST /me/placement/{id}/answers` (one Level assessor call: grade + next sentence or placement; idempotent on `question_number`), `GET /me/placement/{id}`, `POST /me/placement/{id}/apply` (marks earlier lessons completed server-side without evaluator jobs). Model `level_assessor_model` (`gpt-6.2-sol`, medium; env `OPENAI_LEVEL_ASSESSOR_MODEL` / `_REASONING_EFFORT`), usage role "Level Assessor". Invalid picks are repaired by rule (`_fallback_next_sentence`, `_fallback_stage_index`).
- Cost estimate: up to 5 calls per test, ~7k input tokens each with a shared cached prefix, ~$0.03-0.06 per test.

## Open for later onboarding steps

- Guests can generate paid lessons like anyone; abuse limits beyond the guest-creation rate may be needed before a public release.
- Guest accounts that never sign in are never cleaned up.
- A guest that reinstalls the app loses its device secret, and so its progress (iOS Keychain may survive a reinstall; Android prefs do not).
