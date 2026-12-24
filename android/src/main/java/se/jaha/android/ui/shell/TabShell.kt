package se.jaha.android.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.navigation
import androidx.navigation.NavDestination.Companion.hierarchy
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.compose.ui.unit.dp
import se.jaha.android.AppContainer
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.SessionState
import se.jaha.android.ui.lesson.LessonRoute
import se.jaha.android.ui.lessons.LessonsScreen
import se.jaha.android.ui.more.MoreScreen
import se.jaha.android.ui.onboarding.OnboardingScreen
import se.jaha.android.ui.onboarding.OnboardingViewModel
import se.jaha.android.ui.onboarding.Walkthrough
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.speaking.SpeakingScreen
import se.jaha.android.ui.words.PracticeScreen
import se.jaha.android.ui.words.WordsScreen
import se.jaha.android.ui.theme.woodBackground

enum class RetroTab(val route: String, val rootRoute: String, val title: String) {
    Lessons("lessons", "lessons/path", "Lektioner"),
    Words("words", "words/root", "Ord"),
    More("more", "more/root", "Mer"),
}

private const val LESSON_ROUTE = "lesson/{id}"

/** Signed-in shell: one NavHost, each tab a nested graph that keeps its own back stack. */
@Composable
fun TabShell(container: AppContainer, auth: AuthViewModel, session: SessionState.SignedIn) {
    val nav = rememberNavController()
    val entry by nav.currentBackStackEntryAsState()
    val destination = entry?.destination
    val current = RetroTab.entries.firstOrNull { tab -> destination?.hierarchy?.any { it.route == tab.route } == true }
        ?: RetroTab.Lessons
    val onTabRoot = destination == null || RetroTab.entries.any { it.rootRoute == destination.route }

    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f).fillMaxWidth().statusBarsPadding()) {
            NavHost(nav, startDestination = RetroTab.Lessons.route) {
                navigation(startDestination = RetroTab.Lessons.rootRoute, route = RetroTab.Lessons.route) {
                    composable(RetroTab.Lessons.rootRoute) {
                        LessonsScreen(container, onOpenLesson = { id -> nav.navigate("lesson/$id") })
                    }
                    composable(LESSON_ROUTE) { backStack ->
                        LessonRoute(
                            container,
                            lessonId = backStack.arguments?.getString("id").orEmpty(),
                            onBack = { nav.popBackStack() },
                            onSpeak = { nav.navigate("lesson/${backStack.arguments?.getString("id").orEmpty()}/speaking") },
                        )
                    }
                    composable("lesson/{id}/speaking") { backStack ->
                        SpeakingScreen(
                            container,
                            lessonId = backStack.arguments?.getString("id").orEmpty(),
                            onClose = { nav.popBackStack() },
                        )
                    }
                }
                navigation(startDestination = RetroTab.Words.rootRoute, route = RetroTab.Words.route) {
                    composable(RetroTab.Words.rootRoute) {
                        WordsScreen(container, onOpenPractice = { id -> nav.navigate("words/practice/$id") })
                    }
                    composable("words/practice/{id}") { backStack ->
                        PracticeScreen(
                            container,
                            practiceId = backStack.arguments?.getString("id").orEmpty(),
                            onBack = { nav.popBackStack() },
                        )
                    }
                }
                navigation(startDestination = RetroTab.More.rootRoute, route = RetroTab.More.route) {
                    composable(RetroTab.More.rootRoute) {
                        MoreScreen(
                            session.user,
                            auth,
                            onReplayIntroduction = {
                                // Back to a fresh path: it scrolls to the next lesson and shows "Din väg".
                                Walkthrough.replay()
                                nav.navigate(RetroTab.Lessons.route) {
                                    popUpTo(nav.graph.findStartDestination().id) { saveState = false }
                                    launchSingleTop = true
                                    restoreState = false
                                }
                            },
                            onRetakePlacement = {
                                nav.navigate("more/placement") { launchSingleTop = true }
                            },
                            onResetCompleted = {
                                container.progress.resetCompleted()
                            },
                        )
                    }
                    composable("more/placement") {
                        val placement: OnboardingViewModel = viewModel {
                            OnboardingViewModel(container, createSavedStateHandle(), recommendationOnly = true)
                        }
                        OnboardingScreen(placement, auth, onClose = { nav.popBackStack() })
                    }
                }
            }
        }
        // Like iOS `retroTabBar()`: only root screens show the key bar.
        if (onTabRoot) {
            RetroTabBar(current) { tab ->
                nav.navigate(tab.route) {
                    popUpTo(nav.graph.findStartDestination().id) { saveState = true }
                    launchSingleTop = true
                    restoreState = true
                }
            }
        }
    }
}

/** Physical push-key tab bar on the walnut ledge, active key in rust. */
@Composable
private fun RetroTabBar(selected: RetroTab, onSelect: (RetroTab) -> Unit) {
    Column(Modifier.fillMaxWidth().woodBackground(shade = 0.15f)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.6f)))
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.10f)))
        Row(
            Modifier.fillMaxWidth().navigationBarsPadding().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RetroTab.entries.forEach { tab ->
                RetroKey(
                    tab.title,
                    onClick = { onSelect(tab) },
                    modifier = Modifier.weight(1f),
                    tint = if (tab == selected) RetroKeyTint.Accent else RetroKeyTint.Graphite,
                    latched = tab == selected,
                )
            }
        }
    }
}
