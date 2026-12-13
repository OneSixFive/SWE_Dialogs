# 08 — Onboarding step 1: no login wall, placement test (iOS + Android)

Asked by dima on 2026-12-13. First part of onboarding only; the rest of onboarding and how guest progress is kept long term come later.

## What a new learner sees

1. Welcome: "Gör nivåtestet", "Börja från början", and a small "Har du redan ett konto? Logga in" for returning learners (reinstall, sign-out).
2. Placement test: at most 5 English sentences, one at a time, translated into Swedish ("Svara" or "Jag vet inte").
3. Result: "Du börjar på nivå B1, lektion 57." plus the assessor's short Swedish note. "Börja här" marks every earlier lesson done (lessons only, never Speaking) and opens Lektioner on the placed lesson; "Börja från början istället" skips the placement.
4. Sign-in lives in Mer: a guest sees "LOGGA IN" with Apple/Google instead of "Kopplade konton", and no sign-out switch.

## Decisions

- **Placement granularity: Level + Stage, starting at Week 1.** Five short answers give about three reliable bits, enough to pick one of the 8 stages with a confirmation question or two. Week placement needs five perfect bits (32 weeks) with no redundancy, so one typo or vocabulary gap would misplace by weeks; weeks inside a stage are also not a difficulty ladder (B1 S1 W4 adjective agreement is not harder than W3 preterite) and later stages recycle earlier structures (B1 S4 reviews S2-S3; B2 S1 reviews B1 S1-S2). Starting at Week 1 costs at most three weeks of partly known material, and the path already lets the learner mark days or weeks done.
- **Guest accounts, not local-only progress.** Lessons, curriculum and progress all live on the backend, so a learner without sign-in gets a server account: the app makes a random 32-byte device secret (Keychain on iOS, Keystore-encrypted prefs on Android) and trades it for a normal session at `POST /auth/guest` (subject `guest:<sha256(secret)>`), again whenever the 14-day session expires. Guests can do everything a signed-in learner can. New guest accounts are limited to 10 per IP per hour (in-process).
- **Sign-in from Mer = linking.** `/me/identities/*` from a guest links the Apple/Google sign-in to the guest's account and returns a `session_token` for the real sign-in; the app keeps it and forgets the device secret. If that Apple/Google account already has its own progress, the outcome is `switched`: the app moves to that account and the guest's progress stays behind (returning learners' history wins). Plain sign-in from the welcome screen also forgets any guest on the device.
- **Signing out** clears the guest secret and the onboarding flag, so the device starts at the welcome again.

## Backend

- `Materials/Placement/Placement_requirements.md`: condensed per Stage/Week requirements, marking what is new per stage.
- `Materials/Placement/Assessment_sentences.json`: 64 short sentences, 2 per Stage/Week, each with a reference translation and the structure it tests.
- `Materials/Level_assessor_prompt.md`: the Level assessor role.
- `app/placement.py`: `POST /auth/guest`; `POST /me/placement` (start, first sentence picked by the backend from B1 Stage 3, no model call; max 5 tests per account per day), `POST /me/placement/{id}/answers` (one Level assessor call: grade + next sentence or placement; idempotent on `question_number`), `GET /me/placement/{id}`, `POST /me/placement/{id}/apply` (marks earlier lessons completed server-side without evaluator jobs). Model `level_assessor_model` (`gpt-6.1-sol`, low; env `OPENAI_LEVEL_ASSESSOR_MODEL` / `_REASONING_EFFORT`), usage role "Level Assessor". Invalid picks are repaired by rule (`_fallback_next_sentence`, `_fallback_stage_index`).
- Cost estimate: up to 5 calls per test, ~7k input tokens each with a shared cached prefix, ~$0.02-0.04 per test.

## Open for later onboarding steps

- Guests can generate paid lessons like anyone; abuse limits beyond the guest-creation rate may be needed before a public release.
- Guest accounts that never sign in are never cleaned up.
- A guest that reinstalls the app loses its device secret, and so its progress (iOS Keychain may survive a reinstall; Android prefs do not).
