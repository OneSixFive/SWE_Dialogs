package se.jaha.android.ui.theme

import android.provider.Settings
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import se.jaha.android.R

/**
 * The retro school computer (iOS `SchoolComputerView`) with terminal lines
 * typed out on its screen, page by page, looping. Without [pages] it shows the
 * static "HEJ! / VÄLKOMMEN" greeting.
 */
@Composable
fun SchoolComputer(width: Dp, modifier: Modifier = Modifier, pages: List<List<String>>? = null) {
    val scale = width.value / SOURCE_WIDTH
    val height = (SOURCE_HEIGHT * scale).dp
    val context = LocalContext.current
    val animated = remember {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f
    }
    var elapsedMs by remember { mutableLongStateOf(0L) }
    LaunchedEffect(pages) {
        val start = System.currentTimeMillis()
        while (true) {
            elapsedMs = System.currentTimeMillis() - start
            delay(if (pages == null) 500 else 40)
        }
    }
    val cursorOn = (elapsedMs / 500) % 2 == 0L
    val density = LocalDensity.current
    val description = pages?.flatten()?.joinToString(" ") { it.removePrefix("> ") }

    Box(modifier.size(width, height).semantics { if (description != null) contentDescription = description }) {
        Box(
            Modifier
                .offset(x = width * 0.02f, y = height - 18.dp)
                .size(width * 0.96f, 26.dp)
                .blur(10.dp)
                .background(Color.Black.copy(alpha = 0.6f), CircleShape),
        )
        Image(
            painterResource(R.drawable.school_computer),
            contentDescription = null,
            contentScale = ContentScale.FillBounds,
            modifier = Modifier.size(width, height),
        )
        val lines = pages?.let { TerminalTyping.visibleLines(it, elapsedMs / 1000.0, animated) }
        val fontSize = with(density) { ((if (lines == null) 54f else 40f) * scale).dp.toSp() }
        val style = digitsStyle(fontSize).copy(
            textAlign = TextAlign.Start,
            shadow = Shadow(Retro.amber.copy(alpha = 0.75f), blurRadius = 8f),
        )
        Column(
            Modifier
                .offset(x = (GLASS_X * scale).dp, y = (GLASS_Y * scale).dp)
                .size((GLASS_W * scale).dp, (GLASS_H * scale).dp)
                .padding(start = (26 * scale).dp, top = (30 * scale).dp),
            verticalArrangement = Arrangement.spacedBy((4 * scale).dp),
        ) {
            val shown = lines ?: listOf("> HEJ!", "> VÄLKOMMEN")
            shown.forEachIndexed { index, line ->
                val cursor = if (index == shown.lastIndex && cursorOn) "█" else " "
                BasicText(line + cursor, style = style, maxLines = 1, softWrap = false)
            }
        }
    }
}

/** Typewriter timing: a pure function of elapsed time (same numbers as iOS `TerminalTyping`). */
object TerminalTyping {
    private const val SECONDS_PER_CHARACTER = 0.05
    private const val PAUSE_AFTER_LINE = 0.3
    private const val HOLD_PAGE = 3.5
    private const val BLANK_BETWEEN_PAGES = 0.4

    fun visibleLines(pages: List<List<String>>, elapsed: Double, animated: Boolean): List<String> {
        if (pages.isEmpty()) return listOf("")
        if (!animated) return pages[((elapsed.coerceAtLeast(0.0) / 6).toInt()) % pages.size]
        val durations = pages.map(::pageDuration)
        var t = elapsed.coerceAtLeast(0.0) % durations.sum().coerceAtLeast(0.1)
        for ((page, duration) in pages.zip(durations)) {
            if (t >= duration) {
                t -= duration
                continue
            }
            val lines = mutableListOf<String>()
            for (line in page) {
                val typing = line.length * SECONDS_PER_CHARACTER
                if (t >= typing + PAUSE_AFTER_LINE) {
                    lines += line
                    t -= typing + PAUSE_AFTER_LINE
                } else {
                    lines += line.take((t / SECONDS_PER_CHARACTER).toInt().coerceAtLeast(0))
                    return lines
                }
            }
            return if (t < HOLD_PAGE) lines else listOf("")
        }
        return listOf("")
    }

    private fun pageDuration(page: List<String>): Double =
        page.sumOf { it.length * SECONDS_PER_CHARACTER + PAUSE_AFTER_LINE } + HOLD_PAGE + BLANK_BETWEEN_PAGES
}

private const val SOURCE_WIDTH = 1351f
private const val SOURCE_HEIGHT = 934f
private const val GLASS_X = 280f
private const val GLASS_Y = 140f
private const val GLASS_W = 580f
private const val GLASS_H = 330f
