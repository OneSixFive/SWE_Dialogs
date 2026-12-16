package se.jaha.android.ui.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewmodel.compose.viewModel
import se.jaha.android.AppContainer
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.SessionState
import se.jaha.android.ui.onboarding.OnboardingScreen
import se.jaha.android.ui.onboarding.OnboardingViewModel
import se.jaha.android.ui.theme.faceplateBackground

/**
 * No login wall: signed-in accounts (and guests past onboarding) open the tabs;
 * anyone else gets onboarding, which runs on a guest account.
 */
@Composable
fun JahaRoot(container: AppContainer, auth: AuthViewModel) {
    val session by container.sessionStore.state.collectAsStateWithLifecycle()
    val onboardingCompleted by container.sessionStore.onboardingCompleted.collectAsStateWithLifecycle()
    val onboarding: OnboardingViewModel = viewModel(key = "onboarding") {
        OnboardingViewModel(container, createSavedStateHandle())
    }
    Box(Modifier.fillMaxSize().faceplateBackground()) {
        val state = session
        when {
            state == SessionState.Restoring -> Unit
            state is SessionState.SignedIn && (!state.user.isGuest || onboardingCompleted) -> TabShell(container, auth, state)
            else -> {
                LaunchedEffect(Unit) { onboarding.resetIfFinished() }
                OnboardingScreen(onboarding, auth)
            }
        }
    }
}
