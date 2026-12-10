package se.jaha.android.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.Json

sealed interface SessionState {
    data object Restoring : SessionState
    data object SignedOut : SessionState
    data class SignedIn(val user: UserSummary) : SessionState
}

/**
 * Owns the session token (Keystore-encrypted in [SessionStorage]) and the
 * last known user, cached so a cold start without network still opens the app.
 */
class SessionStore(
    context: Context,
    private val storage: SessionStorage,
    private val json: Json,
) {
    private val preferences = context.getSharedPreferences("session_user", Context.MODE_PRIVATE)
    private val _state = MutableStateFlow<SessionState>(SessionState.Restoring)
    val state: StateFlow<SessionState> = _state.asStateFlow()

    @Volatile
    private var token: String? = storage.load()

    fun token(): String? = token

    suspend fun restore(backend: BackendClient) {
        if (token == null) {
            _state.value = SessionState.SignedOut
            return
        }
        cachedUser()?.let { _state.value = SessionState.SignedIn(it) }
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

    fun signIn(response: AuthResponse) {
        storage.save(response.sessionToken)
        token = response.sessionToken
        cacheUser(response.user)
        _state.value = SessionState.SignedIn(response.user)
    }

    /** Replaces the signed-in user, e.g. after linking another sign-in method. */
    fun updateUser(user: UserSummary) {
        if (token == null) return
        cacheUser(user)
        _state.value = SessionState.SignedIn(user)
    }

    fun signOut() {
        storage.clear()
        token = null
        preferences.edit().remove(USER_KEY).apply()
        _state.value = SessionState.SignedOut
    }

    private fun cachedUser(): UserSummary? = preferences.getString(USER_KEY, null)?.let {
        runCatching { json.decodeFromString(UserSummary.serializer(), it) }.getOrNull()
    }

    private fun cacheUser(user: UserSummary) {
        preferences.edit().putString(USER_KEY, json.encodeToString(UserSummary.serializer(), user)).apply()
    }

    private companion object {
        const val USER_KEY = "user"
    }
}
