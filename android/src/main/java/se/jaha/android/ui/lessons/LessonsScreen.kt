package se.jaha.android.ui.lessons

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.data.LessonLevel
import se.jaha.android.ui.theme.PaperNote
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.Wordmark

/** Placeholder until the lesson path (roadmap step 2): shows that the curriculum loaded. */
@Composable
fun LessonsScreen(container: AppContainer) {
    val state by container.curriculum.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    Column(
        Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Wordmark(34.sp)
        when {
            state.lessons.isNotEmpty() -> {
                val b1 = state.lessons.count { it.level == LessonLevel.B1 }
                val b2 = state.lessons.count { it.level == LessonLevel.B2 }
                BasicText("${state.lessons.size} LEKTIONER", style = RetroFont.label(16.sp, color = Retro.amber))
                BasicText("B1: $b1 · B2: $b2", style = RetroFont.label(12.sp))
            }
            state.isLoading -> BasicText("Hämtar lektioner…", style = RetroFont.label(14.sp, color = Retro.labelOnDarkSoft))
            state.error != null -> {
                PaperNote(state.error.orEmpty())
                RetroKey("Försök igen", onClick = { scope.launch { container.curriculum.refresh() } })
            }
            else -> BasicText("Inga lektioner hittades.", style = RetroFont.label(14.sp, color = Retro.labelOnDarkSoft))
        }
    }
}
