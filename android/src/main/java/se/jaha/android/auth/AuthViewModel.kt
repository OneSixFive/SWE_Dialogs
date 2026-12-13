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
import se.jaha.android.data.LinkResponse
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

    /** Result line for linking in Mer ("Google är kopplat." or an error). */
    var linkMessage by mutableStateOf<String?>(null)
        private set

    val googleAvailable = BuildConfig.GOOGLE_CLIENT_ID.isNotEmpty()

    /** Only debug builds with `jahaDevLoginSecret` set have a secret; release builds compile it to "". */
    val devLoginAvailable = BuildConfig.DEBUG && BuildConfig.DEV_LOGIN_SECRET.isNotEmpty()

    private val backend get() = container.backend

    fun signInWithGoogle(activity: Activity) = launchAuth {
        finish(backend.post<GoogleExchangeRequest, AuthResponse>("/auth/google", googleProof(activity), auth = false))
    }

    fun startAppleSignIn(activity: Activity) = launchAuth { openApple(activity, link = false) }

    /** Mer: attach a Google sign-in to the signed-in account. */
    fun linkGoogle(activity: Activity) = launchAuth(linking = true) {
        linked(backend.post<GoogleExchangeRequest, LinkResponse>("/me/identities/google", googleProof(activity)), "Google")
    }

    /** Mer: attach an Apple sign-in; finishes in [finishAppleSignIn] on the browser's return. */
    fun startAppleLink(activity: Activity) = launchAuth(linking = true) { openApple(activity, link = true) }

    private suspend fun googleProof(activity: Activity): GoogleExchangeRequest {
        val verifier = newVerifier()
        val state = start("google", verifier).state
        val option = GetSignInWithGoogleOption.Builder(BuildConfig.GOOGLE_CLIENT_ID).setNonce(state).build()
        val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
        val credential = CredentialManager.create(activity).getCredential(activity, request).credential
        check(credential is CustomCredential && credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL)
        return GoogleExchangeRequest(state, verifier, GoogleIdTokenCredential.createFrom(credential.data).idToken)
    }

    private suspend fun openApple(activity: Activity, link: Boolean) {
        val verifier = newVerifier()
        val response = start("apple", verifier)
        val url = Uri.parse(requireNotNull(response.authorizationUrl))
        check(url.scheme == "https" && url.host == "appleid.apple.com" && url.path == "/auth/authorize")
        saved[APPLE_STATE] = response.state
        saved[APPLE_VERIFIER] = verifier
        saved[APPLE_LINK] = link
        activity.startActivity(Intent(Intent.ACTION_VIEW, url))
    }

    private fun linked(response: LinkResponse, provider: String) {
        val wasGuest = container.sessionStore.isGuest()
        val token = response.sessionToken
        if (token != null) {
            container.sessionStore.replaceGuestSession(token, response.user)
        } else {
            container.sessionStore.updateUser(response.user)
        }
        linkMessage = when {
            response.outcome == "switched" -> "Du är inloggad på ditt befintliga konto."
            response.outcome == "already_linked" -> "$provider var redan kopplat."
            wasGuest -> "Du är inloggad med $provider."
            else -> "$provider är kopplat."
        }
    }

    /** Handles the `jaha-auth://apple?state=…` return. Returns false when the intent is not ours. */
    fun finishAppleSignIn(intent: Intent?): Boolean {
        val url = intent?.data ?: return false
        if (intent.action != Intent.ACTION_VIEW || url.scheme != "jaha-auth" || url.host != "apple") return false
        val state = saved.get<String>(APPLE_STATE) ?: return false
        val verifier = saved.get<String>(APPLE_VERIFIER) ?: return false
        if (url.getQueryParameter("state") != state || busy) return false
        val link = saved.get<Boolean>(APPLE_LINK) == true
        launchAuth(linking = link) {
            val proof = AuthExchangeRequest(state, verifier)
            saved.remove<String>(APPLE_STATE)
            saved.remove<String>(APPLE_VERIFIER)
            saved.remove<Boolean>(APPLE_LINK)
            if (link) {
                linked(backend.post<AuthExchangeRequest, LinkResponse>("/me/identities/apple/android", proof), "Apple")
            } else {
                finish(backend.post<AuthExchangeRequest, AuthResponse>("/auth/android/apple/exchange", proof, auth = false))
            }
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
        linkMessage = null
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

    private fun launchAuth(linking: Boolean = false, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        if (linking) linkMessage = null else message = null
        viewModelScope.launch {
            val failure = try {
                action()
                null
            } catch (error: CancellationException) {
                throw error
            } catch (_: GetCredentialCancellationException) {
                null
            } catch (error: BackendError.Api) {
                when (error.status) {
                    409 -> error.detail
                    404, 503 -> if (linking) "Kopplingen är inte tillgänglig just nu." else "Inloggningen är inte tillgänglig just nu."
                    401 -> if (linking) "Kopplingen kunde inte verifieras. Försök igen." else "Inloggningen kunde inte verifieras. Försök igen."
                    else -> if (linking) "Kopplingen misslyckades. Försök igen." else "Inloggningen misslyckades. Försök igen."
                }
            } catch (_: Exception) {
                if (linking) "Kopplingen misslyckades. Försök igen." else "Inloggningen misslyckades. Försök igen."
            } finally {
                busy = false
            }
            if (failure != null) {
                if (linking) linkMessage = failure else message = failure
            }
        }
    }

    private companion object {
        const val APPLE_STATE = "appleState"
        const val APPLE_VERIFIER = "appleVerifier"
        const val APPLE_LINK = "appleLink"
    }
}
