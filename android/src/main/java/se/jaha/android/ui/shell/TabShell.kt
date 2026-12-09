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
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.compose.ui.unit.dp
import se.jaha.android.AppContainer
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.SessionState
import se.jaha.android.ui.lessons.LessonsScreen
import se.jaha.android.ui.more.MoreScreen
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.words.WordsScreen
import se.jaha.android.ui.theme.woodBackground

enum class RetroTab(val route: String, val title: String) {
    Lessons("lessons", "Lektioner"),
    Words("words", "Ord"),
    More("more", "Mer"),
}

/** Signed-in shell: one NavHost, top-level tabs keep their own back stacks. */
@Composable
fun TabShell(container: AppContainer, auth: AuthViewModel, session: SessionState.SignedIn) {
    val nav = rememberNavController()
    val entry by nav.currentBackStackEntryAsState()
    val current = RetroTab.entries.firstOrNull { it.route == entry?.destination?.route } ?: RetroTab.Lessons

    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f).fillMaxWidth().statusBarsPadding()) {
            NavHost(nav, startDestination = RetroTab.Lessons.route) {
                composable(RetroTab.Lessons.route) { LessonsScreen(container) }
                composable(RetroTab.Words.route) { WordsScreen() }
                composable(RetroTab.More.route) { MoreScreen(session.user, onSignOut = auth::signOut) }
            }
        }
        RetroTabBar(current) { tab ->
            nav.navigate(tab.route) {
                popUpTo(nav.graph.findStartDestination().id) { saveState = true }
                launchSingleTop = true
                restoreState = true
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
