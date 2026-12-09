package se.jaha.android.ui.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import se.jaha.android.AppContainer
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.SessionState
import se.jaha.android.ui.theme.faceplateBackground

@Composable
fun JahaRoot(container: AppContainer, auth: AuthViewModel) {
    val session by container.sessionStore.state.collectAsStateWithLifecycle()
    Box(Modifier.fillMaxSize().faceplateBackground()) {
        when (val state = session) {
            SessionState.Restoring -> Unit
            SessionState.SignedOut -> SignInScreen(auth)
            is SessionState.SignedIn -> TabShell(container, auth, state)
        }
    }
}
