# 07 · Sign in with Apple or Google, link accounts (Android + iOS + backend)

Asked by dima on 2026-12-10: both apps sign in with Apple **or** Google, and Mer can link the other one so either opens the same progress.

## Backend (ad828e0, deployed 2026-12-10)

- `user_identities(subject PK, user_id, email, created_at)` (migration 20, backfilled from `users.apple_sub`). Session tokens carry the sign-in subject (`<apple sub>`, `google:<sub>`, `dev:…`) and resolve through this table; `users.apple_sub` stays the account's original subject.
- `POST /me/identities/apple` (iOS native id_token + raw nonce), `/me/identities/apple/android` (Android browser flow: `state`, `verifier`), `/me/identities/google` (`state`, `verifier`, `id_token`; nonce = state from `/auth/android/start`). All need the session.
- Linking a subject that belongs to another account: the account with no progress (`lesson_progress`, `lesson_sessions`, `vocabulary_practice_sessions`, `speaking_turns`, `dialog_sessions`) moves all its sign-ins to the other one, whose `users.apple_sub` is renamed `merged:<target>:<old>`, rows kept. Both with progress → 409 with a Swedish `detail`. No unlinking yet.
- `/me` and sign-in responses include `providers` (`apple`, `google`, `dev`).
- Google id_tokens may carry the web client id (Android) or the iOS client id (`JAHA_GOOGLE_IOS_CLIENT_ID` / `GOOGLE_IOS_CLIENT_ID`).

## Android

- `AuthViewModel.linkGoogle` / `startAppleLink`; the Apple return (`jaha-auth://apple`) knows link vs sign-in from a saved flag. `SessionStore.updateUser` refreshes the user after linking.
- Mer: "KOPPLADE KONTON" rows (Apple, Google): `KOPPLAT` or a `KOPPLA` key, plus a result line.

## iOS

- `AccountSignIn.swift`: Google via `WebAuthenticationSession` + PKCE with the iOS OAuth client (no SDK, no secret), `AppleIDAuthorizer` for linking from a plain key.
- Sign-in screen shows "Logga in med Google" once `BackendConfig.googleIOSClientID` is set. Mer gets the same linking rows.
- Needs dima: create the iOS OAuth client (Google Auth Platform → Clients → iOS, bundle `dima.SWE-Dialogs`, team `77FQ75SS6P`), then put its id in `BackendConfig.swift` and `backend/app/config.py`.

## Verify (free)

1. Android on the Xiaomi (signed in with Apple = user 1): Mer → Google → KOPPLA, pick the Gmail. User 22 is empty, so it folds into user 1. Sign out, sign in with Google → same progress.
2. iOS simulator build; after the client id exists: Google sign-in and linking on the iPhone.
