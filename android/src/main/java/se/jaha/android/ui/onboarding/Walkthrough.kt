package se.jaha.android.ui.onboarding

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import kotlin.math.roundToInt

/**
 * Onboarding step 2 (iOS `WalkthroughCards.swift`): short one-off cards that explain
 * what to do, each shown the first time the learner reaches the thing it explains.
 * Only learners who finished onboarding on this device see them.
 * See docs/android/09-onboarding-walkthrough.md.
 */
enum class WalkthroughStep(val key: String) {
    Path("path"),
    NewLesson("newLesson"),
    LessonSteps("lessonSteps"),
    Translation("translation"),
    Speaking("speaking"),
}

data class WalkthroughCard(
    val step: WalkthroughStep,
    val title: String,
    val body: String,
    val titleEn: String,
    val bodyEn: String,
)

object Walkthrough {
    private const val ACTIVE_KEY = "walkthrough_active"
    private lateinit var preferences: SharedPreferences

    fun init(context: Context) {
        preferences = context.getSharedPreferences("walkthrough", Context.MODE_PRIVATE)
    }

    private fun seenKey(step: WalkthroughStep) = "walkthrough_seen_${step.key}"

    /** A learner finished onboarding: every card is shown again once. */
    fun start() {
        preferences.edit().clear().putBoolean(ACTIVE_KEY, true).apply()
    }

    /**
     * Bumped by Mer's "Introduktion" key (iOS `Walkthrough.replay()`): the cards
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

    // Cards

    fun path() = WalkthroughCard(
        WalkthroughStep.Path,
        "Din väg",
        "Varje ruta är en lektion. Den som lyser är din nästa lektion. Tryck på den för att börja.",
        "Your path",
        "Each tile is a lesson. The lit one is your next lesson. Tap it to start.",
    )

    fun newLesson(textSeconds: Int): WalkthroughCard {
        val s = rounded(textSeconds)
        return WalkthroughCard(
            WalkthroughStep.NewLesson,
            "Ny lektion",
            "Ingen har gjort den här lektionen än, så den skrivs nu bara för dig. Tryck på Skapa lektion. Texten tar ungefär $s sekunder, sedan spelas ljudet in.\n\nVill du hoppa över ljudet och bara prata? Välj Bara tal.",
            "A new lesson",
            "Nobody has done this lesson yet, so it is written now, just for you. Tap Skapa lektion. The text takes about $s seconds, then the audio is recorded.\n\nWant to skip the audio and just talk? Choose Bara tal.",
        )
    }

    sealed interface LessonAudio {
        data object Ready : LessonAudio
        /** Being recorded now, about this many seconds. */
        data class Recording(val seconds: Int) : LessonAudio
        /** Nobody has recorded it yet: the learner taps Skapa ljud. */
        data class Missing(val seconds: Int) : LessonAudio
    }

    fun lessonSteps(audio: LessonAudio): WalkthroughCard {
        var body = "1. Lyssna på dialogen. Under DIALOG finns texten.\n2. Svara på lärarens frågor i chatten, på svenska. Korta svar räcker, och misstag är okej.\n3. Översätt några meningar.\n4. Tryck på TALA och prata med läraren.\n\nMarkera ett ord för att översätta det."
        var bodyEn = "1. Listen to the dialogue. DIALOG has the text.\n2. Answer the teacher's questions in the chat, in Swedish. Short answers are fine, and mistakes are okay.\n3. Translate a few sentences.\n4. Tap TALA and talk with the teacher.\n\nSelect a word to translate it."
        when (audio) {
            LessonAudio.Ready -> Unit
            is LessonAudio.Recording -> {
                val s = rounded(audio.seconds)
                body += "\n\nLjudet spelas in just nu, det tar ungefär $s sekunder."
                bodyEn += "\n\nThe audio is being recorded right now. It takes about $s seconds."
            }
            is LessonAudio.Missing -> {
                val s = rounded(audio.seconds)
                body += "\n\nDen här dialogen har inget ljud än. Tryck på SKAPA LJUD, det tar ungefär $s sekunder."
                bodyEn += "\n\nThis dialogue has no audio yet. Tap SKAPA LJUD. It takes about $s seconds."
            }
        }
        return WalkthroughCard(WalkthroughStep.LessonSteps, "Så går en lektion till", body, "How a lesson works", bodyEn)
    }

    fun translation() = WalkthroughCard(
        WalkthroughStep.Translation,
        "Översätt",
        "Nu får du fem meningar på engelska. Skriv dem på svenska, en i taget. Läraren rättar och förklarar.",
        "Translate",
        "Now you get five sentences in English. Write them in Swedish, one at a time. The teacher corrects and explains.",
    )

    fun speaking(planReady: Boolean): WalkthroughCard {
        var body = "Tryck på Starta. Telefonen frågar om mikrofonen, svara Tillåt.\n\nTryck på luren för att svara, och tryck igen när du är klar. Visa lärarens ord visar texten, och Hjälp mig svara ger ett förslag. Övningen är ungefär tio svar."
        var bodyEn = "Tap Starta. Your phone asks about the microphone: choose Allow.\n\nTap the handset to answer, and tap again when you are done. Visa lärarens ord shows the text, and Hjälp mig svara suggests a reply. The practice is about ten replies."
        if (!planReady) {
            body += "\n\nFörsta gången förbereder läraren samtalet. Det kan ta upp till en minut efter Starta."
            bodyEn += "\n\nThe first time, the teacher prepares the conversation. It can take up to a minute after Starta."
        }
        return WalkthroughCard(WalkthroughStep.Speaking, "Prata med läraren", body, "Talk with the teacher", bodyEn)
    }

    private fun rounded(seconds: Int) = maxOf(5, (seconds / 5.0).roundToInt() * 5)
}

/** Sets the card if the learner has not seen this step yet and no card is up. */
fun MutableState<WalkthroughCard?>.presentIfPending(step: WalkthroughStep, make: () -> WalkthroughCard) {
    if (value == null && Walkthrough.isPending(step)) value = make()
}

/** Paper card over a dimmed screen, with the EN key from Speaking and one Okej key. */
@Composable
fun WalkthroughCardHost(card: MutableState<WalkthroughCard?>) {
    val current = card.value ?: return
    Dialog(
        onDismissRequest = {},
        properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false, usePlatformDefaultWidth = false),
    ) {
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)).pointerInput(Unit) { detectTapGestures { } },
            contentAlignment = Alignment.Center,
        ) {
            var showsEnglish by remember(current.step) { mutableStateOf(false) }
            Column(
                Modifier
                    .padding(horizontal = 24.dp)
                    .fillMaxWidth()
                    .background(Retro.paper, RoundedCornerShape(3.dp))
                    .padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                    BasicText(current.title, style = RetroFont.label(17.sp, color = Retro.ink), modifier = Modifier.weight(1f))
                    RetroKey(
                        "EN",
                        { showsEnglish = !showsEnglish },
                        Modifier.width(44.dp),
                        RetroKeyTint.Bone,
                        latched = showsEnglish,
                        height = 30.dp,
                        titleSize = 11.sp,
                    )
                }
                val scroll = rememberScrollState()
                // EN shows the English under the Swedish; bring it into view, since a long card scrolls.
                LaunchedEffect(showsEnglish) { if (showsEnglish) scroll.animateScrollTo(scroll.maxValue) }
                Column(
                    Modifier.heightIn(max = 460.dp).verticalScroll(scroll),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    BasicText(current.body, style = RetroFont.reading(16.sp))
                    if (showsEnglish) {
                        Box(Modifier.fillMaxWidth().height(1.dp).background(Retro.ink.copy(alpha = 0.15f)))
                        BasicText(current.titleEn, style = RetroFont.label(13.sp, color = Retro.ink.copy(alpha = 0.7f)))
                        BasicText(current.bodyEn, style = RetroFont.reading(16.sp, color = Retro.ink.copy(alpha = 0.7f)))
                    }
                }
                RetroKey(
                    "Okej",
                    {
                        Walkthrough.markSeen(current.step)
                        card.value = null
                    },
                    Modifier.fillMaxWidth(),
                    RetroKeyTint.Accent,
                    height = 50.dp,
                    titleSize = 15.sp,
                )
            }
        }
    }
}
