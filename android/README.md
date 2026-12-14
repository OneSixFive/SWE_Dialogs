# Jaha Android

Kotlin + Jetpack Compose port of the iOS app. Plan and status: [docs/android/ROADMAP.md](../docs/android/ROADMAP.md). Testers, adding a friend and shipping a build: [Google Play Internal Testing](../docs/RUNBOOK.md#google-play-internal-testing).

Current state: Compose shell with the retro key bar (`LEKTIONER`, `ORD`, `MER`), Google/Apple sign-in, session restore, curriculum fetched from `GET /curriculum` and cached, minimal `MER` with sign-out.

```sh
cd android
export JAVA_HOME="$(/usr/libexec/java_home -v 21)"
export ANDROID_HOME="$HOME/Library/Android/sdk"
./gradlew signingReport
./gradlew assembleDebug
"$ANDROID_HOME/platform-tools/adb" install -r build/outputs/apk/debug/Jaha-debug.apk
```

## Layout

- `JahaApp` / `AppContainer`: process-wide objects (OkHttp, `BackendClient`, `SessionStore`, `CurriculumRepository`).
- `data/`: backend client and DTOs, Keystore-encrypted session token, curriculum cache.
- `auth/`: `AuthViewModel` (Google, Apple, debug test sign-in).
- `ui/theme/`: retro colour and font tokens, faceplate/wood textures, `RetroKey`.
- `ui/shell/`: root (sign-in vs tabs), sign-in screen, tab shell. `ui/lessons`, `ui/words`, `ui/more`: tab roots.

## Debug test sign-in

For emulator runs without a Google account: put `jahaDevLoginSecret=<32+ chars of [A-Za-z0-9_-]>` in `~/.gradle/gradle.properties` (never in the repo), and write its SHA-256 hex to `backend/data/dev_login.sha256` on the VM. Debug builds then show `TESTINLOGGNING (DEBUG)`, which signs in the dedicated `dev:android-test` account. Release builds never contain the secret or the button. Delete the VM file to turn it off.

## Sign-in configuration

`jahaBackendUrl` defaults to the shared HTTPS backend. The Android app and
backend default to Jaha's public Web OAuth client ID. For a different Google
Cloud project, set `jahaGoogleClientId` when building the app and set the
matching `GOOGLE_CLIENT_ID` in the backend.
In Google Auth Platform, register an Android OAuth client for `se.jaha.android`
with the debug SHA-1 from `signingReport`. Register the release signing SHA-1
when distributing a release build.

For Apple, associate a Services ID with the primary iOS App ID
`dima.SWE-Dialogs` and register an HTTPS return URL ending in
`/auth/android/apple/callback`. Set `APPLE_SERVICES_ID` and
`APPLE_ANDROID_REDIRECT_URI` in the backend. The Android app opens the system
browser for Apple sign-in. The browser returns the learner to Jaha after the
server verifies the Apple identity token. A one-time exchange tied to that app
instance issues the usual app session token.

Verify continuity using an existing iPhone Apple account and compare the
account ID returned by `/me` on both devices. Google accounts use their
Google subject as a separate identity. The backend ignores email when
choosing the account.
