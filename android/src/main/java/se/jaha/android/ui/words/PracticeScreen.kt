package se.jaha.android.ui.words

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.data.TranslationLookup
import se.jaha.android.data.VocabularyPractice
import se.jaha.android.ui.lesson.ChatLine
import se.jaha.android.ui.lesson.TypingDots
import se.jaha.android.ui.lesson.TranslatableSelection
import se.jaha.android.ui.theme.AmberReadout
import se.jaha.android.ui.theme.CounterWheels
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.faceplateBackground
import se.jaha.android.ui.theme.retroRecess
import se.jaha.android.ui.theme.woodBackground

private enum class PracticePanel { Sentences, Menu }

/** One vocabulary practice (iOS `VocabularyPracticeDetailView`). */
@Composable
fun PracticeScreen(container: AppContainer, practiceId: String, onBack: () -> Unit) {
    BackHandler(onBack = onBack)
    val repo = container.vocabulary
    val sessions by repo.sessions.collectAsStateWithLifecycle()
    val practice = sessions[practiceId]
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var panel by remember { mutableStateOf<PracticePanel?>(null) }
    var confirmEnd by remember { mutableStateOf(false) }
    var draft by rememberSaveable { mutableStateOf("") }
    var wasBackgrounded by remember { mutableStateOf(false) }

    LaunchedEffect(practiceId) {
        try {
            repo.load(practiceId)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            if (repo.sessions.value[practiceId] == null) error = "Kunde inte hämta övningen."
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        wasBackgrounded = true
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        if (wasBackgrounded) {
            wasBackgrounded = false
            if (!busy) {
                scope.launch {
                    runCatching { repo.load(practiceId) }.onSuccess { error = null }
                }
            }
        }
    }

    fun run(failure: String, onFailure: (() -> Unit)? = null, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                action()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                onFailure?.invoke()
                error = failure
            } finally {
                busy = false
            }
        }
    }

    fun send(text: String, lookup: TranslationLookup? = null) {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || practice?.isActive != true || busy) return
        val clearedDraft = trimmed == draft.trim()
        if (clearedDraft) draft = ""
        run(
            failure = "Svaret kom inte fram. Försök igen.",
            onFailure = { if (clearedDraft && draft.isEmpty()) draft = trimmed },
        ) {
            repo.send(practiceId, trimmed, lookup)
        }
    }

    Column(
        Modifier.fillMaxSize().faceplateBackground().windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime)),
    ) {
        if (practice == null) {
            Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                BackKey(onBack)
                if (error != null) BasicText(error!!, style = RetroFont.label(13.sp)) else AmberReadout("LADDAR…", size = 13.sp)
            }
            return@Column
        }
        TopStrip(practice, panel, onBack, onToggle = { panel = if (panel == it) null else it })
        when (panel) {
            PracticePanel.Sentences -> SentencesPanel(practice)
            PracticePanel.Menu -> MenuPanel(practice, onEnd = { confirmEnd = true })
            null -> Unit
        }
        PracticeChat(
            practice,
            sending = busy,
            error = error,
            onTranslate = { selection ->
                send(
                    "Please translate ${selection.trim()}.",
                    TranslationLookup(
                        selectedText = selection.trim().take(500),
                        sourceKind = "vocabulary_practice",
                        sourceId = practiceId,
                        sourceSurface = "vocabulary_practice_message",
                        visibleCourseLevel = practice.courseLevel,
                    ),
                )
            },
            modifier = Modifier.weight(1f),
        )
        if (practice.isActive) {
            InputLedge(
                draft = draft,
                onDraft = { draft = it },
                canAdvance = practice.canAdvance && !busy,
                nextLabel = if (practice.state.currentQuestionIndex == 4) "Avsluta övningen" else "Nästa mening",
                canSend = draft.isNotBlank() && !busy,
                onNext = { run("Kunde inte gå vidare. Försök igen.") { repo.advance(practiceId) } },
                onSend = { send(draft) },
            )
        }
    }

    if (confirmEnd) {
        AlertDialog(
            onDismissRequest = { confirmEnd = false },
            title = { Text("Avsluta övningen?") },
            text = { Text("Den ofärdiga övningen sparas i historiken som avbruten.") },
            confirmButton = {
                TextButton({
                    confirmEnd = false
                    run("Kunde inte avsluta övningen.") {
                        repo.abandon(practiceId)
                        onBack()
                    }
                }) { Text("Avsluta övningen") }
            },
            dismissButton = { TextButton({ confirmEnd = false }) { Text("Avbryt") } },
        )
    }
}

@Composable
private fun BackKey(onBack: () -> Unit) {
    RetroKeyFrame(onBack, Modifier.size(width = 52.dp, height = 40.dp), RetroKeyTint.Graphite, height = 40.dp) {
        BasicText("‹", style = RetroFont.label(22.sp))
    }
}

private fun highlights(practice: VocabularyPractice): Set<Int> {
    val questions = practice.quiz?.questions.orEmpty()
    return questions.indices.filter { i ->
        questions[i].id in practice.state.answeredQuestionIds || (practice.isActive && i == practice.state.currentQuestionIndex)
    }.toSet()
}

@Composable
private fun TopStrip(practice: VocabularyPractice, panel: PracticePanel?, onBack: () -> Unit, onToggle: (PracticePanel) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp).retroRecess(screws = false).padding(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        BackKey(onBack)
        Box(
            Modifier.weight(1f).clickable(remember { MutableInteractionSource() }, indication = null) { onToggle(PracticePanel.Sentences) },
            contentAlignment = Alignment.Center,
        ) {
            CounterWheels("12345", size = 24.dp, highlighted = highlights(practice))
        }
        RetroKey(
            "⋯",
            onClick = { onToggle(PracticePanel.Menu) },
            modifier = Modifier.width(52.dp),
            tint = if (panel == PracticePanel.Menu) RetroKeyTint.Accent else RetroKeyTint.Graphite,
            latched = panel == PracticePanel.Menu,
            height = 40.dp,
            titleSize = 13.sp,
        )
    }
}

@Composable
private fun SentencesPanel(practice: VocabularyPractice) {
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp)
            .heightIn(max = 260.dp)
            .background(Retro.paper, RoundedCornerShape(6.dp))
            .verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        BasicText("MENINGAR", style = RetroFont.label(11.sp, color = Retro.inkSoft))
        practice.quiz?.questions.orEmpty().forEachIndexed { i, q ->
            val answered = q.id in practice.state.answeredQuestionIds
            val current = practice.isActive && i == practice.state.currentQuestionIndex
            val (mark, color) = when {
                answered -> "✓" to Retro.olive
                current -> "●" to Retro.inkAccent
                else -> "○" to Retro.inkSoft
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                BasicText(mark, style = RetroFont.reading(15.sp, color = color))
                BasicText("${i + 1}. ${q.sentenceEn}", style = RetroFont.reading(14.sp))
            }
        }
    }
}

@Composable
private fun MenuPanel(practice: VocabularyPractice, onEnd: () -> Unit) {
    Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp).retroRecess().padding(12.dp)) {
        if (practice.isActive) {
            RetroKey("× Avsluta övningen", onEnd, Modifier.fillMaxWidth(), RetroKeyTint.Dark, height = 58.dp)
        } else {
            BasicText(
                "Den här övningen är avslutad och kan bara läsas.",
                style = RetroFont.label(12.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium, color = Retro.labelOnDarkSoft),
            )
        }
    }
}

@Composable
private fun PracticeChat(
    practice: VocabularyPractice,
    sending: Boolean,
    error: String?,
    onTranslate: (String) -> Unit,
    modifier: Modifier,
) {
    val list = rememberLazyListState()
    val extra = (if (sending) 1 else 0) + (if (error != null) 1 else 0)
    LaunchedEffect(practice.messages.size, extra) {
        val last = practice.messages.size + extra - 1
        if (last >= 0) list.animateScrollToItem(last)
    }
    Column(modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(top = 8.dp)) {
        Box(
            Modifier.fillMaxWidth().height(10.dp).background(
                Brush.verticalGradient(listOf(Color(0.55f, 0.55f, 0.53f), Color(0.25f, 0.25f, 0.24f))),
                RoundedCornerShape(5.dp),
            ),
        )
        TranslatableSelection(Modifier.weight(1f).padding(horizontal = 6.dp), enabled = practice.isActive, onTranslate = onTranslate) {
            LazyColumn(Modifier.fillMaxSize().background(Retro.paper), state = list, contentPadding = PaddingValues(14.dp)) {
                items(practice.messages, key = { it.id }) { message -> ChatLine(message.isUser, message.content) }
                if (sending) item { TypingDots(Modifier.padding(vertical = 10.dp)) }
                error?.let { item { BasicText(it, style = RetroFont.reading(14.sp, color = Retro.pencilRed), modifier = Modifier.padding(vertical = 8.dp)) } }
            }
        }
    }
}

@Composable
private fun InputLedge(
    draft: String,
    onDraft: (String) -> Unit,
    canAdvance: Boolean,
    nextLabel: String,
    canSend: Boolean,
    onNext: () -> Unit,
    onSend: () -> Unit,
) {
    Column(Modifier.fillMaxWidth().woodBackground(shade = 0.1f)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.6f)))
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                Modifier.weight(1f).heightIn(min = 44.dp).background(Retro.paper, RoundedCornerShape(5.dp)).padding(10.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                if (draft.isEmpty()) BasicText("Skriv på svenska…", style = RetroFont.reading(15.sp, color = Retro.inkSoft))
                BasicTextField(
                    value = draft,
                    onValueChange = onDraft,
                    textStyle = RetroFont.reading(15.sp),
                    cursorBrush = SolidColor(Retro.inkAccent),
                    maxLines = 5,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { if (canSend) onSend() }),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                val canTapNext = canAdvance && draft.isBlank()
                RetroKey("Nästa", onNext, Modifier.width(92.dp), RetroKeyTint.Accent, enabled = canTapNext, height = 40.dp, titleSize = 11.sp)
                RetroKey("Skicka ↵", onSend, Modifier.width(92.dp), RetroKeyTint.Bone, enabled = canSend, height = 40.dp, titleSize = 11.sp)
            }
        }
        if (canAdvance && draft.isBlank()) {
            BasicText(nextLabel, style = RetroFont.label(10.sp, color = Retro.labelOnDarkSoft), modifier = Modifier.padding(start = 14.dp, bottom = 8.dp))
        }
    }
}
