package se.jaha.android.auth

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.credentials.ClearCredentialStateRequest
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.BuildConfig
import se.jaha.android.data.AuthExchangeRequest
import se.jaha.android.data.AuthResponse
import se.jaha.android.data.AuthStartRequest
import se.jaha.android.data.AuthStartResponse
import se.jaha.android.data.BackendError
import se.jaha.android.data.DevLoginRequest
import se.jaha.android.data.GoogleExchangeRequest
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Google (Credential Manager) and Apple (system browser, `jaha-auth://apple`
 * return) sign-in, plus the debug-only test sign-in. The Apple state and PKCE
 * verifier survive process death through [SavedStateHandle].
 */
class AuthViewModel(
    private val container: AppContainer,
    private val saved: SavedStateHandle,
) : ViewModel() {
    var busy by mutableStateOf(false)
        private set
    var message by mutableStateOf<String?>(null)
        private set

    val googleAvailable = BuildConfig.GOOGLE_CLIENT_ID.isNotEmpty()

    /** Only debug builds with `jahaDevLoginSecret` set have a secret; release builds compile it to "". */
    val devLoginAvailable = BuildConfig.DEBUG && BuildConfig.DEV_LOGIN_SECRET.isNotEmpty()

    private val backend get() = container.backend

    fun signInWithGoogle(activity: Activity) = launchAuth {
        val verifier = newVerifier()
        val state = start("google", verifier).state
        val option = GetSignInWithGoogleOption.Builder(BuildConfig.GOOGLE_CLIENT_ID).setNonce(state).build()
        val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
        val credential = CredentialManager.create(activity).getCredential(activity, request).credential
        check(credential is CustomCredential && credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL)
        val idToken = GoogleIdTokenCredential.createFrom(credential.data).idToken
        finish(backend.post<GoogleExchangeRequest, AuthResponse>("/auth/google", GoogleExchangeRequest(state, verifier, idToken), auth = false))
    }

    fun startAppleSignIn(activity: Activity) = launchAuth {
        val verifier = newVerifier()
        val response = start("apple", verifier)
        val url = Uri.parse(requireNotNull(response.authorizationUrl))
        check(url.scheme == "https" && url.host == "appleid.apple.com" && url.path == "/auth/authorize")
        saved[APPLE_STATE] = response.state
        saved[APPLE_VERIFIER] = verifier
        activity.startActivity(Intent(Intent.ACTION_VIEW, url))
    }

    /** Handles the `jaha-auth://apple?state=…` return. Returns false when the intent is not ours. */
    fun finishAppleSignIn(intent: Intent?): Boolean {
        val url = intent?.data ?: return false
        if (intent.action != Intent.ACTION_VIEW || url.scheme != "jaha-auth" || url.host != "apple") return false
        val state = saved.get<String>(APPLE_STATE) ?: return false
        val verifier = saved.get<String>(APPLE_VERIFIER) ?: return false
        if (url.getQueryParameter("state") != state || busy) return false
        launchAuth {
            finish(backend.post<AuthExchangeRequest, AuthResponse>("/auth/android/apple/exchange", AuthExchangeRequest(state, verifier), auth = false))
            saved.remove<String>(APPLE_STATE)
            saved.remove<String>(APPLE_VERIFIER)
        }
        return true
    }

    fun devSignIn() {
        if (!devLoginAvailable) return
        launchAuth {
            finish(backend.post<DevLoginRequest, AuthResponse>("/auth/dev", DevLoginRequest(BuildConfig.DEV_LOGIN_SECRET), auth = false))
        }
    }

    fun signOut(activity: Activity) {
        container.sessionStore.signOut()
        viewModelScope.launch {
            runCatching { CredentialManager.create(activity).clearCredentialState(ClearCredentialStateRequest()) }
        }
    }

    private suspend fun start(provider: String, verifier: String): AuthStartResponse {
        val hash = MessageDigest.getInstance("SHA-256")
            .digest(verifier.toByteArray(Charsets.US_ASCII))
            .joinToString("") { "%02x".format(it) }
        return backend.post<AuthStartRequest, AuthStartResponse>("/auth/android/start", AuthStartRequest(provider, hash), auth = false)
    }

    private fun finish(response: AuthResponse) {
        container.sessionStore.signIn(response)
    }

    private fun newVerifier(): String {
        val bytes = ByteArray(32).also(SecureRandom()::nextBytes)
        return Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)
    }

    private fun launchAuth(action: suspend () -> Unit) {
        if (busy) return
        busy = true
        message = null
        viewModelScope.launch {
            try {
                action()
            } catch (error: CancellationException) {
                throw error
            } catch (_: GetCredentialCancellationException) {
                message = null
            } catch (error: BackendError.Api) {
                message = when (error.status) {
                    404, 503 -> "Inloggningen är inte tillgänglig just nu."
                    401 -> "Inloggningen kunde inte verifieras. Försök igen."
                    else -> "Inloggningen misslyckades. Försök igen."
                }
            } catch (_: Exception) {
                message = "Inloggningen misslyckades. Försök igen."
            } finally {
                busy = false
            }
        }
    }

    private companion object {
        const val APPLE_STATE = "appleState"
        const val APPLE_VERIFIER = "appleVerifier"
    }
}
