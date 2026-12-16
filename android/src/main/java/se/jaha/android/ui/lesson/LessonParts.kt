package se.jaha.android.ui.lesson

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import se.jaha.android.service.AudioFocusHelper
import se.jaha.android.service.MediaPlaybackService
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.drawText
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.TextToolbar
import androidx.compose.ui.platform.TextToolbarStatus
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.digitsStyle
import java.io.File
import kotlin.math.cos
import kotlin.math.sin

/** `**bold**` spans as bold; everything else plain (iOS renders the same subset). */
/** Renders the tutor's **bold** and *italic* markdown; other text is kept as is. */
fun boldMarkdown(text: String): AnnotatedString = buildAnnotatedString {
    var i = 0
    while (i < text.length) {
        val bold = text.startsWith("**", i)
        val marker = when {
            bold -> "**"
            text[i] == '*' -> "*"
            else -> null
        }
        if (marker != null) {
            val open = i + marker.length
            val close = text.indexOf(marker, open)
            val valid = close > open && (bold || (!text[open].isWhitespace() && !text[close - 1].isWhitespace()))
            if (valid) {
                val style = if (bold) SpanStyle(fontWeight = FontWeight.Bold) else SpanStyle(fontStyle = FontStyle.Italic)
                withStyle(style) { append(boldMarkdown(text.substring(open, close))) }
                i = close + marker.length
                continue
            }
        }
        append(text[i])
        i++
    }
}

fun formatClock(millis: Int): String {
    val seconds = (millis / 1000).coerceAtLeast(0)
    return "%d:%02d".format(seconds / 60, seconds % 60)
}

/** Wraps a MediaPlayer on the cached lesson WAV with AudioFocus and background MediaPlaybackService. */
class TapePlayer(
    private val context: Context,
    private val lessonNumber: Int?,
) {
    private var player: MediaPlayer? = null
    private var loadedPath: String? = null
    var playing by mutableStateOf(false)
        private set
    var position by mutableIntStateOf(0)
        private set
    var duration by mutableIntStateOf(0)
        private set

    private val audioFocus = AudioFocusHelper(
        context = context,
        focusGain = AudioManager.AUDIOFOCUS_GAIN,
        onLoss = { pause() },
    )

    fun load(file: File) {
        if (loadedPath == file.path && player != null) return
        release()
        val next = runCatching {
            MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                setDataSource(file.path)
                prepare()
                setOnCompletionListener {
                    this@TapePlayer.playing = false
                    seekTo(0)
                    this@TapePlayer.position = 0
                    audioFocus.abandon()
                    if (!MediaPlaybackService.isSpeakingActive()) {
                        MediaPlaybackService.stop(context)
                    }
                }
            }
        }.getOrNull() ?: return
        player = next
        loadedPath = file.path
        duration = next.duration.coerceAtLeast(0)
        position = 0
    }

    fun toggle() {
        val p = player ?: return
        if (p.isPlaying) {
            pause()
        } else {
            if (MediaPlaybackService.isSpeakingActive()) return
            audioFocus.request()
            MediaPlaybackService.registerLessonPauseCallback { pause() }
            MediaPlaybackService.onToggleLessonPlayback = { toggle() }
            p.start()
            playing = p.isPlaying
            if (playing) {
                MediaPlaybackService.startOrUpdate(
                    context = context,
                    title = MediaPlaybackService.lessonDialogueTitle(lessonNumber),
                    subtitle = "Jaha",
                    isPlaying = true,
                    showToggle = true,
                )
            }
        }
    }

    fun back5() = seekTo((player?.currentPosition ?: 0) - 5000)

    fun seekTo(millis: Int) {
        val p = player ?: return
        p.seekTo(millis.coerceIn(0, duration))
        position = p.currentPosition
    }

    fun pause() {
        player?.takeIf { it.isPlaying }?.pause()
        playing = false
        audioFocus.abandon()
        if (!MediaPlaybackService.isSpeakingActive()) {
            MediaPlaybackService.stop(context)
        }
    }

    fun tick() {
        player?.let { position = it.currentPosition }
    }

    fun release() {
        player?.release()
        player = null
        loadedPath = null
        playing = false
        position = 0
        duration = 0
        audioFocus.abandon()
        if (!MediaPlaybackService.isSpeakingActive()) {
            MediaPlaybackService.stop(context)
        }
    }
}

/** Thin amber progress bar; tap to seek. */
@Composable
fun TapeProgress(position: Int, duration: Int, onSeek: (Int) -> Unit, modifier: Modifier = Modifier) {
    val fraction = if (duration > 0) position.toFloat() / duration else 0f
    Box(
        modifier
            .height(18.dp)
            .pointerInput(duration) {
                detectTapGestures { offset -> if (duration > 0) onSeek((offset.x / size.width * duration).toInt()) }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(Modifier.fillMaxWidth().height(4.dp).background(Color.Black, RoundedCornerShape(2.dp)))
        Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).height(4.dp).background(Retro.amber, RoundedCornerShape(2.dp)))
    }
}

/**
 * LED progress strip of [segments] cells (iOS `SegmentProgressBar`); tap or
 * drag to seek.
 */
@Composable
fun SegmentProgress(position: Int, duration: Int, onSeek: (Int) -> Unit, modifier: Modifier = Modifier, segments: Int = 16) {
    val fraction = if (duration > 0) (position.toFloat() / duration).coerceIn(0f, 1f) else 0f
    Canvas(
        modifier
            .height(20.dp)
            .pointerInput(duration) {
                detectTapGestures { offset -> if (duration > 0) onSeek((offset.x / size.width * duration).toInt()) }
            }
            .pointerInput(duration) {
                detectHorizontalDragGestures { change, _ ->
                    if (duration > 0) onSeek((change.position.x / size.width).coerceIn(0f, 1f).times(duration).toInt())
                }
            },
    ) {
        val gap = 2.dp.toPx()
        val h = 8.dp.toPx()
        val top = (size.height - h) / 2
        val w = (size.width - gap * (segments - 1)) / segments
        val lit = fraction * segments
        for (i in 0 until segments) {
            val x = i * (w + gap)
            val on = i < lit
            drawRoundRect(
                if (on) Retro.amber else Color(0.16f, 0.13f, 0.09f),
                Offset(x, top),
                Size(w, h),
                CornerRadius(1.5.dp.toPx()),
            )
        }
    }
}

/** SF Symbol `gobackward.5` stand-in: an open arc with an arrowhead and a 5. */
@Composable
fun RewindFiveGlyph(color: Color, modifier: Modifier = Modifier) {
    val measurer = androidx.compose.ui.text.rememberTextMeasurer()
    Canvas(modifier) {
        val stroke = size.minDimension * 0.1f
        val inset = stroke / 2 + size.minDimension * 0.04f
        drawArc(
            color,
            startAngle = -60f,
            sweepAngle = 300f,
            useCenter = false,
            topLeft = Offset(inset, inset),
            size = Size(size.width - inset * 2, size.height - inset * 2),
            style = Stroke(stroke, cap = androidx.compose.ui.graphics.StrokeCap.Round),
        )
        // Arrowhead at the arc's start (top, pointing left).
        val r = (size.minDimension - inset * 2) / 2
        val cx = size.width / 2
        val tip = Offset(cx - r * 0.05f, inset)
        val head = androidx.compose.ui.graphics.Path().apply {
            moveTo(tip.x - stroke * 1.4f, tip.y)
            lineTo(tip.x + stroke * 1.1f, tip.y - stroke * 1.5f)
            lineTo(tip.x + stroke * 1.1f, tip.y + stroke * 1.5f)
            close()
        }
        drawPath(head, color)
        val layout = measurer.measure(
            "5",
            androidx.compose.ui.text.TextStyle(color = color, fontSize = (size.minDimension * 0.42f).toSp(), fontWeight = FontWeight.Bold, fontFamily = RetroFont.monoFamily),
        )
        drawText(layout, topLeft = Offset((size.width - layout.size.width) / 2, (size.height - layout.size.height) / 2))
    }
}

/** Play triangle or pause bars (iOS `play.fill` / `pause.fill`). */
@Composable
fun PlayPauseGlyph(playing: Boolean, color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        if (playing) {
            val bar = size.width * 0.28f
            drawRoundRect(color, Offset(size.width * 0.14f, 0f), Size(bar, size.height), CornerRadius(2.dp.toPx()))
            drawRoundRect(color, Offset(size.width * 0.58f, 0f), Size(bar, size.height), CornerRadius(2.dp.toPx()))
        } else {
            val path = androidx.compose.ui.graphics.Path().apply {
                moveTo(size.width * 0.15f, 0f)
                lineTo(size.width, size.height / 2)
                lineTo(size.width * 0.15f, size.height)
                close()
            }
            drawPath(path, color)
        }
    }
}

/** Typing dots for the tutor while a reply is on its way. */
@Composable
fun TypingDots(modifier: Modifier = Modifier) {
    val transition = rememberInfiniteTransition(label = "typing")
    val phase by transition.animateFloat(0f, 3f, infiniteRepeatable(tween(900, easing = LinearEasing)), label = "dots")
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        repeat(3) { i ->
            val lit = phase.toInt() == i
            Box(Modifier.size(7.dp).background(if (lit) Retro.ink else Retro.inkSoft.copy(alpha = 0.3f), RoundedCornerShape(50)))
        }
    }
}

@Composable
fun LoadingStrip(text: String, modifier: Modifier = Modifier) {
    Row(
        modifier.fillMaxWidth().background(Color.Black, RoundedCornerShape(4.dp)).padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        val transition = rememberInfiniteTransition(label = "strip")
        val alpha by transition.animateFloat(0.3f, 1f, infiniteRepeatable(tween(700), RepeatMode.Reverse), label = "blink")
        Box(Modifier.size(8.dp).background(Retro.amber.copy(alpha = alpha), RoundedCornerShape(50)))
        BasicText(text, style = digitsStyle(12.sp))
    }
}

@Composable
fun SectionHeading(text: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).height(1.dp).background(Retro.inkSoft.copy(alpha = 0.35f)))
        BasicText(
            text.uppercase(),
            style = RetroFont.label(10.sp, color = Retro.inkSoft),
            modifier = Modifier.padding(horizontal = 8.dp),
        )
        Box(Modifier.weight(1f).height(1.dp).background(Retro.inkSoft.copy(alpha = 0.35f)))
    }
}

/**
 * Selection toolbar with "Kopiera" and "Översätt" (iOS adds Översätt to the
 * edit menu). The host draws the menu from [menu]; Översätt copies first, then
 * reads the selection back from the clipboard.
 */
class TranslateTextToolbar : TextToolbar {
    data class Menu(val rect: Rect, val copy: () -> Unit)

    var menu by mutableStateOf<Menu?>(null)
        private set

    override val status: TextToolbarStatus
        get() = if (menu != null) TextToolbarStatus.Shown else TextToolbarStatus.Hidden

    override fun showMenu(
        rect: Rect,
        onCopyRequested: (() -> Unit)?,
        onPasteRequested: (() -> Unit)?,
        onCutRequested: (() -> Unit)?,
        onSelectAllRequested: (() -> Unit)?,
    ) {
        menu = onCopyRequested?.let { Menu(rect, it) }
    }

    override fun hide() {
        menu = null
    }
}

/** Paper column of a chat line: speaker label, then the text. */
@Composable
fun ChatLine(isUser: Boolean, text: String, modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().padding(vertical = 6.dp),
        horizontalAlignment = if (isUser) Alignment.End else Alignment.Start,
    ) {
        BasicText(
            if (isUser) "DU" else "LÄRAREN",
            style = RetroFont.label(10.sp, color = if (isUser) Retro.inkAccent else Retro.inkSoft),
        )
        BasicText(
            boldMarkdown(text),
            style = RetroFont.reading(15.sp, color = if (isUser) Retro.inkAccent else Retro.ink),
            modifier = Modifier.padding(top = 2.dp, start = if (isUser) 36.dp else 0.dp, end = if (isUser) 0.dp else 36.dp),
        )
    }
}
