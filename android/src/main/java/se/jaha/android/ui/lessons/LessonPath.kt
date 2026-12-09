package se.jaha.android.ui.lessons

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import se.jaha.android.data.CurriculumLesson
import se.jaha.android.data.LessonLevel
import se.jaha.android.data.LessonProgress

/** One week as a row of the step sequencer. Ids match iOS, so fold keys do too. */
data class PathWeek(
    val level: LessonLevel,
    val stage: Int,
    val week: Int,
    val number: Int,
    val lessons: List<CurriculumLesson>,
) {
    val id = "${level.tag}-stage-$stage-week-$week"
}

data class PathLevelGroup(val level: LessonLevel, val weeks: List<PathWeek>) {
    val id = "level-${level.tag}"
    val lessons get() = weeks.flatMap { it.lessons }
}

fun buildPath(lessons: List<CurriculumLesson>): List<PathLevelGroup> {
    val weeks = mutableListOf<PathWeek>()
    for (lesson in lessons) {
        val last = weeks.lastOrNull()
        if (last != null && last.level == lesson.level && last.stage == lesson.stage && last.week == lesson.week) {
            weeks[weeks.lastIndex] = last.copy(lessons = last.lessons + lesson)
        } else {
            weeks += PathWeek(lesson.level, lesson.stage, lesson.week, lesson.weekNumber, listOf(lesson))
        }
    }
    val groups = mutableListOf<PathLevelGroup>()
    for (week in weeks) {
        val last = groups.lastOrNull()
        if (last != null && last.level == week.level) {
            groups[groups.lastIndex] = last.copy(weeks = last.weeks + week)
        } else {
            groups += PathLevelGroup(week.level, listOf(week))
        }
    }
    return groups
}

/** The first lesson not completed, else the first lesson (iOS `activeLesson`). */
fun activeLesson(lessons: List<CurriculumLesson>, progress: Map<String, LessonProgress>): CurriculumLesson? =
    lessons.firstOrNull { progress[it.id]?.isCompleted != true } ?: lessons.firstOrNull()

/**
 * Fold overrides as "id=1;id=0" (folded / open), stored like iOS
 * `@AppStorage("lessons_path_fold_overrides")`. Only overrides that differ from
 * the default are kept.
 */
class FoldStore(context: Context) {
    private val preferences = context.getSharedPreferences("lessons_path", Context.MODE_PRIVATE)
    var overrides by mutableStateOf(parse(preferences.getString(KEY, "") ?: ""))
        private set

    fun set(id: String, folded: Boolean?) {
        val next = overrides.toMutableMap()
        if (folded == null) next.remove(id) else next[id] = folded
        overrides = next
        preferences.edit().putString(KEY, next.toSortedMap().entries.joinToString(";") { "${it.key}=${if (it.value) 1 else 0}" }).apply()
    }

    private companion object {
        const val KEY = "lessons_path_fold_overrides"

        fun parse(raw: String): Map<String, Boolean> = raw.split(";").mapNotNull { entry ->
            val parts = entry.split("=", limit = 2)
            if (parts.size == 2) parts[0] to (parts[1] == "1") else null
        }.toMap()
    }
}
