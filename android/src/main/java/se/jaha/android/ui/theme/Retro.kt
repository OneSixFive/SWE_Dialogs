package se.jaha.android.ui.theme

import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.border
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.res.imageResource
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.R

/** Colour tokens, copied from iOS `Retro` in RetroTheme.swift. */
object Retro {
    val faceplate = Color(0.24f, 0.235f, 0.22f)
    val inset = Color(0.075f, 0.07f, 0.065f)
    val walnutDeep = Color(0.13f, 0.075f, 0.045f)
    val walnut = Color(0.24f, 0.14f, 0.08f)
    val walnutLight = Color(0.36f, 0.23f, 0.13f)
    val brass = Color(0.64f, 0.53f, 0.34f)
    val brassDark = Color(0.40f, 0.32f, 0.19f)
    /** Rust: the one thing to press (current lesson, play, active tab, talk). */
    val accent = Color(0.55f, 0.22f, 0.15f)
    val ochre = Color(0.62f, 0.50f, 0.29f)
    val olive = Color(0.29f, 0.30f, 0.21f)
    val bone = Color(0.77f, 0.73f, 0.64f)
    val graphiteKey = Color(0.29f, 0.285f, 0.27f)
    val paper = Color(0.92f, 0.89f, 0.82f)
    val paperShade = Color(0.82f, 0.78f, 0.69f)
    val ink = Color(0.17f, 0.14f, 0.12f)
    val inkSoft = ink.copy(alpha = 0.55f)
    val inkAccent = Color(0.62f, 0.23f, 0.13f)
    val pencilRed = Color(0.72f, 0.17f, 0.13f)
    val crt = Color(0.06f, 0.05f, 0.04f)
    val amber = Color(1.0f, 0.68f, 0.26f)
    val labelOnDark = Color(0.80f, 0.77f, 0.71f)
    val labelOnDarkSoft = labelOnDark.copy(alpha = 0.55f)
}

/**
 * Font tokens. iOS uses American Typewriter (Apple-only) for labels; Courier
 * Prime (OFL) stands in here until the licensed faces (bead svenska-x4s) land.
 * Reading text is JetBrains Mono (SF Mono stand-in) and follows the user's font scale.
 */
object RetroFont {
    val labelFamily = FontFamily(
        Font(R.font.courier_prime_regular, FontWeight.Normal),
        Font(R.font.courier_prime_bold, FontWeight.Bold),
    )

    fun label(size: TextUnit = 13.sp, weight: FontWeight = FontWeight.Bold, color: Color = Retro.labelOnDark) =
        TextStyle(fontFamily = labelFamily, fontWeight = weight, fontSize = size, letterSpacing = 0.8.sp, color = color)

    fun wordmark(size: TextUnit) =
        TextStyle(fontFamily = labelFamily, fontWeight = FontWeight.Bold, fontSize = size, color = Retro.labelOnDark)

    /** iOS SF Mono stand-in (JetBrains Mono, OFL): reading text, readouts, digits. */
    val monoFamily = FontFamily(
        Font(R.font.jetbrains_mono_regular, FontWeight.Normal),
        Font(R.font.jetbrains_mono_semibold, FontWeight.SemiBold),
    )

    fun reading(size: TextUnit = 16.sp, color: Color = Retro.ink) =
        TextStyle(fontFamily = monoFamily, fontSize = size, color = color)
}

@Composable
private fun tileBrush(id: Int): ShaderBrush {
    val image: ImageBitmap = ImageBitmap.imageResource(id)
    return remember(image) { ShaderBrush(ImageShader(image, TileMode.Repeated, TileMode.Repeated)) }
}

/** Graphite painted-metal faceplate (seamless tile), lit softly from the top left. */
@Composable
fun Modifier.faceplateBackground(): Modifier {
    val tile = tileBrush(R.drawable.faceplate)
    return this
        .background(tile)
        .drawBehind {
            drawRect(
                Brush.radialGradient(
                    0f to Color.White.copy(alpha = 0.05f),
                    0.5f to Color.Transparent,
                    1f to Color.Black.copy(alpha = 0.3f),
                    center = Offset.Zero,
                    radius = 900.dp.toPx(),
                ),
            )
        }
}

/** Smoked walnut (seamless tile) for the key ledge; [shade] darkens it further. */
@Composable
fun Modifier.woodBackground(shade: Float = 0f): Modifier {
    val tile = tileBrush(R.drawable.wood_walnut)
    return this.background(tile).background(Color.Black.copy(alpha = 0.3f + shade))
}

enum class RetroKeyTint(val face: Color, val label: Color) {
    Accent(Retro.accent, Retro.paper),
    Olive(Retro.olive, Retro.labelOnDark),
    Bone(Retro.bone, Retro.ink),
    Graphite(Retro.graphiteKey, Retro.labelOnDark),
    Dark(Color(0.13f, 0.13f, 0.13f), Retro.labelOnDark),
}

/**
 * Chunky calculator-style keycap (iOS `RetroKeyStyle`): matte cap over a darker
 * side wall; pressed or latched keys sink by their edge height.
 */
@Composable
fun RetroKey(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tint: RetroKeyTint = RetroKeyTint.Bone,
    latched: Boolean = false,
    enabled: Boolean = true,
    height: Dp = 46.dp,
    titleSize: TextUnit = 13.sp,
    cornerRadius: Dp = 6.dp,
    visuallyEnabled: Boolean = enabled,
    onLongClick: (() -> Unit)? = null,
) {
    RetroKeyFrame(onClick, modifier, tint, latched, enabled, height, cornerRadius, onLongClick = onLongClick, visuallyEnabled = visuallyEnabled) {
        BasicText(
            text = title.uppercase(),
            style = RetroFont.label(titleSize, color = tint.label).copy(textAlign = TextAlign.Center),
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 6.dp),
        )
    }
}

@Composable
fun RetroKeyFrame(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tint: RetroKeyTint = RetroKeyTint.Bone,
    latched: Boolean = false,
    enabled: Boolean = true,
    height: Dp = 46.dp,
    cornerRadius: Dp = 6.dp,
    edge: Dp = 4.dp,
    onLongClick: (() -> Unit)? = null,
    visuallyEnabled: Boolean = enabled,
    content: @Composable BoxScope.() -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val down = pressed || latched
    val shape = RoundedCornerShape(cornerRadius)
    val capHeight = height - edge
    Box(
        modifier
            .height(height)
            .alpha(if (visuallyEnabled) 1f else 0.5f)
            .semantics { if (latched) selected = true }
            .combinedClickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                role = Role.Button,
                onLongClick = onLongClick,
                onClick = onClick,
            ),
    ) {
        // Side wall, darker toward the base, with the gap to the panel around it.
        Box(
            Modifier
                .fillMaxWidth()
                .height(capHeight)
                .offset(y = edge)
                .shadow(if (down) 1.dp else 4.dp, shape, clip = false)
                .background(
                    Brush.verticalGradient(listOf(lerp(tint.face, Color.Black, 0.38f), lerp(tint.face, Color.Black, 0.6f))),
                    shape,
                )
                .border(1.5.dp, Color.Black.copy(alpha = 0.55f), shape),
        )
        // Cap: bevel light top-left, faint sheen across the face.
        Box(
            Modifier
                .fillMaxWidth()
                .height(capHeight)
                .offset(y = if (down) edge - 1.dp else 0.dp)
                .background(tint.face, shape)
                .background(
                    Brush.linearGradient(
                        listOf(Color.White.copy(alpha = 0.12f), Color.Transparent, Color.Black.copy(alpha = 0.06f)),
                    ),
                    shape,
                )
                .border(
                    1.dp,
                    Brush.linearGradient(listOf(Color.White.copy(alpha = 0.35f), Color.Black.copy(alpha = 0.25f))),
                    shape,
                ),
            contentAlignment = Alignment.Center,
            content = content,
        )
    }
}

@Composable
fun Wordmark(size: TextUnit = 30.sp, modifier: Modifier = Modifier) {
    BasicText("Jaha", style = RetroFont.wordmark(size), modifier = modifier)
}

/** Plain paper surface for learning text and simple notices. */
@Composable
fun PaperNote(text: String, modifier: Modifier = Modifier) {
    BasicText(
        text,
        style = RetroFont.reading(14.sp),
        modifier = modifier
            .fillMaxWidth()
            .background(Retro.paper, RoundedCornerShape(6.dp))
            .padding(14.dp),
    )
}
