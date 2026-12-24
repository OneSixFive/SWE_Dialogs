package se.jaha.android.ui.lessons

import se.jaha.android.ui.onboarding.presentPending
import se.jaha.android.ui.onboarding.coachAnchor
import se.jaha.android.ui.onboarding.CoachAnchor
import se.jaha.android.ui.onboarding.CoachMarkHost
import se.jaha.android.ui.onboarding.CoachMark
import se.jaha.android.ui.onboarding.Walkthrough
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicText
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.data.CurriculumLesson
import se.jaha.android.data.LessonProgress
import se.jaha.android.ui.theme.AmberReadout
import se.jaha.android.ui.theme.ArrowGlyph
import se.jaha.android.ui.theme.CounterWheels
import se.jaha.android.ui.theme.EngravedRule
import se.jaha.android.ui.theme.Lamp
import se.jaha.android.ui.theme.LampState
import se.jaha.android.ui.theme.LevelTag
import se.jaha.android.ui.theme.PaperNote
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.SpeakingMark
import se.jaha.android.ui.theme.ToggleLever
import se.jaha.android.ui.theme.Wordmark
import se.jaha.android.ui.theme.digitsStyle
import se.jaha.android.ui.theme.faceplateBackground
import se.jaha.android.ui.theme.retroPocket
import se.jaha.android.ui.theme.retroRecess

private sealed interface PathItem {
    val key: String
    data class Level(val group: PathLevelGroup) : PathItem { override val key = group.id }
    data class Week(val week: PathWeek) : PathItem { override val key = week.id }
}

/** The lesson path: a step sequencer, one row of seven keys per week (iOS `LessonsHomeView`). */
@Composable
fun LessonsScreen(container: AppContainer, onOpenLesson: (String) -> Unit) {
    val curriculum by container.curriculum.state.collectAsStateWithLifecycle()
    val progress by container.progress.progress.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val folds = remember { FoldStore(context.applicationContext) }
    val listState = rememberLazyListState()
    val haptics = LocalHapticFeedback.current

    LifecycleResumeEffect(Unit) {
        scope.launch { runCatching { container.progress.refresh() } }
        container.appScope.launch { container.readyLessons.refresh() }
        onPauseOrDispose { }
    }

    val groups = remember(curriculum.lessons) { buildPath(curriculum.lessons) }
    val active = activeLesson(curriculum.lessons, progress)
    fun done(id: String) = progress[id]?.isCompleted == true

    fun defaultFolded(group: PathLevelGroup) = active != null && group.level != active.level
    fun defaultFolded(week: PathWeek) =
        if (active != null && week.lessons.any { it.id == active.id }) false else week.lessons.all { done(it.id) }
    fun isFolded(group: PathLevelGroup) = folds.overrides[group.id] ?: defaultFolded(group)
    fun isFolded(week: PathWeek) = folds.overrides[week.id] ?: defaultFolded(week)
    fun toggle(group: PathLevelGroup) {
        val folded = !isFolded(group)
        folds.set(group.id, if (folded == defaultFolded(group)) null else folded)
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
    }
    fun toggle(week: PathWeek) {
        val folded = !isFolded(week)
        folds.set(week.id, if (folded == defaultFolded(week)) null else folded)
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
    }

    val pathItems = buildList {
        for (group in groups) {
            add(PathItem.Level(group))
            if (!isFolded(group)) group.weeks.forEach { add(PathItem.Week(it)) }
        }
    }
    val activeWeek = groups.flatMap { it.weeks }.firstOrNull { week -> week.lessons.any { it.id == active?.id } }

    /** Opens the level and week holding the current lesson. */
    fun unfoldActive() {
        val week = activeWeek ?: return
        val group = groups.first { it.level == week.level }
        if (isFolded(group)) folds.set(group.id, if (defaultFolded(group)) false else null)
        if (isFolded(week)) folds.set(week.id, if (defaultFolded(week)) false else null)
    }

    suspend fun scrollToActive(animated: Boolean) {
        unfoldActive()
        val week = activeWeek ?: return
        val target = buildList {
            for (group in groups) {
                add(group.id)
                if (!isFolded(group)) group.weeks.forEach { add(it.id) }
            }
        }.indexOf(week.id)
        if (target < 0) return
        // Leave the level strip above in view when possible.
        val index = (target - 1).coerceAtLeast(0)
        if (animated) listState.animateScrollToItem(index) else listState.scrollToItem(index)
    }

    var didInitialScroll by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(active?.id, curriculum.lessons.isNotEmpty()) {
        if (!didInitialScroll && active != null) {
            didInitialScroll = true
            scrollToActive(animated = false)
        }
    }

    // Mer replayed the introduction: scroll back to the next lesson.
    var seenReplays by rememberSaveable { mutableStateOf(Walkthrough.replays) }
    LaunchedEffect(Walkthrough.replays, active?.id) {
        if (Walkthrough.replays != seenReplays && active != null) {
            seenReplays = Walkthrough.replays
            scrollToActive(animated = true)
        }
    }

    // Onboarding walkthrough: explain the path once the current lesson is lit.
    val coachQueue = remember { mutableStateOf<List<CoachMark>>(emptyList()) }
    LaunchedEffect(active?.id, Walkthrough.replays) {
        if (active == null) return@LaunchedEffect
        // After the scroll to the lit lesson has settled, so the tip points at it.
        kotlinx.coroutines.delay(600)
        coachQueue.presentPending(Walkthrough.path())
    }
    CoachMarkHost(coachQueue)

    Box(Modifier.fillMaxSize()) {
        when {
            curriculum.lessons.isNotEmpty() -> LazyColumn(
                state = listState,
                contentPadding = PaddingValues(top = HEADER_HEIGHT + 6.dp, bottom = 90.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                items(pathItems, key = { it.key }) { item ->
                    when (item) {
                        is PathItem.Level -> LevelStrip(
                            group = item.group,
                            folded = isFolded(item.group),
                            activeId = active?.id,
                            progress = progress,
                            onToggle = { toggle(item.group) },
                        )
                        is PathItem.Week -> WeekModule(
                            week = item.week,
                            folded = isFolded(item.week),
                            activeId = active?.id,
                            progress = progress,
                            onToggle = { toggle(item.week) },
                            onOpen = onOpenLesson,
                            onMarkLesson = { lesson -> scope.launch { runCatching { container.progress.markCompleted(listOf(lesson.id)) } } },
                            onMarkWeek = { week -> scope.launch { runCatching { container.progress.markCompleted(week.lessons.map { it.id }) } } },
                            hasIncompleteEarlier = { lesson ->
                                curriculum.lessons.takeWhile { it.id != lesson.id }.any { !done(it.id) }
                            },
                            onMarkAllEarlier = { lesson ->
                                val earlierIds = curriculum.lessons.takeWhile { it.id != lesson.id }.map { it.id }
                                if (earlierIds.isNotEmpty()) {
                                    scope.launch { runCatching { container.progress.markCompleted(earlierIds) } }
                                }
                            },
                        )
                    }
                }
            }
            else -> Column(
                Modifier.fillMaxSize().padding(top = HEADER_HEIGHT + 120.dp, start = 16.dp, end = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                when {
                    curriculum.isLoading -> BasicText("Hämtar lektioner…", style = RetroFont.label(14.sp, color = Retro.labelOnDarkSoft))
                    curriculum.error != null -> {
                        PaperNote(curriculum.error.orEmpty())
                        RetroKey("Försök igen", onClick = { scope.launch { container.curriculum.refresh() } })
                    }
                    else -> BasicText("Inga lektioner hittades.", style = RetroFont.label(14.sp, color = Retro.labelOnDarkSoft))
                }
            }
        }

        PathHeader(active?.number)

        if (curriculum.lessons.isNotEmpty() && activeWeek != null) {
            val activeIndex = pathItems.indexOfFirst { it.key == activeWeek.id }
            val up by remember(activeIndex) { derivedStateOf { jumpUp(listState, activeIndex) } }
            RetroKeyFrame(
                onClick = { scope.launch { scrollToActive(animated = true) } },
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 16.dp, bottom = 10.dp)
                    .size(56.dp)
                    .semantics { contentDescription = if (up) "Hoppa upp till nästa lektion" else "Hoppa ner till nästa lektion" },
                tint = RetroKeyTint.Graphite,
                height = 56.dp,
                cornerRadius = 8.dp,
            ) {
                ArrowGlyph(up = up, color = Retro.labelOnDark)
            }
        }
    }
}

/** Arrow points to the active week: up when it is above the visible rows or above their middle. */
private fun jumpUp(state: LazyListState, activeIndex: Int): Boolean {
    val visible = state.layoutInfo.visibleItemsInfo
    if (activeIndex < 0 || visible.isEmpty()) {
        return activeIndex >= 0 && activeIndex < state.firstVisibleItemIndex
    }
    val info = visible.firstOrNull { it.index == activeIndex }
        ?: return activeIndex < visible.first().index
    val viewportCenter = (state.layoutInfo.viewportStartOffset + state.layoutInfo.viewportEndOffset) / 2
    return info.offset + info.size / 2 < viewportCenter
}

private val HEADER_HEIGHT = 64.dp

/** Faceplate strip the rows scroll under: wordmark and the DAG counter. */
@Composable
private fun PathHeader(lessonNumber: Int?) {
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier
                .fillMaxWidth()
                .height(HEADER_HEIGHT)
                .faceplateBackground()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Wordmark(34.sp)
            Spacer(Modifier.weight(1f))
            CounterWheels(
                digits = lessonNumber?.let { "%03d".format(it) } ?: "---",
                prefix = "DAG",
                modifier = Modifier.semantics { contentDescription = lessonNumber?.let { "Dag $it" } ?: "Dag" },
            )
        }
        // The plate's front edge: a lit lip over a dark underside, then a painted shade.
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.09f)))
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.35f)))
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.7f)))
        Box(
            Modifier.fillMaxWidth().height(10.dp)
                .background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.45f), Color.Black.copy(alpha = 0.12f), Color.Transparent))),
        )
    }
}

@Composable
private fun LevelStrip(
    group: PathLevelGroup,
    folded: Boolean,
    activeId: String?,
    progress: Map<String, LessonProgress>,
    onToggle: () -> Unit,
) {
    val lessons = group.lessons
    val completed = lessons.count { progress[it.id]?.isCompleted == true }
    Row(
        Modifier
            .padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 2.dp)
            .fillMaxWidth()
            .retroPocket()
            .combinedClickable(interactionSource = remember { MutableInteractionSource() }, indication = null, role = Role.Button, onClick = onToggle)
            .semantics {
                heading()
                contentDescription = "Nivå ${group.level.tag}, $completed av ${lessons.size} lektioner klara"
            }
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        LevelTag(group.level.tag, size = 14.sp)
        Box(Modifier.width(130.dp)) {
            if (folded) {
                Row(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
                    group.weeks.forEach { week ->
                        val state = when {
                            week.lessons.any { it.id == activeId } -> LampState.Active
                            week.lessons.all { progress[it.id]?.isCompleted == true } -> LampState.Done
                            else -> LampState.Ahead
                        }
                        Lamp(state, size = 5.dp)
                    }
                }
            } else {
                BasicText("${group.weeks.size} VECKOR", style = RetroFont.label(12.sp))
            }
        }
        EngravedRule(Modifier.weight(1f))
        AmberReadout("%03d/%03d".format(completed, lessons.size))
        ToggleLever(isUp = folded)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun WeekModule(
    week: PathWeek,
    folded: Boolean,
    activeId: String?,
    progress: Map<String, LessonProgress>,
    onToggle: () -> Unit,
    onOpen: (String) -> Unit,
    onMarkLesson: (CurriculumLesson) -> Unit,
    onMarkWeek: (PathWeek) -> Unit,
    hasIncompleteEarlier: (CurriculumLesson) -> Boolean,
    onMarkAllEarlier: (CurriculumLesson) -> Unit,
) {
    val completed = week.lessons.count { progress[it.id]?.isCompleted == true }
    val weekDone = completed == week.lessons.size
    Column(
        Modifier
            .padding(horizontal = 16.dp, vertical = 6.dp)
            .fillMaxWidth()
            .retroRecess(10.dp)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .combinedClickable(interactionSource = remember { MutableInteractionSource() }, indication = null, role = Role.Button, onClick = onToggle)
                .semantics {
                    heading()
                    contentDescription = "Vecka ${week.number}, $completed av ${week.lessons.size} klara"
                },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            LevelTag(week.level.tag)
            BasicText("VECKA ${week.number}", style = RetroFont.label(12.sp, color = Retro.labelOnDarkSoft), modifier = Modifier.widthIn(min = 74.dp))
            if (folded) {
                Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.Bottom) {
                    week.lessons.forEach { lesson ->
                        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            SpeakingMark(progress[lesson.id]?.speakingComplete == true, size = 7.dp)
                            Lamp(lampState(lesson, activeId, progress))
                        }
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            AmberReadout(if (weekDone) "KLAR" else "$completed/${week.lessons.size}")
        }
        if (!folded) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                week.lessons.forEach { lesson ->
                    StepKey(
                        lesson = lesson,
                        state = lampState(lesson, activeId, progress),
                        speakingComplete = progress[lesson.id]?.speakingComplete == true,
                        weekDone = weekDone,
                        onOpen = { onOpen(lesson.id) },
                        onMarkLesson = { onMarkLesson(lesson) },
                        onMarkWeek = { onMarkWeek(week) },
                        hasIncompleteEarlier = hasIncompleteEarlier(lesson),
                        onMarkAllEarlier = { onMarkAllEarlier(lesson) },
                        modifier = Modifier.weight(1f).coachAnchor(CoachAnchor.ActiveLesson, enabled = lesson.id == activeId),
                    )
                }
                repeat((STEPS_PER_ROW - week.lessons.size).coerceAtLeast(0)) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

private const val STEPS_PER_ROW = 7

private fun lampState(lesson: CurriculumLesson, activeId: String?, progress: Map<String, LessonProgress>) = when {
    lesson.id == activeId -> LampState.Active
    progress[lesson.id]?.isCompleted == true -> LampState.Done
    else -> LampState.Ahead
}

/** One step key with its lamp and speaking mark; long-press offers "mark as done". */
@Composable
private fun StepKey(
    lesson: CurriculumLesson,
    state: LampState,
    speakingComplete: Boolean,
    weekDone: Boolean,
    onOpen: () -> Unit,
    onMarkLesson: () -> Unit,
    onMarkWeek: () -> Unit,
    hasIncompleteEarlier: Boolean,
    onMarkAllEarlier: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var menu by remember { mutableStateOf(false) }
    val active = state == LampState.Active
    val done = state == LampState.Done
    val tint = when {
        active -> RetroKeyTint.Accent
        done -> RetroKeyTint.Bone
        else -> RetroKeyTint.Graphite
    }
    val description = "Lektion ${lesson.number}" + when {
        done -> ", klar"
        active -> ", nästa"
        else -> ""
    }
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Lamp(state)
            SpeakingMark(speakingComplete)
        }
        Box {
            RetroKeyFrame(
                onClick = onOpen,
                onLongClick = { menu = true },
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = description },
                tint = tint,
                height = 46.dp,
                cornerRadius = 5.dp,
                edge = 3.dp,
            ) {
                Column(
                    Modifier.alpha(if (done || active) 1f else 0.7f),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    BasicText("${lesson.number}", style = digitsStyle(if (active) 16.sp else 14.sp, color = tint.label), maxLines = 1)
                    if (active) BasicText("SPELA", style = RetroFont.label(7.5.sp, color = tint.label))
                }
            }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Retro.paper) {
                DropdownMenuItem(
                    text = { Text("Markera lektionen som klar", color = Retro.ink) },
                    enabled = !done,
                    onClick = { menu = false; onMarkLesson() },
                )
                DropdownMenuItem(
                    text = { Text("Markera veckan som klar", color = Retro.ink) },
                    enabled = !weekDone,
                    onClick = { menu = false; onMarkWeek() },
                )
                DropdownMenuItem(
                    text = { Text("Markera alla tidigare som klara", color = Retro.ink) },
                    enabled = hasIncompleteEarlier,
                    onClick = { menu = false; onMarkAllEarlier() },
                )
            }
        }
    }
}
