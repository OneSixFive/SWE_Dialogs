package se.jaha.android.ui.onboarding

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import kotlin.math.roundToInt

/**
 * Onboarding step 2 (iOS `WalkthroughCards.swift`): short one-off tips, one small
 * sentence each, pointing at the control they explain (a lit cut-out in a dimmed
 * screen), shown in sequence the first time the learner reaches that screen.
 * Only learners who finished onboarding on this device see them.
 * See docs/android/09-onboarding-walkthrough.md.
 */
enum class WalkthroughStep(val key: String) {
    Path("path"),
    NewLesson("newLesson"),
    SpeechOnly("speechOnly"),
    AudioMissing("audioMissing"),
    Listen("listen"),
    ReadDialogue("readDialogue"),
    Answer("answer"),
    NextStep("nextStep"),
    SelectWord("selectWord"),
    Speak("speak"),
    Translation("translation"),
    SpeakingStart("speakingStart"),
    SpeakingMic("speakingMic"),
    SpeakingFirstTime("speakingFirstTime"),
    SpeakingTalk("speakingTalk"),
    SpeakingReveal("speakingReveal"),
    SpeakingReplay("speakingReplay"),
    SpeakingHint("speakingHint"),
}

/** Controls a tip can point at. Mark one with [Modifier.coachAnchor]. */
enum class CoachAnchor { ActiveLesson, CreateLesson, SpeechOnly, TapeDeck, DialogueKey, Chat, ChatInput, NextKey, SpeakKey, StartKey, TalkKey, RevealKey, ReplayKey, HintKey }

data class CoachMark(val step: WalkthroughStep, val anchor: CoachAnchor?, val text: String, val textEn: String)

object Walkthrough {
    private const val ACTIVE_KEY = "walkthrough_active"
    private lateinit var preferences: SharedPreferences

    fun init(context: Context) {
        preferences = context.getSharedPreferences("walkthrough", Context.MODE_PRIVATE)
    }

    private fun seenKey(step: WalkthroughStep) = "walkthrough_seen_${step.key}"

    /** A learner finished onboarding: every tip is shown again once. */
    fun start() {
        preferences.edit().clear().putBoolean(ACTIVE_KEY, true).apply()
    }

    /**
     * Bumped by Mer's "Introduktion" key (iOS `Walkthrough.replay()`): the tips
     * start over and Lektioner opens the path at the learner's next lesson.
     */
    var replays by mutableIntStateOf(0)
        private set

    fun replay() {
        start()
        replays++
    }

    /** Sign-out: the next learner on this device starts from onboarding again. */
    fun reset() {
        preferences.edit().clear().apply()
    }

    fun isPending(step: WalkthroughStep): Boolean =
        preferences.getBoolean(ACTIVE_KEY, false) && !preferences.getBoolean(seenKey(step), false)

    fun markSeen(step: WalkthroughStep) {
        preferences.edit().putBoolean(seenKey(step), true).apply()
    }

    // Sequences

    fun path() = listOf(
        CoachMark(WalkthroughStep.Path, CoachAnchor.ActiveLesson,
            "Här är din nästa lektion. Tryck på den för att börja.",
            "This is your next lesson. Tap it to start."),
    )

    /** Nobody has written this lesson yet. */
    fun newLesson(textSeconds: Int): List<CoachMark> {
        val s = rounded(textSeconds)
        return listOf(
            CoachMark(WalkthroughStep.NewLesson, CoachAnchor.CreateLesson,
                "Den här lektionen är ny. Tryck här så skrivs den åt dig på ca $s sekunder.",
                "This lesson is new. Tap here and it is written for you in about $s seconds."),
            CoachMark(WalkthroughStep.SpeechOnly, CoachAnchor.SpeechOnly,
                "Vill du bara prata? Då hoppar du över ljudet här.",
                "Just want to talk? Then skip the audio here."),
        )
    }

    /** The text is there but nobody has recorded the audio yet. */
    fun audioMissing(audioSeconds: Int): List<CoachMark> {
        val s = rounded(audioSeconds)
        return listOf(
            CoachMark(WalkthroughStep.AudioMissing, CoachAnchor.TapeDeck,
                "Tryck på SKAPA LJUD här, det tar ca $s sekunder.",
                "Tap SKAPA LJUD here. It takes about $s seconds."),
        )
    }

    /** The lesson is ready on the lesson screen: how a lesson is done, in order. */
    /** The listening tip waits for a lesson that has audio. */
    fun lessonReady(hasAudio: Boolean) = listOfNotNull(
        CoachMark(WalkthroughStep.Listen, CoachAnchor.TapeDeck,
            "Börja med att lyssna på dialogen.", "Start by listening to the dialogue.").takeIf { hasAudio },
        CoachMark(WalkthroughStep.ReadDialogue, CoachAnchor.DialogueKey,
            "Här kan du läsa dialogen.", "Here you can read the dialogue."),
        CoachMark(WalkthroughStep.Answer, CoachAnchor.ChatInput,
            "Svara på lärarens frågor här, på svenska.", "Answer the teacher's questions here, in Swedish."),
        CoachMark(WalkthroughStep.SelectWord, CoachAnchor.Chat,
            "Markera ett ord för att översätta det.", "Select a word to translate it."),
        CoachMark(WalkthroughStep.Speak, CoachAnchor.SpeakKey,
            "Till sist pratar du med läraren här.", "Finally, you talk with the teacher here."),
    )

    fun nextStep() = listOf(
        CoachMark(WalkthroughStep.NextStep, CoachAnchor.NextKey,
            "Tryck på Nästa för att gå vidare. Håll in den om du vill gå tillbaka.",
            "Tap Nästa to move on. Press and hold it if you want to go back."),
    )

    fun translation() = listOf(
        CoachMark(WalkthroughStep.Translation, CoachAnchor.ChatInput,
            "Skriv de engelska meningarna på svenska, en i taget.",
            "Write the English sentences in Swedish, one at a time."),
    )

    /** Before Starta. Without a stored plan the first opening takes up to a minute. */
    fun speakingIdle(planReady: Boolean) = buildList {
        add(CoachMark(WalkthroughStep.SpeakingStart, CoachAnchor.StartKey,
            "Här börjar du samtalet med läraren.", "Here you start the conversation with the teacher."))
        add(CoachMark(WalkthroughStep.SpeakingMic, CoachAnchor.StartKey,
            "Telefonen frågar om mikrofonen, svara Tillåt.", "Your phone asks about the microphone: choose Allow."))
        if (!planReady) {
            add(CoachMark(WalkthroughStep.SpeakingFirstTime, CoachAnchor.StartKey,
                "Första gången tar det upp till en minut innan läraren börjar.",
                "The first time, it takes up to a minute before the teacher starts."))
        }
    }

    /** The learner's first turn in a call. */
    fun speakingTurn() = listOf(
        CoachMark(WalkthroughStep.SpeakingTalk, CoachAnchor.TalkKey,
            "Tryck här för att svara, och igen när du är klar.", "Tap here to answer, and again when you are done."),
        CoachMark(WalkthroughStep.SpeakingReveal, CoachAnchor.RevealKey,
            "Här ser du vad läraren sa.", "Here you see what the teacher said."),
        CoachMark(WalkthroughStep.SpeakingReplay, CoachAnchor.ReplayKey,
            "Här hör du läraren igen.", "Here you hear the teacher again."),
        CoachMark(WalkthroughStep.SpeakingHint, CoachAnchor.HintKey,
            "Här får du ett förslag på svar.", "Here you get a suggested reply."),
    )

    private fun rounded(seconds: Int) = maxOf(5, (seconds / 5.0).roundToInt() * 5)
}

/** Where each anchored control sits on screen, in window coordinates. */
private object CoachAnchors {
    val rects = mutableStateMapOf<CoachAnchor, Rect>()
}

/** Marks this control as the one a tip can point at (only while [enabled]). */
fun Modifier.coachAnchor(anchor: CoachAnchor, enabled: Boolean = true): Modifier =
    if (!enabled) this else composed {
        DisposableEffect(anchor) { onDispose { CoachAnchors.rects.remove(anchor) } }
        onGloballyPositioned { CoachAnchors.rects[anchor] = it.boundsInWindow() }
    }

/** Queues the tips this learner has not seen yet, unless a sequence is already showing. */
fun MutableState<List<CoachMark>>.presentPending(marks: List<CoachMark>) {
    if (value.isNotEmpty()) return
    val pending = marks.filter { Walkthrough.isPending(it.step) }
    if (pending.isNotEmpty()) value = pending
}

private object FullWindow : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize) = IntOffset.Zero
}

/**
 * Shows the first tip of [queue]: the screen dimmed with a lit cut-out around its
 * control (centred when the control is not on screen), and a small paper bubble
 * with one sentence, the EN key from Speaking, and Vidare/Okej.
 */
@Composable
fun CoachMarkHost(queue: MutableState<List<CoachMark>>) {
    val mark = queue.value.firstOrNull() ?: return
    val isLast = queue.value.size == 1
    Popup(
        popupPositionProvider = FullWindow,
        properties = PopupProperties(focusable = true, dismissOnBackPress = false, dismissOnClickOutside = false, clippingEnabled = false),
    ) {
        BoxWithConstraints(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { } }) {
            val density = LocalDensity.current
            val screen = with(density) { Size(maxWidth.toPx(), maxHeight.toPx()) }
            val pad = with(density) { 6.dp.toPx() }
            val hole = mark.anchor?.let { CoachAnchors.rects[it] }
                ?.takeIf { it.width > 0 && it.height > 0 && Rect(Offset.Zero, screen).contains(it.center) }
                ?.inflate(pad)
                // Kept inside the screen, so a full-width control still shows all four edges.
                ?.intersect(Rect(Offset.Zero, screen).deflate(with(density) { 4.dp.toPx() }))
            val corner = with(density) { 10.dp.toPx() }
            val amber = Retro.amber
            Canvas(Modifier.fillMaxSize()) {
                val dim = Path().apply {
                    fillType = PathFillType.EvenOdd
                    addRect(Rect(Offset.Zero, size))
                    if (hole != null) addRoundRect(RoundRect(hole, CornerRadius(corner)))
                }
                drawPath(dim, Color.Black.copy(alpha = 0.6f))
                if (hole != null) {
                    drawRoundRect(amber, hole.topLeft, hole.size, CornerRadius(corner), style = Stroke(width = 2.dp.toPx()))
                }
            }
            val gap = with(density) { 14.dp.toPx() }
            val below = hole != null && hole.center.y < screen.height / 2
            val bubbleModifier = when {
                hole == null -> Modifier.align(Alignment.Center)
                below -> Modifier.align(Alignment.TopCenter).padding(top = with(density) { (hole.bottom + gap).toDp() })
                else -> Modifier.align(Alignment.BottomCenter).padding(bottom = with(density) { (screen.height - hole.top + gap).coerceAtLeast(0f).toDp() })
            }
            CoachBubble(mark, isLast, bubbleModifier.padding(horizontal = 20.dp).widthIn(max = 360.dp)) {
                Walkthrough.markSeen(mark.step)
                queue.value = queue.value.drop(1)
            }
        }
    }
}

@Composable
private fun CoachBubble(mark: CoachMark, isLast: Boolean, modifier: Modifier, onNext: () -> Unit) {
    var showsEnglish by remember(mark.step) { mutableStateOf(false) }
    Column(
        modifier
            .fillMaxWidth()
            .background(Retro.paper, RoundedCornerShape(3.dp))
            .padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
            BasicText(mark.text, style = RetroFont.reading(16.sp), modifier = Modifier.weight(1f))
            RetroKey("EN", { showsEnglish = !showsEnglish }, Modifier.width(44.dp), RetroKeyTint.Bone, latched = showsEnglish, height = 30.dp, titleSize = 11.sp)
        }
        if (showsEnglish) {
            BasicText(mark.textEn, style = RetroFont.reading(16.sp, color = Retro.ink.copy(alpha = 0.7f)))
        }
        Row(Modifier.fillMaxWidth()) {
            Spacer(Modifier.weight(1f))
            RetroKey(if (isLast) "Okej" else "Vidare", onNext, Modifier.width(120.dp), RetroKeyTint.Accent, height = 42.dp, titleSize = 13.sp)
        }
    }
}
