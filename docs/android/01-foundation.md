# Step 1: Foundation

Part of the [Android migration roadmap](./ROADMAP.md). Goal: replace the single-Activity View-based sign-in screen with a Compose app skeleton that every later step builds on, without changing what sign-in does today.

Done when: a signed-in learner sees the retro tab shell (`LEKTIONER`, `ORD`, `MER`), the `LEKTIONER` tab shows that the curriculum loaded (lesson count, plain list is fine; the real path is step 2), `MER` shows the account and signs out, a cold start restores the session, and an expired token returns to sign-in.

## Current state (start point)

- `android/` is a single module: `MainActivity.kt` (Views built in code, Google via Credential Manager, Apple via browser + `jaha-auth://apple` deep link), `AuthApi.kt` (`HttpsURLConnection` + `org.json`), `SessionStorage.kt` (session token AES-GCM in SharedPreferences, key in Android Keystore).
- Gradle: AGP 8.13, Kotlin 2.2, compile/target SDK 36, min SDK 28, `BuildConfig.BACKEND_URL` / `GOOGLE_CLIENT_ID` from Gradle properties.
- Backend auth routes used: `/auth/android/start`, `/auth/google`, `/auth/android/apple/exchange`, `/me`.

## Tasks

### 1. Build setup
- Enable Compose: Kotlin Compose compiler plugin, Compose BOM, `material3` (used only for low-level pieces; the look is custom), `activity-compose`, `navigation-compose`, `lifecycle-viewmodel-compose`.
- Networking/serialization: OkHttp (needed later for NDJSON streaming in Speaking) and `kotlinx-serialization-json` with the serialization plugin. Snake_case field names via `@SerialName` or a `JsonNamingStrategy.SnakeCase` Json instance.
- Coroutines are already in via lifecycle; add `kotlinx-coroutines-android` explicitly.
- Pin versions to the latest stable at implementation time; keep them in a `gradle/libs.versions.toml` catalog.
- Keep `jahaBackendUrl` / `jahaGoogleClientId` Gradle properties and their validation.

### 2. Package layout
```
se.jaha.android
  JahaApp.kt            Application, holds AppContainer
  AppContainer.kt       manual DI: Json, OkHttp, BackendClient, SessionStore, CurriculumRepository
  MainActivity.kt       setContent { JahaRoot() }, forwards Apple deep links
  data/                 BackendClient, BackendError, DTOs, SessionStorage, CurriculumRepository
  auth/                 AuthViewModel, Google + Apple flows (moved from MainActivity)
  ui/theme/             RetroColors, RetroType, RetroTheme, shared components
  ui/shell/             JahaRoot (signed-out vs signed-in), tab shell + key bar
  ui/lessons/ ui/words/ ui/more/   tab roots (placeholders until steps 2, 4, 6)
```
No DI framework; one `AppContainer` is enough at this size.

### 3. BackendClient
- One OkHttp client; base URL from `BuildConfig.BACKEND_URL`; `Authorization: Bearer <token>` from `SessionStore` on every authenticated call.
- Suspend helpers: `getJson<T>(path, query)`, `sendJson<T>(method, path, body)`, `getBytes(path)` (audio later), each mapping non-2xx to `BackendError.Api(status, detail)` where `detail` is FastAPI's `{"detail": ...}` string when present (same as iOS `errorMessage(from:)`).
- `BackendError.MissingSession`, `BackendError.Network`, `BackendError.Api`. A 401 on any authenticated call clears the session and sends the app to sign-in (iOS does this in `AppSessionStore.refreshCurrentUser`).
- Timeouts: connect 10 s, read 180 s (iOS uses 180 s request / 300 s resource; lesson generation is slow).
- Port the auth calls from `AuthApi` onto it, then delete `AuthApi.kt`.

### 4. Session and auth
- Keep `SessionStorage` (Keystore-encrypted token) as is.
- `SessionStore` exposes `StateFlow<SessionState>` (`Restoring`, `SignedOut`, `SignedIn(user)`); caches the last `/me` user so a cold start offline still opens the app, like iOS `AppSessionStore.loadCachedUser`.
- Move Google (Credential Manager) and Apple (browser + PKCE verifier + state, restored across process death via `SavedStateHandle`) into `AuthViewModel`. Behaviour and backend calls stay identical.
- Sign-in screen in Compose, retro styled per `docs/design/02-signin-vocabulary.jpg`: wordmark, `LOGGA IN MED GOOGLE`, `LOGGA IN MED APPLE` (shown disabled until Apple is configured server-side), error line.

### 5. Retro theme
- `RetroColors`: port the tokens from `RetroTheme.swift` (`faceplate`, `inset`, `walnut*`, `brass*`, `accent` (rust: the one thing to press), `ochre`, `olive`, `bone`, `graphiteKey`, `paper`, `paperShade`, `ink`, `inkSoft`, `inkAccent`, `pencilRed`, `crt`, `amber`, `labelOnDark*`). Copy the RGB values exactly.
- `RetroType`: iOS uses American Typewriter (Apple-only) for labels and system monospace for reading text. Pick an open-licence typewriter face for labels (e.g. a Google Fonts typewriter family, bundled under `res/font`) and `FontFamily.Monospace` for reading text; reading text must respect the system font scale. Fonts are tokens so the licensed fonts (bead `svenska-x4s`) can drop in later.
- Assets: export the `Assets.xcassets/Retro` images the shell needs now (`Faceplate`, `WoodWalnut`, `BrassPlate`) to `res/drawable-nodpi` (WebP). Others come with the step that uses them. Light from the top-left.
- Components needed now: screen background (faceplate tile), `RetroKey` (keycap button, bone/graphite, rust when primary, pressed state), key label, and the bottom key bar (`RetroTabBar` equivalent, three keys, active one rust).
- Edge-to-edge with system bar insets handled once in the shell. No walnut rim around the screen.

### 6. Navigation shell
- `JahaRoot` switches on `SessionState`: splash while restoring, sign-in, or the tab shell.
- Tab shell: a `NavHost` per tab or one `NavHost` with three top-level destinations and saved back stacks; custom key bar instead of Material `NavigationBar`. Lesson detail and Speaking will be pushed destinations later.

### 7. Curriculum
- `CurriculumRepository`: `GET /curriculum` with `If-None-Match`; 304 keeps the cache; 200 replaces it. Cache the body in `filesDir/curriculum.json` and the ETag next to it. Load the cache at start, refresh when a user signs in.
- Validate like iOS `CurriculumStore.decodeResource`: `lesson_count == lessons.size`, no duplicate ids. Sort by level (B1 before B2), stage, week, day; compute per-level lesson and week numbers (restart at 1 for each level).
- DTO: decode `id` and `course_position` (`stage`, `week`, `day`) now; the level is derived from the id prefix (`b1_…` / `b2_…`), as iOS `LessonLevel.fromLessonID` does; keep the full payload object (`JsonObject`) since `/lessons/message` sends it back verbatim in step 3.
- `LEKTIONER` placeholder shows "Hämtar lektioner…" while loading with no cache, an error line if the first fetch fails, else the lesson count.

### 8. Mer (minimal)
- Account plate (email or "Inloggad") and `LOGGA UT` (clears Credential Manager state and the session, as today). Full `Mer` is step 6.

### 9. Debug test sign-in (emulator testing without a person)
- Backend `POST /auth/dev {"secret": "..."}` (`backend/app/android_auth.py`). Enabled only while `dev_login.sha256` (SHA-256 hex of the secret) exists beside the SQLite file on the VM (`backend/data/`); otherwise 404. Wrong secret: 401. Always signs in the one dedicated account with subject `dev:android-test`, never a real learner. Delete the file to turn it off.
- The plaintext secret lives only in the developer Mac's `~/.gradle/gradle.properties` as `jahaDevLoginSecret`. Only the `debug` build type gets it (`BuildConfig.DEV_LOGIN_SECRET`); `release` compiles it to `""`, and the sign-in screen shows `TESTINLOGGNING (DEBUG)` only when `BuildConfig.DEBUG` and the secret is set.
- Use it for every emulator check in later steps.

### 10. Docs
- Update `android/README.md` (build, structure) and the roadmap status line.

## Verification
- `./gradlew assembleDebug` succeeds.
- On the Pixel 8 emulator: Google sign-in, cold-start restore, sign-out; airplane mode cold start still opens with cached user and curriculum; revoked/expired token returns to sign-in.
- `LEKTIONER` shows 224 lessons; a second launch gets a 304 for `/curriculum` (check backend log or OkHttp logging in debug).

## Out of scope
Lesson path UI (step 2), anything that plays audio, Speaking, vocabulary practice, Apple portal setup, release signing.
