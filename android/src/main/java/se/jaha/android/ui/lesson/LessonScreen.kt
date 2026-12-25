package se.jaha.android.ui.lesson

import se.jaha.android.ui.onboarding.presentPending
import se.jaha.android.ui.onboarding.coachAnchor
import se.jaha.android.ui.onboarding.CoachAnchor
import se.jaha.android.ui.onboarding.CoachMarkHost
import se.jaha.android.ui.onboarding.CoachMark
import se.jaha.android.ui.onboarding.Walkthrough
import androidx.compose.runtime.mutableStateOf
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalTextToolbar
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.delay
import se.jaha.android.AppContainer
import se.jaha.android.data.ChatMessage
import se.jaha.android.data.CurriculumLesson
import se.jaha.android.ui.lessons.LessonPlaceholderScreen
import se.jaha.android.ui.theme.AmberReadout
import se.jaha.android.ui.theme.CassetteReelWindow
import se.jaha.android.ui.theme.CassetteView
import se.jaha.android.ui.theme.LevelTag
import se.jaha.android.ui.theme.PaperNote
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.digitsStyle
import se.jaha.android.ui.theme.faceplateBackground
import se.jaha.android.ui.theme.retroRecess
import se.jaha.android.ui.theme.woodBackground

/** Route entry: finds the lesson in the curriculum, then shows it. */
@Composable
fun LessonRoute(container: AppContainer, lessonId: String, onBack: () -> Unit, onSpeak: () -> Unit = {}) {
    val curriculum by container.curriculum.state.collectAsStateWithLifecycle()
    val lesson = curriculum.lessons.firstOrNull { it.id == lessonId }
    if (lesson == null) {
        LessonPlaceholderScreen(container, lessonId, onBack)
        return
    }
    val vm: LessonViewModel = viewModel(key = lessonId) { LessonViewModel(container, lesson, createSavedStateHandle()) }
    LessonScreen(vm, lesson, onBack, onSpeak)
}

@Composable
fun LessonScreen(vm: LessonViewModel, lesson: CurriculumLesson, onBack: () -> Unit, onSpeak: () -> Unit = {}) {
    BackHandler(onBack = onBack)
    val toolbar = remember { TranslateTextToolbar() }
    val clipboard = LocalClipboardManager.current
    val player = vm.player

    // Onboarding walkthrough, first branch: a lesson nobody has written yet gets
    // tips on Skapa lektion / Bara tal; the tips for how a lesson is done wait
    // until it is ready on this screen (text, and audio unless speech only).
    val coachQueue = remember { mutableStateOf<List<CoachMark>>(emptyList()) }
    val lessonReady = !vm.loading && vm.generated != null && vm.audioReady
    LaunchedEffect(vm.loading, vm.generated == null, vm.audio is AudioAvailability.Missing, lessonReady) {
        if (vm.loading) return@LaunchedEffect
        when {
            vm.generated == null -> if (!vm.isGenerating && !vm.openingFailed) coachQueue.presentPending(Walkthrough.newLesson(vm.estimates.lessonTextSeconds))
            lessonReady -> coachQueue.presentPending(Walkthrough.lessonReady(hasAudio = vm.audio is AudioAvailability.Ready))
            vm.audio is AudioAvailability.Missing -> coachQueue.presentPending(Walkthrough.audioMissing(vm.estimates.lessonAudioSeconds))
        }
    }
    val hasTranslationQuiz = vm.state.translationQuiz != null
    LaunchedEffect(hasTranslationQuiz) {
        if (hasTranslationQuiz && !vm.isFlowFinished) coachQueue.presentPending(Walkthrough.translation())
    }
    val nextStepReady = vm.canAdvance && !vm.sending && !vm.requestingQuiz && vm.messages.lastOrNull()?.isUser == false
    LaunchedEffect(nextStepReady) {
        if (nextStepReady) coachQueue.presentPending(Walkthrough.nextStep())
    }
    CoachMarkHost(coachQueue)

    val ready = vm.audio as? AudioAvailability.Ready
    LaunchedEffect(ready?.file) { ready?.file?.let(player::load) }
    LaunchedEffect(player.playing) {
        while (player.playing) {
            player.tick()
            delay(200)
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { vm.onBackground() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { vm.onForeground() }

    CompositionLocalProvider(LocalTextToolbar provides toolbar) {
        Column(
            Modifier
                .fillMaxSize()
                .faceplateBackground()
                .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime)),
        ) {
            when {
                vm.loading -> LoadingView(lesson, onBack)
                vm.generated == null -> PreGeneration(vm, lesson, onBack)
                else -> LessonBody(vm, player, onBack, onSpeak = { player.pause(); vm.panel = null; onSpeak() })
            }
        }
        toolbar.menu?.let { menu ->
            SelectionMenu(
                menu = menu,
                onCopy = {
                    menu.copy()
                    toolbar.hide()
                },
                onTranslate = {
                    menu.copy()
                    toolbar.hide()
                    clipboard.getText()?.text?.let { vm.translateSelection(it, vm.panel?.lookupSurface ?: "lesson_chat") }
                },
                onDismiss = toolbar::hide,
            )
        }
    }
}

@Composable
private fun SelectionMenu(menu: TranslateTextToolbar.Menu, onCopy: () -> Unit, onTranslate: () -> Unit, onDismiss: () -> Unit) {
    val provider = remember(menu.rect) {
        object : PopupPositionProvider {
            override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize): IntOffset {
                val x = (menu.rect.center.x - popupContentSize.width / 2f).toInt().coerceIn(0, (windowSize.width - popupContentSize.width).coerceAtLeast(0))
                val above = (menu.rect.top - popupContentSize.height - 16).toInt()
                val y = if (above > 0) above else (menu.rect.bottom + 16).toInt()
                return IntOffset(x, y)
            }
        }
    }
    Popup(popupPositionProvider = provider, onDismissRequest = onDismiss) {
        Row(
            Modifier.background(Retro.inset, RoundedCornerShape(6.dp)).border(1.dp, Retro.brassDark, RoundedCornerShape(6.dp)).padding(4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            RetroKey("Kopiera", onCopy, Modifier.width(100.dp), RetroKeyTint.Graphite, height = 38.dp, titleSize = 11.sp)
            RetroKey("Översätt", onTranslate, Modifier.width(110.dp), RetroKeyTint.Accent, height = 38.dp, titleSize = 11.sp)
        }
    }
}

@Composable
private fun BackKey(onBack: () -> Unit) {
    RetroKeyFrame(onBack, Modifier.size(width = 46.dp, height = 40.dp), RetroKeyTint.Graphite, height = 40.dp) {
        BasicText("‹", style = RetroFont.label(22.sp))
    }
}

@Composable
private fun LessonTitle(lesson: CurriculumLesson) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        LevelTag(lesson.level.tag, size = 11.sp)
        BasicText("LEKTION ${lesson.number}", style = RetroFont.label(14.sp))
    }
}

@Composable
private fun LoadingView(lesson: CurriculumLesson, onBack: () -> Unit) {
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            BackKey(onBack)
            LessonTitle(lesson)
        }
        AmberReadout("LADDAR…", size = 13.sp)
    }
}

@Composable
private fun PreGeneration(vm: LessonViewModel, lesson: CurriculumLesson, onBack: () -> Unit) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            BackKey(onBack)
            LessonTitle(lesson)
        }
        Column(
            Modifier.fillMaxWidth().retroRecess().padding(18.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            CassetteView(isPlaying = vm.isGenerating, modifier = Modifier.width(250.dp), label = "Lektion ${lesson.number}")
            AmberReadout(
                when {
                    vm.isGenerating -> "SPELAR IN…"
                    vm.openingFailed -> "INGET SVAR"
                    else -> "TOMT BAND"
                },
                size = 13.sp,
            )
        }
        if (vm.isGenerating) LoadingStrip("Skriver lektionen · ca ${vm.estimates.lessonTextSeconds} s")
        vm.error?.let { ErrorNote(it) }
        if (vm.openingFailed && !vm.isGenerating) {
            // The lesson may already exist, and creating it needs the server too.
            RetroKey("Försök igen", vm::retryOpening, Modifier.fillMaxWidth(), RetroKeyTint.Accent, height = 70.dp, titleSize = 15.sp)
        } else {
            RetroKey("Skapa lektion", { vm.createLesson(requestAudio = true) }, Modifier.fillMaxWidth().coachAnchor(CoachAnchor.CreateLesson), RetroKeyTint.Accent, enabled = !vm.isGenerating, height = 70.dp, titleSize = 15.sp)
            RetroKey("Bara tal", { vm.createLesson(requestAudio = false) }, Modifier.fillMaxWidth().coachAnchor(CoachAnchor.SpeechOnly), RetroKeyTint.Graphite, enabled = !vm.isGenerating, height = 58.dp)
        }
    }
}

@Composable
private fun ErrorNote(text: String) {
    BasicText(
        text,
        style = RetroFont.reading(14.sp, color = Retro.paper),
        modifier = Modifier.fillMaxWidth().background(Retro.accent, RoundedCornerShape(6.dp)).padding(12.dp),
    )
}

@Composable
private fun LessonBody(vm: LessonViewModel, player: TapePlayer, onBack: () -> Unit, onSpeak: () -> Unit) {
    var confirm by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize()) {
        TopStrip(vm, onBack, onSpeak)
        TapeStrip(vm, player)
        when (vm.panel) {
            LessonPanel.Dialogue -> DialoguePanel(vm, Modifier.weight(1f))
            LessonPanel.Practice -> PracticePanel(vm)
            LessonPanel.Menu -> MenuPanel(vm, onConfirm = { confirm = it })
            null -> Unit
        }
        ChatPaper(vm, Modifier.weight(if (vm.panel == LessonPanel.Dialogue) 1f else 2f))
        InputLedge(vm)
    }
    confirm?.let { kind ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(if (kind == "new") "Ny dialog?" else "Nollställ lektionen?") },
            text = {
                Text(if (kind == "new") "En ny dialog skapas och chatten börjar om." else "Chatten och dina svar rensas. Dialogen behålls.")
            },
            confirmButton = {
                TextButton({
                    if (kind == "new") vm.regenerate() else vm.resetProgress()
                    vm.panel = null
                    confirm = null
                }) { Text(if (kind == "new") "Skapa" else "Nollställ") }
            },
            dismissButton = { TextButton({ confirm = null }) { Text("Avbryt") } },
        )
    }
}

@Composable
private fun TopStrip(vm: LessonViewModel, onBack: () -> Unit, onSpeak: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp).retroRecess(screws = false).padding(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        BackKey(onBack)
        Divider()
        listOf(LessonPanel.Dialogue to "Dialog", LessonPanel.Practice to "Öva", LessonPanel.Menu to "⋯").forEach { (panel, title) ->
            val flashing = panel == LessonPanel.Dialogue && vm.flashDialogue
            RetroKey(
                title,
                onClick = {
                    vm.panel = if (vm.panel == panel) null else panel
                    if (panel == LessonPanel.Dialogue) vm.flashDialogue = false
                },
                modifier = Modifier.weight(if (panel == LessonPanel.Menu) 0.6f else 1f).coachAnchor(CoachAnchor.DialogueKey, enabled = panel == LessonPanel.Dialogue),
                tint = if (vm.panel == panel || flashing) RetroKeyTint.Accent else RetroKeyTint.Graphite,
                latched = vm.panel == panel,
                height = 40.dp,
                titleSize = 11.sp,
            )
        }
        Divider()
        RetroKey("Tala", onSpeak, Modifier.width(62.dp).coachAnchor(CoachAnchor.SpeakKey), RetroKeyTint.Bone, enabled = !vm.isGenerating, height = 40.dp, titleSize = 11.sp)
    }
}

@Composable
private fun Divider() {
    Box(Modifier.width(1.dp).height(30.dp).background(Color.Black.copy(alpha = 0.5f)))
}

/**
 * Tape-head strip for the lesson audio (iOS `LessonInlineAudioPlayer`): a
 * window onto the cassette reels, a 5-second rewind key, the amber readout
 * over a segmented progress strip, and the play key.
 */
@Composable
private fun TapeStrip(vm: LessonViewModel, player: TapePlayer) {
    val audio = vm.audio
    val ready = audio is AudioAvailability.Ready
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp).coachAnchor(CoachAnchor.TapeDeck).retroRecess(10.dp, screws = false).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        CassetteReelWindow(isPlaying = player.playing, width = 104.dp)
        RetroKeyFrame(player::back5, Modifier.width(40.dp), RetroKeyTint.Graphite, enabled = ready, height = 48.dp, cornerRadius = 5.dp, edge = 3.dp) {
            RewindFiveGlyph(Retro.labelOnDark, Modifier.size(22.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            val readout = when (audio) {
                is AudioAvailability.Ready -> "${formatClock(player.position)} / ${formatClock(player.duration)}"
                is AudioAvailability.InFlight -> "SPELAR IN · CA ${vm.estimates.lessonAudioSeconds} S"
                AudioAvailability.Failed -> "LJUDFEL"
                AudioAvailability.Missing -> if (vm.audioOptional) "UTAN LJUD" else "INGET LJUD"
                AudioAvailability.Unknown -> "…"
            }
            BasicText(readout, style = digitsStyle(13.sp).copy(textAlign = androidx.compose.ui.text.style.TextAlign.Start), maxLines = 1)
            when (audio) {
                is AudioAvailability.Ready -> SegmentProgress(player.position, player.duration, player::seekTo, Modifier.fillMaxWidth())
                is AudioAvailability.InFlight -> LoadingStrip("Skapar ljud…", Modifier.fillMaxWidth())
                AudioAvailability.Failed, AudioAvailability.Missing -> RetroKey(
                    if (audio == AudioAvailability.Failed) "Försök igen" else "Skapa ljud",
                    vm::requestAudioNow,
                    Modifier.width(110.dp),
                    RetroKeyTint.Graphite,
                    height = 24.dp,
                    titleSize = 10.sp,
                    cornerRadius = 4.dp,
                )
                AudioAvailability.Unknown -> Unit
            }
        }
        RetroKeyFrame(player::toggle, Modifier.width(50.dp), RetroKeyTint.Accent, latched = player.playing, enabled = ready, height = 48.dp) {
            PlayPauseGlyph(player.playing, Retro.paper, Modifier.size(20.dp))
        }
    }
}

@Composable
private fun DialoguePanel(vm: LessonViewModel, modifier: Modifier) {
    DialogueTranslationPanel(
        lines = vm.generated?.dialogue.orEmpty(),
        translations = vm.dialogueTranslations,
        isLoadingTranslations = vm.loadingDialogueTranslations,
        onRequestTranslations = { vm.prefetchDialogueTranslations(force = true) },
        onTranslateSelection = { vm.translateSelection(it, LessonPanel.Dialogue.lookupSurface) },
        modifier = modifier,
    )
}

@Composable
private fun PracticePanel(vm: LessonViewModel) {
    val sentence = vm.activeSentence ?: run {
        val quiz = vm.state.translationQuiz
        if (vm.state.phase == se.jaha.android.data.Phase.COMPLETED && quiz != null && quiz.sentencesEn.isNotEmpty()) {
            val index = (vm.state.currentTranslationIndex ?: quiz.sentencesEn.lastIndex).coerceIn(0, quiz.sentencesEn.lastIndex)
            LessonViewModel.ActiveSentence(index, quiz.sentencesEn.size, quiz.sentencesEn[index])
        } else {
            null
        }
    }
    val scroll = rememberScrollState()
    TranslatableSelection(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
        onTranslate = { vm.translateSelection(it, LessonPanel.Practice.lookupSurface) },
    ) {
        Column(
            Modifier.fillMaxWidth().heightIn(max = 240.dp).background(Retro.paper, RoundedCornerShape(6.dp)).verticalScroll(scroll).padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (sentence != null) {
                BasicText("ÖVERSÄTT ${sentence.index + 1}/${sentence.count}", style = RetroFont.label(11.sp, color = Retro.inkAccent))
                BasicText(sentence.sentence, style = RetroFont.reading(16.sp))
            } else {
                val current = vm.state.currentQuestionId
                var translatedIndices by remember { mutableStateOf(setOf<Int>()) }
                vm.generated?.questions.orEmpty().forEachIndexed { i, q ->
                    val active = q.id == current || (current == null && i == 0 && vm.state.phase != "discussion")
                    val en = vm.questionTranslations?.getOrNull(i)
                    val showingEN = i in translatedIndices && en != null
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        BasicText("FRÅGA ${i + 1}", style = RetroFont.label(11.sp, color = if (active) Retro.inkAccent else Retro.inkSoft))
                        Spacer(Modifier.weight(1f))
                        InlineENPad(
                            isActive = showingEN,
                            isReady = en != null,
                            onClick = {
                                if (en == null) vm.prefetchDialogueTranslations(force = true)
                                translatedIndices = if (i in translatedIndices) translatedIndices - i else translatedIndices + i
                            },
                        )
                    }
                    QuestionTranslationHighlightBox(isActive = showingEN) {
                        BasicText(
                            if (showingEN && en != null) en else q.questionSv,
                            style = RetroFont.reading(
                                15.sp,
                                color = if (showingEN) Color(0xFF4D2E1A) else if (active) Retro.ink else Retro.inkSoft,
                            ),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun MenuPanel(vm: LessonViewModel, onConfirm: (String) -> Unit) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp).retroRecess().padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            RetroKey("Ny dialog", { onConfirm("new") }, Modifier.weight(1f), RetroKeyTint.Graphite, enabled = !vm.isGenerating && !vm.sending, height = 44.dp, titleSize = 11.sp)
            RetroKey(if (vm.state.isCompleted) "Klar ✓" else "Klar", { vm.markCompleted(); vm.panel = null }, Modifier.weight(1f), RetroKeyTint.Olive, enabled = !vm.state.isCompleted, height = 44.dp, titleSize = 11.sp)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            RetroKey("Nollställ", { onConfirm("reset") }, Modifier.weight(1f), RetroKeyTint.Graphite, enabled = !vm.sending && !vm.isGenerating, height = 44.dp, titleSize = 11.sp)
            val canRequestAudio = vm.audio is AudioAvailability.Missing || vm.audio is AudioAvailability.Failed
            RetroKey("Skapa ljud", { vm.requestAudioNow(); vm.panel = null }, Modifier.weight(1f), RetroKeyTint.Graphite, enabled = canRequestAudio, height = 44.dp, titleSize = 11.sp)
        }
        if (vm.isGenerating) LoadingStrip("Skriver lektionen · ca ${vm.estimates.lessonTextSeconds} s")
    }
}

private sealed interface ChatRow {
    data class Heading(val text: String) : ChatRow
    data class Line(val message: ChatMessage) : ChatRow
}

/** Stage headings go above the first prompt of each stage. */
private fun chatRows(messages: List<ChatMessage>): List<ChatRow> {
    val rows = mutableListOf<ChatRow>()
    var questions = false
    var discussion = false
    var translation = false
    messages.forEach { m ->
        if (!m.isUser) {
            when {
                !questions && m.content.contains("Fråga 1:") -> { questions = true; rows += ChatRow.Heading("Frågor") }
                !discussion && m.content == LessonViewModel.DISCUSSION_PROMPT -> { discussion = true; rows += ChatRow.Heading("Diskussion") }
                !translation && m.content.startsWith("Översätt 1/") -> { translation = true; rows += ChatRow.Heading("Översättning") }
            }
        }
        rows += ChatRow.Line(m)
    }
    return rows
}

@Composable
private fun ChatPaper(vm: LessonViewModel, modifier: Modifier) {
    val rows = remember(vm.messages) { chatRows(vm.messages) }
    val list = rememberLazyListState()
    val extra = (if (vm.sending || vm.requestingQuiz) 1 else 0) + (if (vm.error != null) 1 else 0)
    LaunchedEffect(rows.size, extra) {
        val last = rows.size + extra - 1
        if (last >= 0) list.animateScrollToItem(last)
    }
    Column(modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(top = 8.dp)) {
        // Steel roller the paper feeds from.
        Box(
            Modifier.fillMaxWidth().height(10.dp).background(
                androidx.compose.ui.graphics.Brush.verticalGradient(listOf(Color(0.55f, 0.55f, 0.53f), Color(0.25f, 0.25f, 0.24f))),
                RoundedCornerShape(5.dp),
            ),
        )
        TranslatableSelection(Modifier.weight(1f).padding(horizontal = 6.dp).coachAnchor(CoachAnchor.Chat), onTranslate = { vm.translateSelection(it, "lesson_chat") }) {
            LazyColumn(
                Modifier.fillMaxSize().background(Retro.paper),
                state = list,
                contentPadding = androidx.compose.foundation.layout.PaddingValues(14.dp),
            ) {
                items(rows) { row ->
                    when (row) {
                        is ChatRow.Heading -> SectionHeading(row.text)
                        is ChatRow.Line -> LessonChatRow(
                            isUser = row.message.isUser,
                            content = row.message.content,
                            questionTranslations = vm.questionTranslations,
                            onRequestTranslations = { vm.prefetchDialogueTranslations(force = true) },
                        )
                    }
                }
                if (vm.sending || vm.requestingQuiz) item { TypingDots(Modifier.padding(vertical = 10.dp)) }
                vm.error?.let { err ->
                    item { BasicText(err, style = RetroFont.reading(14.sp, color = Retro.pencilRed), modifier = Modifier.padding(vertical = 8.dp)) }
                }
            }
        }
    }
}

@Composable
private fun LessonChatRow(
    isUser: Boolean,
    content: String,
    questionTranslations: List<String>?,
    onRequestTranslations: () -> Unit,
) {
    val split = remember(isUser, content) {
        if (isUser) null else splitComprehensionQuestionBlock(content)
    }
    if (split == null) {
        ChatLine(isUser, content)
        return
    }
    var showEN by remember(content) { mutableStateOf(false) }
    val en = questionTranslations?.getOrNull(split.questionIndex)
    val showingEN = showEN && en != null

    Column(
        Modifier.fillMaxWidth().padding(vertical = 6.dp),
        horizontalAlignment = Alignment.Start,
    ) {
        BasicText("LÄRAREN", style = RetroFont.label(10.sp, color = Retro.inkSoft))
        if (split.leadingText.isNotEmpty()) {
            BasicText(
                boldMarkdown(split.leadingText),
                style = RetroFont.reading(15.sp, color = Retro.ink),
                modifier = Modifier.padding(top = 2.dp, bottom = 10.dp),
            )
        }
        Row(
            Modifier.fillMaxWidth().padding(top = if (split.leadingText.isEmpty()) 2.dp else 0.dp, bottom = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BasicText(
                boldMarkdown("**${split.label}**"),
                style = RetroFont.reading(15.sp, color = Retro.ink),
            )
            Spacer(Modifier.weight(1f))
            InlineENPad(
                isActive = showingEN,
                isReady = en != null,
                onClick = {
                    if (en == null) onRequestTranslations()
                    showEN = !showEN
                },
            )
        }
        QuestionTranslationHighlightBox(isActive = showingEN) {
            BasicText(
                if (showingEN && en != null) boldMarkdown("**$en**") else boldMarkdown(split.questionText),
                style = RetroFont.reading(15.sp, color = if (showingEN) Color(0xFF4D2E1A) else Retro.ink),
            )
        }
        if (split.trailingText.isNotEmpty()) {
            BasicText(
                boldMarkdown(split.trailingText),
                style = RetroFont.reading(15.sp, color = Retro.ink),
                modifier = Modifier.padding(top = 8.dp),
            )
        }
    }
}

@Composable
private fun InputLedge(vm: LessonViewModel) {
    val enabled = vm.audioReady && !vm.isFlowFinished
    val canTapNext = vm.canAdvance && vm.draft.isBlank() && !vm.sending && !vm.requestingQuiz
    val canTriggerBack = vm.canGoBack && !vm.sending && !vm.requestingQuiz
    var backPopup by remember { mutableStateOf(false) }
    LaunchedEffect(canTriggerBack) {
        if (!canTriggerBack) backPopup = false
    }
    Column(Modifier.fillMaxWidth().woodBackground(shade = 0.1f)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.6f)))
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp).coachAnchor(CoachAnchor.ChatInput),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                Modifier.weight(1f).heightIn(min = 44.dp).background(Retro.paper, RoundedCornerShape(5.dp)).padding(horizontal = 10.dp, vertical = 10.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                if (vm.draft.isEmpty()) {
                    BasicText(
                        when {
                            vm.isFlowFinished -> "Lektionen är klar."
                            !enabled -> "Väntar på ljudet…"
                            else -> "Skriv här…"
                        },
                        style = RetroFont.reading(15.sp, color = Retro.inkSoft),
                    )
                }
                BasicTextField(
                    value = vm.draft,
                    onValueChange = { vm.draft = it },
                    enabled = enabled,
                    textStyle = RetroFont.reading(15.sp),
                    cursorBrush = SolidColor(Retro.inkAccent),
                    maxLines = 5,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { vm.send() }),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box {
                    RetroKey(
                        "Nästa",
                        {
                            if (backPopup) {
                                backPopup = false
                            } else if (canTapNext) {
                                vm.advance()
                            }
                        },
                        Modifier.width(92.dp).coachAnchor(CoachAnchor.NextKey),
                        RetroKeyTint.Accent,
                        enabled = canTapNext || canTriggerBack,
                        visuallyEnabled = canTapNext,
                        onLongClick = if (canTriggerBack) {
                            { backPopup = true }
                        } else {
                            null
                        },
                        height = 40.dp,
                        titleSize = 11.sp,
                    )
                    if (backPopup && canTriggerBack) {
                        val positionProvider = remember {
                            object : PopupPositionProvider {
                                override fun calculatePosition(
                                    anchorBounds: IntRect,
                                    windowSize: IntSize,
                                    layoutDirection: LayoutDirection,
                                    popupContentSize: IntSize,
                                ): IntOffset {
                                    val x = (anchorBounds.right - popupContentSize.width).coerceIn(0, (windowSize.width - popupContentSize.width).coerceAtLeast(0))
                                    val y = (anchorBounds.top - popupContentSize.height - 12).coerceAtLeast(0)
                                    return IntOffset(x, y)
                                }
                            }
                        }
                        Popup(
                            popupPositionProvider = positionProvider,
                            onDismissRequest = { backPopup = false },
                            properties = PopupProperties(focusable = true),
                        ) {
                            Box(
                                Modifier
                                    .background(Retro.faceplate, RoundedCornerShape(8.dp))
                                    .border(1.5.dp, Color.Black.copy(alpha = 0.7f), RoundedCornerShape(8.dp))
                                    .padding(6.dp),
                            ) {
                                RetroKey(
                                    "← Tillbaka",
                                    {
                                        backPopup = false
                                        vm.stepBack()
                                    },
                                    Modifier.width(104.dp),
                                    RetroKeyTint.Graphite,
                                    height = 40.dp,
                                    titleSize = 11.sp,
                                )
                            }
                        }
                    }
                }
                RetroKey(
                    "Skicka ↵",
                    { vm.send() },
                    Modifier.width(92.dp),
                    RetroKeyTint.Bone,
                    enabled = enabled && vm.draft.isNotBlank() && !vm.sending,
                    height = 40.dp,
                    titleSize = 11.sp,
                )
            }
        }
        if (canTapNext) {
            BasicText(
                vm.nextLabel,
                style = RetroFont.label(10.sp, color = Retro.labelOnDarkSoft),
                modifier = Modifier.padding(start = 14.dp, bottom = 8.dp),
            )
        }
        Spacer(Modifier.height(2.dp))
    }
}
