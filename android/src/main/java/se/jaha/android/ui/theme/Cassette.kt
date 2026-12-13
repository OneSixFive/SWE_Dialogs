package se.jaha.android.ui.theme

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import se.jaha.android.R
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/** Geometry of the `cassette_body` artwork (iOS `CassetteBody`), in source pixels. */
private object CassetteArt {
    const val W = 675f
    const val H = 415f
    const val INSERTED_H = 292f
    const val LABEL_X = 51f
    const val LABEL_Y = 47f
    const val LABEL_W = 569f
    const val LABEL_H = 82f
    val hubs = listOf(Offset(198.5f, 203.5f), Offset(477f, 204f))
    const val HUB_D = 100f
    // Reel band seen through a deck lid.
    const val BAND_X = 118f
    const val BAND_Y = 142f
    const val BAND_W = 440f
    const val BAND_H = 124f
}

/**
 * Compact cassette with a printed label and drawn reel hubs that turn while
 * [isPlaying] (iOS `CassetteView`). Fills the width it is given;
 * [isInserted] hides the lower edge in a deck slot.
 */
@Composable
fun CassetteView(isPlaying: Boolean, modifier: Modifier = Modifier, label: String = "Jaha", isInserted: Boolean = false) {
    val visibleH = if (isInserted) CassetteArt.INSERTED_H else CassetteArt.H
    BoxWithConstraints(
        modifier
            .aspectRatio(CassetteArt.W / visibleH)
            .shadow(3.dp, RoundedCornerShape(6.dp), clip = false)
            .clipToBounds(),
    ) {
        val scale = maxWidth / CassetteArt.W // Dp per source pixel
        Image(
            painterResource(R.drawable.cassette_body),
            contentDescription = null,
            contentScale = ContentScale.FillBounds,
            modifier = Modifier.wrapContentSize(Alignment.TopStart, unbounded = true).requiredSize(scale * CassetteArt.W, scale * CassetteArt.H),
        )
        val labelHeight = scale * CassetteArt.LABEL_H
        val fontSize = with(LocalDensity.current) { (labelHeight * 0.34f).toSp() }
        Box(
            Modifier
                .offset(scale * CassetteArt.LABEL_X, scale * CassetteArt.LABEL_Y)
                .size(scale * CassetteArt.LABEL_W, labelHeight),
            contentAlignment = Alignment.Center,
        ) {
            BasicText(
                label.uppercase(),
                style = digitsStyle(fontSize, Retro.ink.copy(alpha = 0.85f)).copy(textAlign = TextAlign.Center, letterSpacing = with(LocalDensity.current) { 1.dp.toSp() }),
                maxLines = 1,
            )
        }
        CassetteArt.hubs.forEach { centre ->
            CassetteHub(
                isTurning = isPlaying,
                diameter = scale * CassetteArt.HUB_D,
                modifier = Modifier.offset(scale * (centre.x - CassetteArt.HUB_D / 2), scale * (centre.y - CassetteArt.HUB_D / 2)),
            )
        }
        if (isInserted) {
            // Lip of the deck slot the cassette slides into.
            Box(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(8.dp)
                    .background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.9f), Color(0.12f, 0.12f, 0.12f)))),
            )
        }
    }
}

/**
 * Narrow window onto the cassette's reels through a smoked deck lid
 * (iOS `CassetteReelWindow`).
 */
@Composable
fun CassetteReelWindow(isPlaying: Boolean, modifier: Modifier = Modifier, width: Dp = 104.dp) {
    val scale = width / CassetteArt.BAND_W
    val shape = RoundedCornerShape(4.dp)
    Box(
        modifier
            .size(width, scale * CassetteArt.BAND_H)
            .clip(shape),
    ) {
        Box(Modifier.offset(-scale * CassetteArt.BAND_X, -scale * CassetteArt.BAND_Y)) {
            Image(
                painterResource(R.drawable.cassette_body),
                contentDescription = null,
                contentScale = ContentScale.FillBounds,
                modifier = Modifier.wrapContentSize(Alignment.TopStart, unbounded = true).requiredSize(scale * CassetteArt.W, scale * CassetteArt.H),
            )
            CassetteArt.hubs.forEach { centre ->
                CassetteHub(
                    isTurning = isPlaying,
                    diameter = scale * CassetteArt.HUB_D,
                    modifier = Modifier.offset(scale * (centre.x - CassetteArt.HUB_D / 2), scale * (centre.y - CassetteArt.HUB_D / 2)),
                )
            }
        }
        // Smoked lid with a glint across the top.
        Box(
            Modifier
                .size(width, scale * CassetteArt.BAND_H)
                .background(Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.1f), Color.Black.copy(alpha = 0.15f), Color.Black.copy(alpha = 0.3f))))
                .border(1.5.dp, Color.Black.copy(alpha = 0.8f), shape),
        )
    }
}

/**
 * Reel hub drawn as a true circle (iOS `CassetteHub`): bone ring, inner
 * radius 0.33·d, six inward teeth. Only the ring and teeth turn (140°/s); the
 * lighting and outlines stay still.
 */
@Composable
fun CassetteHub(isTurning: Boolean, diameter: Dp, modifier: Modifier = Modifier) {
    val transition = rememberInfiniteTransition(label = "hub")
    val turn by transition.animateFloat(
        0f,
        360f,
        infiniteRepeatable(tween(durationMillis = (360f / 140f * 1000).toInt(), easing = LinearEasing)),
        label = "hubTurn",
    )
    val angle = if (isTurning) turn else 0f
    Canvas(modifier.size(diameter)) {
        val d = min(size.width, size.height)
        val c = Offset(size.width / 2, size.height / 2)
        val outer = d / 2
        val inner = d * HUB_INNER
        rotate(angle, c) {
            drawPath(ringPath(c, outer, inner), Retro.bone)
            drawPath(teethPath(c, outer, inner), Retro.bone)
        }
        // Fixed lighting from the top left.
        drawPath(
            ringPath(c, outer, inner),
            Brush.linearGradient(
                listOf(Color.White.copy(alpha = 0.35f), Color.Transparent, Color.Black.copy(alpha = 0.28f)),
                start = Offset(0f, 0f),
                end = Offset(size.width, size.height),
            ),
        )
        val outerStroke = maxOf(d * 0.025f, 0.5f)
        drawCircle(Color.Black.copy(alpha = 0.35f), outer - outerStroke / 2, c, style = Stroke(outerStroke))
        val innerStroke = maxOf(d * 0.02f, 0.5f)
        drawCircle(Color.Black.copy(alpha = 0.25f), inner + innerStroke / 2, c, style = Stroke(innerStroke))
    }
}

private const val HUB_INNER = 0.33f
private const val TOOTH_LENGTH = 0.065f
private const val TOOTH_WIDTH = 0.085f

private fun ringPath(c: Offset, outer: Float, inner: Float) = Path().apply {
    fillType = PathFillType.EvenOdd
    addOval(androidx.compose.ui.geometry.Rect(c, outer))
    addOval(androidx.compose.ui.geometry.Rect(c, inner))
}

private fun teethPath(c: Offset, outer: Float, inner: Float) = Path().apply {
    val length = outer * 2 * TOOTH_LENGTH
    val half = outer * TOOTH_WIDTH
    val rootX = inner + outer * 0.02f
    val tipX = inner - length
    val local = listOf(Offset(rootX, -half), Offset(rootX, half), Offset(tipX, half), Offset(tipX, -half))
    for (index in 0 until 6) {
        val a = index * Math.PI / 3
        val cs = cos(a).toFloat()
        val sn = sin(a).toFloat()
        local.forEachIndexed { i, p ->
            val x = c.x + p.x * cs - p.y * sn
            val y = c.y + p.x * sn + p.y * cs
            if (i == 0) moveTo(x, y) else lineTo(x, y)
        }
        close()
    }
}
