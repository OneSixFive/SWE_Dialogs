package se.jaha.android.data

import se.jaha.android.ui.onboarding.Walkthrough
import android.content.Context
import android.util.Base64
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import java.security.SecureRandom

sealed interface SessionState {
    data object Restoring : SessionState
    data object SignedOut : SessionState
    data class SignedIn(val user: UserSummary) : SessionState
}

/**
 * Owns the session token (Keystore-encrypted in [SessionStorage]) and the
 * last known user, cached so a cold start without network still opens the app.
 *
 * A new learner starts as a guest (no sign-in): a random device secret, kept
 * beside the token, is traded for a session at `POST /auth/guest`, again
 * whenever that session expires. Signing in from Mer links Apple/Google to it.
 */
class SessionStore(
    context: Context,
    private val storage: SessionStorage,
    private val json: Json,
) {
    private val preferences = context.getSharedPreferences("session_user", Context.MODE_PRIVATE)

    init {
        Walkthrough.init(context)
    }
    private val _state = MutableStateFlow<SessionState>(SessionState.Restoring)
    val state: StateFlow<SessionState> = _state.asStateFlow()

    /** Set once a learner leaves onboarding; until then a guest sees onboarding, not the tabs. */
    private val _onboardingCompleted = MutableStateFlow(preferences.getBoolean(ONBOARDING_KEY, false))
    val onboardingCompleted: StateFlow<Boolean> = _onboardingCompleted.asStateFlow()

    private val guestMutex = Mutex()

    @Volatile
    private var token: String? = storage.load()

    fun token(): String? = token

    fun isGuest(): Boolean = (state.value as? SessionState.SignedIn)?.user?.isGuest == true

    suspend fun restore(backend: BackendClient) {
        val cached = cachedUser()
        if (storage.loadGuestSecret() != null && (cached == null || cached.isGuest)) {
            cached?.let { _state.value = SessionState.SignedIn(it) }
            try {
                authenticateGuest(backend)
            } catch (_: BackendError) {
                if (_state.value == SessionState.Restoring) _state.value = SessionState.SignedOut
            }
            return
        }
        if (token == null) {
            _state.value = SessionState.SignedOut
            return
        }
        cached?.let { _state.value = SessionState.SignedIn(it) }
        try {
            val user: UserSummary = backend.get("/me")
            cacheUser(user)
            if (token != null) _state.value = SessionState.SignedIn(user)
        } catch (error: BackendError) {
            // 401 already signed out through BackendClient; offline keeps the cached user.
            if (_state.value == SessionState.Restoring) {
                _state.value = if (token == null) SessionState.SignedOut else SessionState.SignedIn(UserSummary(id = -1))
            }
        }
    }

    /** Signs in as this device's guest, creating the guest account on first use. */
    suspend fun authenticateGuest(backend: BackendClient) = guestMutex.withLock {
        val secret = storage.loadGuestSecret() ?: newGuestSecret().also(storage::saveGuestSecret)
        val response: AuthResponse = backend.post("/auth/guest", GuestAuthRequest(secret), auth = false)
        saveSession(response.sessionToken, response.user)
    }

    /** A real sign-in (Apple, Google, test): replaces any guest on this device; its progress stays on the server. */
    fun signIn(response: AuthResponse) {
        storage.clearGuestSecret()
        saveSession(response.sessionToken, response.user)
    }

    /** A guest signed in from Mer: keep the real sign-in's session, the device secret is no longer needed. */
    fun replaceGuestSession(sessionToken: String, user: UserSummary) {
        storage.clearGuestSecret()
        saveSession(sessionToken, user)
    }

    /** Replaces the signed-in user, e.g. after linking another sign-in method. */
    fun updateUser(user: UserSummary) {
        if (token == null) return
        cacheUser(user)
        _state.value = SessionState.SignedIn(user)
    }

    fun completeOnboarding() {
        Walkthrough.start()
        preferences.edit().putBoolean(ONBOARDING_KEY, true).apply()
        _onboardingCompleted.value = true
    }

    fun signOut() {
        storage.clear()
        storage.clearGuestSecret()
        token = null
        // The next start on this device begins with onboarding again.
        preferences.edit().remove(USER_KEY).remove(ONBOARDING_KEY).apply()
        Walkthrough.reset()
        _onboardingCompleted.value = false
        _state.value = SessionState.SignedOut
    }

    private fun saveSession(sessionToken: String, user: UserSummary) {
        storage.save(sessionToken)
        token = sessionToken
        cacheUser(user)
        _state.value = SessionState.SignedIn(user)
    }

    private fun newGuestSecret(): String {
        val bytes = ByteArray(32).also(SecureRandom()::nextBytes)
        return Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)
    }

    private fun cachedUser(): UserSummary? = preferences.getString(USER_KEY, null)?.let {
        runCatching { json.decodeFromString(UserSummary.serializer(), it) }.getOrNull()
    }

    private fun cacheUser(user: UserSummary) {
        preferences.edit().putString(USER_KEY, json.encodeToString(UserSummary.serializer(), user)).apply()
    }

    private companion object {
        const val USER_KEY = "user"
        const val ONBOARDING_KEY = "onboarding_completed"
    }
}
