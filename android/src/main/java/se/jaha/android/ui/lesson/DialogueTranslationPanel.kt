package se.jaha.android.ui.lesson

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.data.DialogueLine
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import kotlin.math.abs
import kotlin.math.hypot

private val EnglishInk = Color(0xFF4D2E1A)

/**
 * Tactile paper dialogue view matching iOS `DialoguePaperView`:
 * persistent top-right `EN` label + status dot, and a stealthy matte cream-ivory
 * flush/sunk button centered beside each phrase (excluding the speaker label).
 */
@Composable
fun DialogueTranslationPanel(
    lines: List<DialogueLine>,
    translations: List<String>?,
    isLoadingTranslations: Boolean,
    onRequestTranslations: () -> Unit,
    onTranslateSelection: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val scroll = rememberScrollState()
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current

    val buttonWidth = 26.dp
    val trailingMargin = 8.dp
    val headerHeight = 28.dp
    val headerHeightPx = with(density) { (headerHeight + 4.dp).toPx() }
    val tapSlopPx = with(density) { 10.dp.toPx() }
    val maxGapPx = with(density) { 44.dp.toPx() }

    var rootCoords by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val turnBounds = remember { mutableStateMapOf<Int, Pair<Float, Float>>() }
    var scrubbedIndex by remember { mutableStateOf<Int?>(null) }
    var latchedTurns by remember { mutableStateOf(setOf<Int>()) }

    LaunchedEffect(lines) {
        latchedTurns = emptySet()
        scrubbedIndex = null
        turnBounds.clear()
    }

    val hasReady = translations != null && translations.size == lines.size && lines.isNotEmpty()
    val hasAnyActive = scrubbedIndex != null || latchedTurns.isNotEmpty()

    fun turnIndexNear(y: Float): Int? {
        if (turnBounds.isEmpty()) return null
        for ((index, bounds) in turnBounds) {
            if (y in bounds.first..bounds.second) return index
        }
        var closestIndex: Int? = null
        var closestDist = Float.MAX_VALUE
        for ((index, bounds) in turnBounds) {
            val dist = minOf(abs(y - bounds.first), abs(y - bounds.second))
            if (dist < closestDist) {
                closestDist = dist
                closestIndex = index
            }
        }
        return if (closestDist <= maxGapPx) closestIndex else null
    }

    Box(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp)
            .clip(RoundedCornerShape(6.dp))
            .background(Retro.paper)
            .onGloballyPositioned { rootCoords = it },
    ) {
        // Scrollable dialogue turns with word-level selection preserved.
        TranslatableSelection(
            Modifier.fillMaxSize(),
            onTranslate = onTranslateSelection,
        ) {
            Column(
                Modifier
                    .fillMaxSize()
                    .verticalScroll(scroll)
                    .padding(start = 16.dp, end = trailingMargin, top = 26.dp, bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                lines.forEachIndexed { index, line ->
                    val isScrubbed = scrubbedIndex == index
                    val isLatched = index in latchedTurns
                    val english = translations?.getOrNull(index)
                    val showEnglish = (isScrubbed || isLatched) && english != null

                    DialogueTurnItem(
                        speaker = line.speaker,
                        swedishText = line.text,
                        englishText = english,
                        showEnglish = showEnglish,
                        isScrubbed = isScrubbed,
                        isButtonDown = isScrubbed || isLatched,
                        isTranslationReady = hasReady,
                        buttonWidth = buttonWidth,
                        modifier = Modifier.onGloballyPositioned { coords ->
                            val parentTop = rootCoords?.positionInRoot()?.y ?: return@onGloballyPositioned
                            val top = coords.positionInRoot().y - parentTop
                            turnBounds[index] = top to (top + coords.size.height.toFloat())
                        },
                    )
                }
            }
        }

        // Right-column gesture lane for tap-to-latch and press-and-slide scrubbing.
        Box(
            Modifier
                .align(Alignment.TopEnd)
                .width(buttonWidth + trailingMargin + 8.dp)
                .fillMaxHeight()
                .pointerInput(lines, hasReady, isLoadingTranslations) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val startPos = down.position
                        val startTime = System.currentTimeMillis()
                        if (!hasReady && !isLoadingTranslations) {
                            onRequestTranslations()
                        }

                        var lastPos = startPos
                        if (startPos.y >= headerHeightPx) {
                            val hit = turnIndexNear(startPos.y)
                            if (hit != scrubbedIndex) {
                                if (hit != null) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                scrubbedIndex = hit
                            }
                        }

                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            lastPos = change.position
                            if (!change.pressed) break
                            change.consume()

                            val dy = abs(lastPos.y - startPos.y)
                            if (startPos.y < headerHeightPx && dy < tapSlopPx) continue

                            val hit = turnIndexNear(lastPos.y)
                            if (hit != scrubbedIndex) {
                                if (hit != null) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                scrubbedIndex = hit
                            }
                        }

                        val elapsed = System.currentTimeMillis() - startTime
                        val travel = hypot(lastPos.x - startPos.x, lastPos.y - startPos.y)
                        if (startPos.y < headerHeightPx && travel < tapSlopPx && elapsed < 300) {
                            if (latchedTurns.isNotEmpty()) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                latchedTurns = emptySet()
                            } else if (!hasReady) {
                                onRequestTranslations()
                            }
                        } else if (travel < tapSlopPx && elapsed < 280) {
                            val tapped = turnIndexNear(lastPos.y)
                            if (tapped != null) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                latchedTurns = if (tapped in latchedTurns) {
                                    latchedTurns - tapped
                                } else {
                                    latchedTurns + tapped
                                }
                            }
                        }
                        scrubbedIndex = null
                    }
                },
        )

        // Persistent top-right "EN" label + status LED.
        PersistentENHeader(
            isActive = hasAnyActive,
            isLoading = isLoadingTranslations && !hasReady,
            isReady = hasReady,
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(top = 4.dp, end = trailingMargin)
                .width(buttonWidth)
                .height(headerHeight)
                .clickable {
                    if (latchedTurns.isNotEmpty()) {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        latchedTurns = emptySet()
                    } else if (!hasReady) {
                        onRequestTranslations()
                    }
                },
        )
    }
}

@Composable
private fun DialogueTurnItem(
    speaker: String,
    swedishText: String,
    englishText: String?,
    showEnglish: Boolean,
    isScrubbed: Boolean,
    isButtonDown: Boolean,
    isTranslationReady: Boolean,
    buttonWidth: androidx.compose.ui.unit.Dp,
    modifier: Modifier = Modifier,
) {
    Column(modifier.fillMaxWidth()) {
        BasicText(
            speaker.uppercase(),
            style = RetroFont.label(11.sp, color = Retro.inkAccent),
            modifier = Modifier.padding(end = buttonWidth + 10.dp, bottom = 3.dp),
        )

        // Button is vertically centered strictly on the phrase text (excluding ANNA/ERIK).
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            val highlightAlpha by animateFloatAsState(
                targetValue = if (showEnglish) 1f else 0f,
                animationSpec = tween(150),
                label = "enHighlight",
            )
            val edgeColor = if (isScrubbed) Retro.amber else Retro.accent.copy(alpha = 0.75f)
            val startGlow = Retro.amber.copy(alpha = (if (isScrubbed) 0.09f else 0.06f) * highlightAlpha)
            val endGlow = Retro.amber.copy(alpha = (if (isScrubbed) 0.22f else 0.14f) * highlightAlpha)

            Box(
                Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(3.dp))
                    .background(Brush.horizontalGradient(listOf(startGlow, endGlow)))
                    .padding(vertical = if (showEnglish) 4.dp else 0.dp),
            ) {
                BasicText(
                    text = if (showEnglish && englishText != null) englishText else swedishText,
                    style = RetroFont.reading(15.sp, color = if (showEnglish) EnglishInk else Retro.ink),
                    modifier = Modifier.padding(end = 6.dp),
                )
                if (highlightAlpha > 0.01f) {
                    Box(
                        Modifier
                            .align(Alignment.CenterEnd)
                            .width(2.5.dp)
                            .fillMaxHeight()
                            .padding(vertical = 2.dp)
                            .background(edgeColor.copy(alpha = edgeColor.alpha * highlightAlpha), RoundedCornerShape(2.dp)),
                    )
                }
            }

            ReplicaTranslateButton(
                isDown = isButtonDown,
                isReady = isTranslationReady,
                modifier = Modifier.width(buttonWidth).height(38.dp),
            )
        }
    }
}

@Composable
private fun PersistentENHeader(
    isActive: Boolean,
    isLoading: Boolean,
    isReady: Boolean,
    modifier: Modifier = Modifier,
) {
    val pulse = if (isLoading) {
        val transition = rememberInfiniteTransition(label = "enPulse")
        transition.animateFloat(
            initialValue = 0.25f,
            targetValue = 0.95f,
            animationSpec = infiniteRepeatable(tween(850), RepeatMode.Reverse),
            label = "enLed",
        ).value
    } else {
        1f
    }

    val textColor by animateColorAsState(
        targetValue = when {
            isActive -> Retro.accent
            isReady -> Retro.ink.copy(alpha = 0.65f)
            else -> Retro.inkSoft.copy(alpha = 0.6f)
        },
        label = "enText",
    )
    val ledColor = when {
        isActive -> Retro.accent
        isLoading -> Retro.amber
        isReady -> Retro.ochre.copy(alpha = 0.6f)
        else -> Retro.inkSoft.copy(alpha = 0.3f)
    }

    Box(
        modifier.background(
            Brush.verticalGradient(
                0f to Retro.paper,
                0.72f to Retro.paper,
                1f to Retro.paper.copy(alpha = 0f),
            ),
        ),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            BasicText("EN", style = RetroFont.label(8.5.sp, color = textColor))
            Spacer(Modifier.height(3.dp))
            Canvas(Modifier.size(4.5.dp)) {
                drawCircle(ledColor.copy(alpha = ledColor.alpha * pulse))
            }
        }
    }
}

/**
 * Stealthy monochrome cream-ivory push-pad matching iOS `ReplicaTranslateButton`:
 * flush with delicate daylight bevel when unpressed, softly sunk when pressed/latched,
 * with two monochrome molded grip ribs in the center.
 */
@Composable
private fun ReplicaTranslateButton(
    isDown: Boolean,
    isReady: Boolean,
    modifier: Modifier = Modifier,
) {
    val downProgress by animateFloatAsState(
        targetValue = if (isDown) 1f else 0f,
        animationSpec = spring(dampingRatio = 0.86f, stiffness = 500f),
        label = "btnSink",
    )

    Canvas(modifier) {
        val r = 6.dp.toPx()
        val cr = CornerRadius(r, r)
        val alphaScale = if (isReady) 1f else 0.65f
        val inset = 0.5.dp.toPx()
        val rectSize = Size(size.width - inset * 2, size.height - inset * 2)
        val topLeft = Offset(inset, inset)

        if (downProgress > 0.5f) {
            // Sunk state: softer top-left occlusion shadow + gentle lower-right catchlight.
            drawRoundRect(
                color = Color.White.copy(alpha = 0.45f * alphaScale),
                topLeft = Offset(topLeft.x + 0.4.dp.toPx(), topLeft.y + 0.5.dp.toPx()),
                size = rectSize,
                cornerRadius = cr,
                style = Stroke(0.7.dp.toPx()),
            )
            drawRoundRect(
                brush = Brush.linearGradient(
                    colors = listOf(
                        Color(0xFFDFD4BA).copy(alpha = alphaScale),
                        Color(0xFFE6DBC4).copy(alpha = alphaScale),
                    ),
                    start = Offset.Zero,
                    end = Offset(size.width, size.height),
                ),
                topLeft = topLeft,
                size = rectSize,
                cornerRadius = cr,
            )
            drawRoundRect(
                brush = Brush.linearGradient(
                    colors = listOf(
                        Color(0xFF706347).copy(alpha = 0.18f * alphaScale),
                        Color(0xFF706347).copy(alpha = 0.04f * alphaScale),
                        Color.Transparent,
                    ),
                    start = Offset.Zero,
                    end = Offset(size.width * 0.65f, size.height * 0.65f),
                ),
                topLeft = topLeft,
                size = rectSize,
                cornerRadius = cr,
            )
            drawRoundRect(
                brush = Brush.linearGradient(
                    colors = listOf(
                        Color(0xFF7A6E52).copy(alpha = 0.30f * alphaScale),
                        Color(0xFF7A6E52).copy(alpha = 0.08f * alphaScale),
                        Color.White.copy(alpha = 0.38f * alphaScale),
                    ),
                    start = Offset.Zero,
                    end = Offset(size.width, size.height),
                ),
                topLeft = topLeft,
                size = rectSize,
                cornerRadius = cr,
                style = Stroke(0.95.dp.toPx()),
            )
        } else {
            // Flush unpressed state: soft ambient shadow + matte cream-ivory daylight gradient.
            drawRoundRect(
                color = Color(0xFF7A6E4F).copy(alpha = 0.11f * alphaScale),
                topLeft = Offset(topLeft.x + 0.6.dp.toPx(), topLeft.y + 0.9.dp.toPx()),
                size = rectSize,
                cornerRadius = cr,
            )
            drawRoundRect(
                brush = Brush.linearGradient(
                    colors = listOf(
                        Color(0xFFEDE6CF).copy(alpha = alphaScale),
                        Color(0xFFE6DBC2).copy(alpha = alphaScale),
                    ),
                    start = Offset.Zero,
                    end = Offset(size.width, size.height),
                ),
                topLeft = topLeft,
                size = rectSize,
                cornerRadius = cr,
            )
            drawRoundRect(
                brush = Brush.linearGradient(
                    colors = listOf(
                        Color.White.copy(alpha = 0.52f * alphaScale),
                        Color(0xFFCCC2A3).copy(alpha = 0.28f * alphaScale),
                        Color(0xFFADA180).copy(alpha = 0.32f * alphaScale),
                    ),
                    start = Offset.Zero,
                    end = Offset(size.width, size.height),
                ),
                topLeft = topLeft,
                size = rectSize,
                cornerRadius = cr,
                style = Stroke(0.75.dp.toPx()),
            )
        }

        // Two monochrome molded grip ribs in the center.
        val ribW = 11.5.dp.toPx()
        val ribH = 1.8.dp.toPx()
        val ribGap = 3.5.dp.toPx()
        val shiftX = 0.25.dp.toPx() * downProgress
        val shiftY = 1.0.dp.toPx() * downProgress
        val cx = size.width / 2f + shiftX
        val cy = size.height / 2f + shiftY
        val ribYs = listOf(cy - ribGap / 2f - ribH / 2f, cy + ribGap / 2f + ribH / 2f)
        val ribCr = CornerRadius(ribH / 2f, ribH / 2f)

        ribYs.forEach { ry ->
            val rx = cx - ribW / 2f
            // Soft underside shadow.
            drawRoundRect(
                color = Color(0xFF7A6E4F).copy(alpha = (if (isDown) 0.16f else 0.19f) * alphaScale),
                topLeft = Offset(rx + 0.2.dp.toPx(), ry - ribH / 2f + 0.85.dp.toPx()),
                size = Size(ribW, ribH),
                cornerRadius = ribCr,
            )
            // Raised monochrome cream-ivory ridge.
            drawRoundRect(
                brush = Brush.verticalGradient(
                    colors = if (isDown) {
                        listOf(
                            Color(0xFFEBE3CC).copy(alpha = alphaScale),
                            Color(0xFFD4C9B0).copy(alpha = alphaScale),
                        )
                    } else {
                        listOf(
                            Color(0xFFF5F0DE).copy(alpha = alphaScale),
                            Color(0xFFDED4BA).copy(alpha = alphaScale),
                        )
                    },
                    startY = ry - ribH / 2f,
                    endY = ry + ribH / 2f,
                ),
                topLeft = Offset(rx, ry - ribH / 2f),
                size = Size(ribW, ribH),
                cornerRadius = ribCr,
            )
        }
    }
}

/**
 * Compact inline stealthy matte cream-ivory `EN` pad placed on the right end
 * of a `Fråga N:` header line so zero horizontal text width is lost.
 */
@Composable
fun InlineENPad(
    isActive: Boolean,
    isReady: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current
    val downProgress by animateFloatAsState(
        targetValue = if (isActive) 1f else 0f,
        animationSpec = spring(dampingRatio = 0.86f, stiffness = 500f),
        label = "inlineEnSink",
    )
    Box(
        modifier
            .width(34.dp)
            .height(22.dp)
            .clickable {
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                onClick()
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val r = 5.dp.toPx()
            val cr = CornerRadius(r, r)
            val alphaScale = if (isReady) 1f else 0.55f
            val inset = 0.5.dp.toPx()
            val rectSize = Size(size.width - inset * 2, size.height - inset * 2)
            val topLeft = Offset(inset, inset)

            if (downProgress > 0.5f) {
                drawRoundRect(
                    color = Color.White.copy(alpha = 0.45f * alphaScale),
                    topLeft = Offset(topLeft.x + 0.4.dp.toPx(), topLeft.y + 0.5.dp.toPx()),
                    size = rectSize,
                    cornerRadius = cr,
                    style = Stroke(0.65.dp.toPx()),
                )
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color(0xFFDFD4BA).copy(alpha = alphaScale),
                            Color(0xFFE6DBC4).copy(alpha = alphaScale),
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width, size.height),
                    ),
                    topLeft = topLeft,
                    size = rectSize,
                    cornerRadius = cr,
                )
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color(0xFF706347).copy(alpha = 0.18f * alphaScale),
                            Color(0xFF706347).copy(alpha = 0.04f * alphaScale),
                            Color.Transparent,
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width * 0.65f, size.height * 0.65f),
                    ),
                    topLeft = topLeft,
                    size = rectSize,
                    cornerRadius = cr,
                )
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color(0xFF7A6E52).copy(alpha = 0.30f * alphaScale),
                            Color(0xFF7A6E52).copy(alpha = 0.08f * alphaScale),
                            Color.White.copy(alpha = 0.38f * alphaScale),
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width, size.height),
                    ),
                    topLeft = topLeft,
                    size = rectSize,
                    cornerRadius = cr,
                    style = Stroke(0.9.dp.toPx()),
                )
            } else {
                drawRoundRect(
                    color = Color(0xFF7A6E4F).copy(alpha = 0.11f * alphaScale),
                    topLeft = Offset(topLeft.x + 0.5.dp.toPx(), topLeft.y + 0.75.dp.toPx()),
                    size = rectSize,
                    cornerRadius = cr,
                )
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color(0xFFEDE6CF).copy(alpha = alphaScale),
                            Color(0xFFE6DBC2).copy(alpha = alphaScale),
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width, size.height),
                    ),
                    topLeft = topLeft,
                    size = rectSize,
                    cornerRadius = cr,
                )
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color.White.copy(alpha = 0.52f * alphaScale),
                            Color(0xFFCCC2A3).copy(alpha = 0.28f * alphaScale),
                            Color(0xFFADA180).copy(alpha = 0.32f * alphaScale),
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width, size.height),
                    ),
                    topLeft = topLeft,
                    size = rectSize,
                    cornerRadius = cr,
                    style = Stroke(0.75.dp.toPx()),
                )
            }
        }
        BasicText(
            "EN",
            style = RetroFont.label(
                9.5.sp,
                color = if (isActive) Retro.accent else Retro.ink.copy(alpha = if (isReady) 0.62f else 0.35f),
            ),
            modifier = Modifier.padding(top = if (isActive) 1.dp else 0.dp),
        )
    }
}

/** Warm amber decoder wash strictly behind translated comprehension question text. */
@Composable
fun QuestionTranslationHighlightBox(
    isActive: Boolean,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val highlightAlpha by animateFloatAsState(
        targetValue = if (isActive) 1f else 0f,
        animationSpec = tween(150),
        label = "qHighlight",
    )
    Box(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(3.dp))
            .background(
                Brush.horizontalGradient(
                    listOf(
                        Retro.amber.copy(alpha = 0.06f * highlightAlpha),
                        Retro.amber.copy(alpha = 0.16f * highlightAlpha),
                    ),
                ),
            )
            .padding(vertical = if (isActive) 4.dp else 0.dp),
    ) {
        Box(Modifier.fillMaxWidth().padding(end = 6.dp)) {
            content()
        }
        if (highlightAlpha > 0.01f) {
            Box(
                Modifier
                    .align(Alignment.CenterEnd)
                    .width(2.5.dp)
                    .fillMaxHeight()
                    .padding(vertical = 2.dp)
                    .background(Retro.accent.copy(alpha = 0.75f * highlightAlpha), RoundedCornerShape(2.dp)),
            )
        }
    }
}

data class SplitComprehensionQuestion(
    val leadingText: String,
    val label: String,
    val questionIndex: Int,
    val questionText: String,
    val trailingText: String,
)

private val QUESTION_LABEL_REGEX = Regex("""(?:\*\*)?(Fråga (\d+):)(?:\*\*)?[ \t\r\n]*""")

fun splitComprehensionQuestionBlock(content: String): SplitComprehensionQuestion? {
    val match = QUESTION_LABEL_REGEX.find(content) ?: return null
    val number = match.groupValues[2].toIntOrNull() ?: return null
    if (number < 1) return null
    val leading = content.substring(0, match.range.first).trim()
    val after = content.substring(match.range.last + 1).trim()
    if (after.isEmpty()) return null
    val breakIdx = after.indexOf("\n\n")
    val questionBody = if (breakIdx >= 0) after.substring(0, breakIdx).trim() else after
    val trailing = if (breakIdx >= 0) after.substring(breakIdx + 2).trim() else ""
    return SplitComprehensionQuestion(
        leadingText = leading,
        label = match.groupValues[1],
        questionIndex = number - 1,
        questionText = questionBody,
        trailingText = trailing,
    )
}
