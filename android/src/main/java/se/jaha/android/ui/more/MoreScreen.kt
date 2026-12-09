package se.jaha.android.ui.more

import android.app.Activity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.data.UserSummary
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.Wordmark

/** Minimal Mer: account plate and sign-out. The full screen is roadmap step 6. */
@Composable
fun MoreScreen(user: UserSummary, onSignOut: (Activity) -> Unit) {
    val activity = LocalContext.current as Activity
    val plate = RoundedCornerShape(8.dp)
    Column(
        Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Wordmark(40.sp)
        Column(
            Modifier
                .fillMaxWidth()
                .background(Retro.walnutDeep, plate)
                .border(2.dp, Brush.verticalGradient(listOf(Retro.brass, Retro.brassDark)), plate)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            BasicText("KONTO", style = RetroFont.label(10.sp, color = Retro.brass))
            BasicText(user.email ?: "Inloggad", style = RetroFont.reading(15.sp, color = Retro.labelOnDark))
        }
        Spacer(Modifier.weight(1f))
        RetroKey(
            "Logga ut",
            onClick = { onSignOut(activity) },
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Bone,
        )
    }
}
