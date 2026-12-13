package se.jaha.android.ui.shell

import android.app.Activity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.BrassPlateLabel
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.SchoolComputer
import se.jaha.android.ui.theme.Wordmark
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.semantics.contentDescription

@Composable
fun SignInScreen(auth: AuthViewModel) {
    val activity = LocalContext.current as Activity
    val plate = RoundedCornerShape(8.dp)
    Column(
        Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 30.dp, vertical = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Spacer(Modifier.weight(1f))
        Column(
            Modifier
                .background(Retro.walnutDeep, plate)
                .border(3.dp, Brush.verticalGradient(listOf(Retro.brass, Retro.brassDark)), plate)
                .padding(horizontal = 26.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Wordmark(54.sp)
            BasicText("SVENSK KONVERSATION · B1–B2", style = RetroFont.label(10.sp, color = Retro.brass))
        }
        SchoolComputer(320.dp)
        Spacer(Modifier.weight(1f))

        // Apple first, as on iOS: a bone Jaha key with the Apple mark.
        RetroKeyFrame(
            onClick = { auth.startAppleSignIn(activity) },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Logga in med Apple" },
            tint = RetroKeyTint.Bone,
            enabled = !auth.busy,
            height = 54.dp,
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                AppleGlyph(RetroKeyTint.Bone.label, Modifier.size(18.dp))
                BasicText("LOGGA IN MED APPLE", style = RetroFont.label(14.sp, color = RetroKeyTint.Bone.label), maxLines = 1)
            }
        }
        RetroKey(
            "Logga in med Google",
            onClick = { auth.signInWithGoogle(activity) },
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Accent,
            enabled = auth.googleAvailable && !auth.busy,
            height = 54.dp,
            titleSize = 14.sp,
        )
        if (auth.devLoginAvailable) {
            RetroKey(
                "Testinloggning (debug)",
                onClick = auth::devSignIn,
                modifier = Modifier.fillMaxWidth(),
                tint = RetroKeyTint.Graphite,
                enabled = !auth.busy,
                height = 46.dp,
                titleSize = 11.sp,
            )
        }

        val status = if (auth.busy) "Vänta …" else auth.message.orEmpty()
        BasicText(
            status,
            style = RetroFont.label(12.sp, color = Retro.amber).copy(textAlign = TextAlign.Center),
            modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
        )
        BrassPlateLabel("MODELL 1983 · TILLVERKAD I SVERIGE", size = 9.sp, height = 26.dp)
    }
}

/** The Apple mark for the sign-in key, drawn (no Android font has the glyph). */
@Composable
private fun AppleGlyph(color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val body = Path().apply {
            moveTo(w * 0.50f, h * 0.30f)
            cubicTo(w * 0.40f, h * 0.24f, w * 0.06f, h * 0.22f, w * 0.06f, h * 0.56f)
            cubicTo(w * 0.06f, h * 0.80f, w * 0.24f, h * 1.00f, w * 0.34f, h * 1.00f)
            cubicTo(w * 0.42f, h * 1.00f, w * 0.44f, h * 0.95f, w * 0.50f, h * 0.95f)
            cubicTo(w * 0.56f, h * 0.95f, w * 0.58f, h * 1.00f, w * 0.66f, h * 1.00f)
            cubicTo(w * 0.78f, h * 1.00f, w * 0.90f, h * 0.84f, w * 0.95f, h * 0.70f)
            cubicTo(w * 0.80f, h * 0.62f, w * 0.78f, h * 0.40f, w * 0.90f, h * 0.32f)
            cubicTo(w * 0.80f, h * 0.20f, w * 0.60f, h * 0.24f, w * 0.50f, h * 0.30f)
            close()
        }
        val leaf = Path().apply {
            moveTo(w * 0.50f, h * 0.24f)
            cubicTo(w * 0.48f, h * 0.10f, w * 0.60f, h * 0.00f, w * 0.72f, h * 0.00f)
            cubicTo(w * 0.74f, h * 0.14f, w * 0.62f, h * 0.24f, w * 0.50f, h * 0.24f)
            close()
        }
        drawPath(body, color)
        drawPath(leaf, color)
    }
}
