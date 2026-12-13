package se.jaha.android

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import se.jaha.android.data.BackendClient
import se.jaha.android.data.CurriculumRepository
import se.jaha.android.data.LessonProgressRepository
import se.jaha.android.data.LessonRepository
import se.jaha.android.data.SessionState
import se.jaha.android.data.SessionStorage
import se.jaha.android.data.SessionStore
import se.jaha.android.data.VocabularyRepository
import java.util.concurrent.TimeUnit

/** Manual dependency container: one instance per process, owned by [JahaApp]. */
class AppContainer(context: Context) {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    private val http = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(180, TimeUnit.SECONDS)
        .writeTimeout(60, TimeUnit.SECONDS)
        .callTimeout(300, TimeUnit.SECONDS)
        .followRedirects(false)
        .build()

    val sessionStore = SessionStore(context, SessionStorage(context), json)

    val backend = BackendClient(
        baseUrl = BuildConfig.BACKEND_URL,
        http = http,
        json = json,
        tokenProvider = sessionStore::token,
        // A guest's expired session is renewed with its device secret instead of signing out.
        onUnauthorized = {
            if (sessionStore.isGuest()) {
                renewGuestSession()
            } else {
                sessionStore.signOut()
            }
        },
    )

    val curriculum = CurriculumRepository(context.filesDir, backend)

    val progress = LessonProgressRepository(backend)

    val lessons = LessonRepository(backend, java.io.File(context.cacheDir, "lesson_audio"))

    val vocabulary = VocabularyRepository(backend)

    private fun renewGuestSession() {
        appScope.launch { runCatching { sessionStore.authenticateGuest(backend) } }
    }

    init {
        appScope.launch { curriculum.loadCache() }
        appScope.launch { sessionStore.restore(backend) }
        // Refresh the curriculum once per signed-in user per process.
        appScope.launch {
            var refreshedFor: Int? = null
            sessionStore.state.collect { state ->
                if (state is SessionState.SignedIn && state.user.id != refreshedFor) {
                    refreshedFor = state.user.id
                    launch { curriculum.refresh() }
                    launch { runCatching { progress.refresh() } }
                    launch { runCatching { vocabulary.refresh() } }
                } else if (state == SessionState.SignedOut) {
                    refreshedFor = null
                    progress.clear()
                    vocabulary.clear()
                }
            }
        }
    }
}
