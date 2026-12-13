package se.jaha.android.ui.theme

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Digits on readouts, counters and screens (iOS `RetroFont.digits`: SF Mono semibold). */
fun digitsStyle(size: TextUnit, color: Color = Retro.amber) = TextStyle(
    fontFamily = RetroFont.monoFamily,
    fontWeight = FontWeight.SemiBold,
    fontSize = size,
    color = color,
    textAlign = TextAlign.Center,
)

/** Soft halo behind lit elements (amber glow). */
fun Modifier.glow(color: Color, radius: Dp, enabled: Boolean = true): Modifier =
    if (!enabled) this else drawBehind {
        val r = radius.toPx()
        drawCircle(
            Brush.radialGradient(listOf(color.copy(alpha = 0.55f), Color.Transparent), center = center, radius = size.minDimension / 2 + r),
            radius = size.minDimension / 2 + r,
        )
    }

/**
 * Near-black inset cut into the faceplate, with steel screws in the corners
 * (iOS `RetroRecess`). Apply before padding the content.
 */
fun Modifier.retroRecess(cornerRadius: Dp = 10.dp, screws: Boolean = true): Modifier = drawWithContent {
    val radius = CornerRadius(cornerRadius.toPx())
    // Lower lip of the cut catching the light.
    drawRoundRect(Color.White.copy(alpha = 0.10f), topLeft = Offset(0f, 1.dp.toPx()), size = size, cornerRadius = radius, style = Stroke(1.dp.toPx()))
    drawRoundRect(Retro.inset, size = size, cornerRadius = radius)
    // Inner shadow from the top edge.
    drawRoundRect(
        Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.75f), 0.08f to Color.Black.copy(alpha = 0.2f), 0.2f to Color.Transparent),
        size = size,
        cornerRadius = radius,
    )
    drawContent()
    if (screws) {
        val inset = 8.dp.toPx()
        listOf(
            Offset(inset, inset), Offset(size.width - inset, inset),
            Offset(inset, size.height - inset), Offset(size.width - inset, size.height - inset),
        ).forEach { drawSteelScrew(it) }
    }
    drawRoundRect(Color.Black.copy(alpha = 0.7f), size = size, cornerRadius = radius, style = Stroke(1.dp.toPx()))
}

private fun DrawScope.drawSteelScrew(center: Offset) {
    val r = 3.dp.toPx()
    drawCircle(
        Brush.radialGradient(listOf(Color(0.55f, 0.55f, 0.55f), Color(0.22f, 0.22f, 0.22f)), center = center - Offset(r, r), radius = r * 2.4f),
        radius = r,
        center = center,
    )
    rotate(-30f, pivot = center) {
        drawLine(Color.Black.copy(alpha = 0.6f), center - Offset(r * 0.75f, 0f), center + Offset(r * 0.75f, 0f), strokeWidth = 1.dp.toPx())
    }
}

/** Shallow pocket in the faceplate (level strip): half as deep as a recess. */
fun Modifier.retroPocket(cornerRadius: Dp = 10.dp): Modifier = drawBehind {
    val radius = CornerRadius(cornerRadius.toPx())
    drawRoundRect(Color.White.copy(alpha = 0.06f), topLeft = Offset(0f, 1.dp.toPx()), size = size, cornerRadius = radius, style = Stroke(1.dp.toPx()))
    drawRoundRect(Color.Black.copy(alpha = 0.22f), size = size, cornerRadius = radius)
    drawRoundRect(
        Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.45f), 0.15f to Color.Transparent),
        size = size,
        cornerRadius = radius,
    )
    drawRoundRect(Color.Black.copy(alpha = 0.4f), size = size, cornerRadius = radius, style = Stroke(1.dp.toPx()))
}

/** A line cut into the faceplate: a dark groove over a lit lower lip. */
@Composable
fun EngravedRule(modifier: Modifier = Modifier) {
    Column(modifier) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Black.copy(alpha = 0.55f)))
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.07f)))
    }
}

/** Small amber count on a dark window, e.g. 5/7 or KLAR. */
@Composable
fun AmberReadout(text: String, modifier: Modifier = Modifier, size: TextUnit = 11.sp) {
    val shape = RoundedCornerShape(3.dp)
    BasicText(
        text,
        style = digitsStyle(size),
        maxLines = 1,
        modifier = modifier
            .background(Color.Black, shape)
            .border(1.dp, Color.White.copy(alpha = 0.08f), shape)
            .padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

/** Odometer-style digit wheels with an optional printed prefix (iOS `CounterWheels`). */
@Composable
fun CounterWheels(
    digits: String,
    modifier: Modifier = Modifier,
    size: Dp = 24.dp,
    prefix: String? = null,
    highlighted: Set<Int>? = null,
) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (prefix != null) {
            BasicText(prefix, style = RetroFont.label((size.value * 0.5f).sp, color = Retro.labelOnDarkSoft))
        }
        val window = RoundedCornerShape(4.dp)
        Row(
            Modifier
                .background(Color.Black, window)
                .border(1.dp, Color.White.copy(alpha = 0.1f), window)
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            digits.forEachIndexed { index, digit ->
                Box(
                    Modifier
                        .size(width = size, height = size * 1.3f)
                        .background(
                            Brush.verticalGradient(listOf(Color(0.02f, 0.02f, 0.02f), Color(0.09f, 0.09f, 0.09f), Color(0.02f, 0.02f, 0.02f))),
                            RoundedCornerShape(2.dp),
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    val lit = highlighted == null || index in highlighted
                    BasicText(digit.toString(), style = digitsStyle((size.value * 0.74f).sp, if (lit) Retro.amber else Retro.amber.copy(alpha = 0.25f)))
                }
            }
        }
    }
}

/** Small bone plate with the course level. */
@Composable
fun LevelTag(level: String, modifier: Modifier = Modifier, size: TextUnit = 10.sp) {
    BasicText(
        level,
        style = RetroFont.label(size, color = Retro.ink),
        modifier = modifier
            .background(Retro.bone, RoundedCornerShape(2.dp))
            .padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

/** Bat-handle toggle switch in a dark slot; up when folded. */
@Composable
fun ToggleLever(isUp: Boolean, modifier: Modifier = Modifier) {
    Canvas(modifier.size(width = 14.dp, height = 28.dp)) {
        val slotWidth = 12.dp.toPx()
        val slotHeight = 26.dp.toPx()
        val slotTopLeft = Offset((size.width - slotWidth) / 2, (size.height - slotHeight) / 2)
        drawRoundRect(Color.White.copy(alpha = 0.1f), topLeft = slotTopLeft + Offset(0f, 0.5.dp.toPx()), size = Size(slotWidth, slotHeight), cornerRadius = CornerRadius(slotWidth / 2), style = Stroke(1.dp.toPx()))
        drawRoundRect(Color.Black, topLeft = slotTopLeft, size = Size(slotWidth, slotHeight), cornerRadius = CornerRadius(slotWidth / 2))
        val knob = Offset(size.width / 2, size.height / 2 + (if (isUp) -6 else 6).dp.toPx())
        val r = 5.5.dp.toPx()
        drawCircle(Color.Black.copy(alpha = 0.6f), radius = r, center = knob + Offset(0f, 1.5.dp.toPx()))
        drawCircle(
            Brush.radialGradient(
                listOf(lerp(Retro.bone, Color.White, 0.35f), Retro.bone, lerp(Retro.bone, Color.Black, 0.45f)),
                center = knob - Offset(r * 0.3f, r * 0.4f),
                radius = r * 1.5f,
            ),
            radius = r,
            center = knob,
        )
    }
}

enum class LampState { Done, Active, Ahead }

private val activeLamp = lerp(Retro.accent, Retro.amber, 0.35f)

fun LampState.color(): Color? = when (this) {
    LampState.Done -> Retro.amber
    LampState.Active -> activeLamp
    LampState.Ahead -> null
}

/** Status lamp: amber done, rust-amber current, dark ahead. */
@Composable
fun Lamp(state: LampState, modifier: Modifier = Modifier, size: Dp = 6.dp) {
    val color = state.color()
    Canvas(modifier.size(size).glow(color ?: Color.Transparent, 3.dp, enabled = color != null)) {
        drawCircle(color ?: Color(0.16f, 0.16f, 0.16f))
        drawCircle(Color.Black.copy(alpha = 0.6f), style = Stroke(1.dp.toPx()))
    }
}

/** Speaking-practice mark: a small head with sound waves, lit amber once done. */
@Composable
fun SpeakingMark(isLit: Boolean, modifier: Modifier = Modifier, size: Dp = 8.dp) {
    val color = if (isLit) Retro.amber else Color(0.32f, 0.32f, 0.32f)
    Canvas(modifier.size(size).glow(Retro.amber, 3.dp, enabled = isLit)) {
        val w = this.size.width
        val h = this.size.height
        drawCircle(color, radius = w * 0.17f, center = Offset(w * 0.3f, h * 0.3f))
        val body = Path().apply {
            moveTo(w * 0.05f, h)
            quadraticTo(w * 0.3f, h * 0.45f, w * 0.55f, h)
            close()
        }
        drawPath(body, color)
        val stroke = Stroke(w * 0.09f)
        drawArc(color, -45f, 90f, useCenter = false, topLeft = Offset(w * 0.45f, h * 0.15f), size = Size(w * 0.3f, h * 0.35f), style = stroke)
        drawArc(color, -45f, 90f, useCenter = false, topLeft = Offset(w * 0.5f, h * 0.02f), size = Size(w * 0.48f, h * 0.6f), style = stroke)
    }
}

/** Arrow glyph for keys (up or down), drawn so it never depends on a font. */
@Composable
fun ArrowGlyph(up: Boolean, color: Color, modifier: Modifier = Modifier, size: Dp = 20.dp) {
    Canvas(modifier.size(size)) {
        val w = this.size.width
        val h = this.size.height
        val stroke = Stroke(width = w * 0.13f, cap = androidx.compose.ui.graphics.StrokeCap.Round, join = androidx.compose.ui.graphics.StrokeJoin.Round)
        val tipY = if (up) h * 0.15f else h * 0.85f
        val baseY = if (up) h * 0.85f else h * 0.15f
        val wingY = if (up) h * 0.45f else h * 0.55f
        drawLine(color, Offset(w / 2, baseY), Offset(w / 2, tipY), strokeWidth = stroke.width, cap = stroke.cap)
        drawPath(
            Path().apply {
                moveTo(w * 0.2f, wingY)
                lineTo(w / 2, tipY)
                lineTo(w * 0.8f, wingY)
            },
            color,
            style = stroke,
        )
    }
}


/** Engraved brass plate with a screw at each end (iOS `BrassPlateLabel`). */
@androidx.compose.runtime.Composable
fun BrassPlateLabel(text: String, modifier: Modifier = Modifier, size: TextUnit = 15.sp, height: Dp = 38.dp) {
    val shape = androidx.compose.foundation.shape.RoundedCornerShape(3.dp)
    androidx.compose.foundation.layout.Box(
        modifier
            .height(height)
            .shadow(3.dp, shape, clip = false)
            .background(Brush.verticalGradient(listOf(Color(0.86f, 0.74f, 0.45f), Retro.brass, Color(0.55f, 0.44f, 0.25f))), shape)
            .drawBehind {
                drawRect(Color.Black.copy(alpha = 0.35f), style = Stroke(1.dp.toPx()))
                val r = this.size.height * 0.13f
                val y = this.size.height / 2
                listOf(Offset(this.size.height * 0.4f, y), Offset(this.size.width - this.size.height * 0.4f, y)).forEach { c ->
                    drawCircle(Retro.brassDark, r, c)
                    drawLine(Color.Black.copy(alpha = 0.5f), Offset(c.x - r * 0.7f, c.y), Offset(c.x + r * 0.7f, c.y), r * 0.3f)
                }
            }
            .padding(horizontal = height * 0.85f),
        contentAlignment = androidx.compose.ui.Alignment.Center,
    ) {
        androidx.compose.foundation.text.BasicText(
            text,
            style = RetroFont.label(size, color = Retro.walnutDeep.copy(alpha = 0.85f)).copy(letterSpacing = if (size.value > 12) 2.sp else 1.2.sp),
            maxLines = 1,
        )
    }
}
