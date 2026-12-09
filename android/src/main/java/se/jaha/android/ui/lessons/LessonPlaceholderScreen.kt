package se.jaha.android.ui.lessons

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import se.jaha.android.AppContainer
import se.jaha.android.ui.theme.LevelTag
import se.jaha.android.ui.theme.PaperNote
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint

/** Stand-in for the lesson screen until roadmap step 3. */
@Composable
fun LessonPlaceholderScreen(container: AppContainer, lessonId: String, onBack: () -> Unit) {
    val curriculum by container.curriculum.state.collectAsStateWithLifecycle()
    val lesson = curriculum.lessons.firstOrNull { it.id == lessonId }
    BackHandler(onBack = onBack)
    Column(
        Modifier.fillMaxSize().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            RetroKey("Tillbaka", onClick = onBack, modifier = Modifier.width(120.dp), tint = RetroKeyTint.Graphite, height = 42.dp, titleSize = 11.sp)
            if (lesson != null) {
                LevelTag(lesson.level.tag, size = 12.sp)
                BasicText("LEKTION ${lesson.number}", style = RetroFont.label(16.sp, color = Retro.labelOnDark))
            }
        }
        PaperNote(if (lesson == null) "Lektionen hittades inte." else "Lektionen kommer i nästa steg.")
    }
}
