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
import se.jaha.android.ui.theme.Wordmark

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
        Spacer(Modifier.weight(1f))

        RetroKey(
            "Logga in med Google",
            onClick = { auth.signInWithGoogle(activity) },
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Accent,
            enabled = auth.googleAvailable && !auth.busy,
            height = 54.dp,
        )
        RetroKey(
            "Logga in med Apple",
            onClick = { auth.startAppleSignIn(activity) },
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Bone,
            enabled = !auth.busy,
            height = 54.dp,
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
        BasicText("MODELL 1983 · TILLVERKAD I SVERIGE", style = RetroFont.label(9.sp, color = Retro.brass))
    }
}
