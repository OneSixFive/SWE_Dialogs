package se.jaha.android.ui.more

import android.app.Activity
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import se.jaha.android.BuildConfig
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.UserSummary
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.Wordmark
import se.jaha.android.ui.theme.digitsStyle
import se.jaha.android.ui.theme.retroRecess

/** Mer tab (iOS `MoreView`, without the legacy custom-TTS and history screens). */
@Composable
fun MoreScreen(
    user: UserSummary,
    auth: AuthViewModel,
    onReplayIntroduction: () -> Unit,
    onRetakePlacement: () -> Unit,
    onResetCompleted: suspend () -> Unit,
) {
    val activity = LocalContext.current as Activity
    val scope = rememberCoroutineScope()
    var guardOpen by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }
    var resetting by remember { mutableStateOf(false) }
    var resetMessage by remember { mutableStateOf<String?>(null) }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 18.dp, end = 18.dp, top = 8.dp, bottom = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Wordmark(40.sp, Modifier.padding(top = 8.dp))
        AccountPlate(user)
        LinkedAccounts(user, auth, activity)
        ReplayIntroduction(onReplayIntroduction)
        RetroKey(
            "Gör nivåtestet igen",
            onClick = onRetakePlacement,
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Bone,
            height = 52.dp,
            titleSize = 14.sp,
        )
        RetroKey(
            if (resetting) "Nollställer …" else "Nollställ klara lektioner",
            onClick = { confirmReset = true },
            modifier = Modifier.fillMaxWidth(),
            tint = RetroKeyTint.Bone,
            enabled = !resetting,
            height = 52.dp,
            titleSize = 14.sp,
        )
        if (resetMessage != null) {
            BasicText(
                resetMessage.orEmpty(),
                style = RetroFont.label(11.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium, color = Retro.amber),
            )
        }
        // A guest has no other way back to its progress, so it cannot sign out.
        if (!user.isGuest) {
            SignOutSwitch(
                guardOpen = guardOpen,
                onToggleGuard = { guardOpen = !guardOpen },
                onPower = { confirm = true },
                modifier = Modifier.padding(top = 10.dp),
            )
        }
        BasicText(
            "Jaha · Version ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            style = RetroFont.label(10.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium, color = Retro.labelOnDarkSoft),
            modifier = Modifier.padding(top = 4.dp),
        )
    }

    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false; guardOpen = false },
            title = { Text("Logga ut?") },
            confirmButton = {
                TextButton({
                    confirm = false
                    guardOpen = false
                    auth.signOut(activity)
                }) { Text("Logga ut") }
            },
            dismissButton = { TextButton({ confirm = false; guardOpen = false }) { Text("Avbryt") } },
        )
    }

    if (confirmReset) {
        AlertDialog(
            onDismissRequest = { confirmReset = false },
            title = { Text("Nollställ klara lektioner?") },
            text = { Text("Alla klara lektioner avmarkeras så du kan börja om. Skapade dialoger och chattar finns kvar.") },
            confirmButton = {
                TextButton({
                    confirmReset = false
                    resetting = true
                    resetMessage = null
                    scope.launch {
                        runCatching { onResetCompleted() }
                            .onSuccess { resetMessage = "Klara lektioner har nollställts." }
                            .onFailure { resetMessage = "Kunde inte nollställa. Kontrollera anslutningen." }
                        resetting = false
                    }
                }) { Text("Nollställ") }
            },
            dismissButton = { TextButton({ confirmReset = false }) { Text("Avbryt") } },
        )
    }
}

@Composable
private fun AccountPlate(user: UserSummary) {
    val shape = RoundedCornerShape(8.dp)
    Box(
        Modifier
            .fillMaxWidth()
            .shadow(4.dp, shape)
            .background(Brush.verticalGradient(listOf(lerp(Retro.brass, Color.White, 0.15f), Retro.brassDark)), shape),
    ) {
        Canvas(Modifier.matchParentSize()) {
            val r = 3.5.dp.toPx()
            val inset = 6.dp.toPx() + r
            listOf(
                Offset(inset, inset),
                Offset(size.width - inset, inset),
                Offset(inset, size.height - inset),
                Offset(size.width - inset, size.height - inset),
            ).forEach { c ->
                drawCircle(Brush.linearGradient(listOf(Retro.brass, Retro.brassDark), c - Offset(r, r), c + Offset(r, r)), r, c)
                drawLine(Retro.walnutDeep.copy(alpha = 0.6f), c - Offset(r * 0.7f, -r * 0.7f), c + Offset(r * 0.7f, -r * 0.7f), 1.dp.toPx())
            }
        }
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PlateRow("Användare", if (user.isGuest) "Gäst" else user.email ?: if ("google" in user.providers && "apple" !in user.providers) "Google-konto" else "Apple-ID")
            PlateRow("Modell", "1983")
            PlateRow("Tillverkad", "i Sverige")
        }
    }
}

/**
 * Kopplade konton: either sign-in method opens the same account once linked.
 * Linking an account that already has its own progress is refused by the server.
 * For a guest this is "Logga in": the sign-in is linked to the guest's progress,
 * or, if that Apple/Google account already has progress of its own, the app
 * moves to that account.
 */
@Composable
private fun LinkedAccounts(user: UserSummary, auth: AuthViewModel, activity: Activity) {
    val action = if (user.isGuest) "Logga in" else "Koppla"
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        BasicText(if (user.isGuest) "LOGGA IN" else "KOPPLADE KONTON", style = RetroFont.label(10.sp, color = Retro.labelOnDarkSoft))
        if (user.isGuest) {
            BasicText(
                "Logga in för att spara dina framsteg och fortsätta på andra enheter.",
                style = RetroFont.label(11.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium),
            )
        }
        LinkRow("Apple", "apple" in user.providers, action, enabled = !auth.busy) { auth.startAppleLink(activity) }
        LinkRow("Google", "google" in user.providers, action, enabled = !auth.busy && auth.googleAvailable) { auth.linkGoogle(activity) }
        auth.linkMessage?.let {
            BasicText(it, style = RetroFont.label(11.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium))
        }
    }
}

@Composable
private fun LinkRow(provider: String, linked: Boolean, action: String, enabled: Boolean, onLink: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().retroRecess(cornerRadius = 8.dp, screws = false).padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BasicText(provider.uppercase(), style = RetroFont.label(12.sp))
        Spacer(Modifier.weight(1f))
        if (linked) {
            BasicText("KOPPLAT", style = digitsStyle(13.sp), modifier = Modifier.padding(vertical = 10.dp))
        } else {
            RetroKey(
                action,
                onClick = onLink,
                modifier = Modifier.width(110.dp),
                tint = RetroKeyTint.Bone,
                enabled = enabled,
                height = 38.dp,
                titleSize = 12.sp,
            )
        }
    }
}

@Composable
private fun PlateRow(title: String, value: String) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        BasicText(title.uppercase(), style = RetroFont.label(10.sp, color = Retro.walnutDeep.copy(alpha = 0.75f)))
        Spacer(Modifier.width(12.dp).weight(1f))
        BasicText(
            value,
            style = digitsStyle(13.sp, Retro.walnutDeep),
            maxLines = 1,
            overflow = TextOverflow.MiddleEllipsis,
        )
    }
}

/** Rust switch under a hinged guard; the power key works only with the guard up. */
@Composable
private fun SignOutSwitch(guardOpen: Boolean, onToggleGuard: () -> Unit, onPower: () -> Unit, modifier: Modifier) {
    val flip by animateFloatAsState(if (guardOpen) 70f else 0f, tween(200), label = "guard")
    Row(
        modifier.fillMaxWidth().retroRecess().padding(12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            Modifier
                .size(44.dp)
                .semantics { contentDescription = if (guardOpen) "Stäng skyddet" else "Öppna skyddet för utloggning" }
                .clickable(remember { MutableInteractionSource() }, indication = null, onClick = onToggleGuard),
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(width = 26.dp, height = 34.dp).background(Retro.accent, RoundedCornerShape(4.dp)))
            Canvas(
                Modifier
                    .size(width = 34.dp, height = 40.dp)
                    .graphicsLayer {
                        rotationX = flip
                        cameraDistance = 8f * density
                        transformOrigin = TransformOrigin(0.5f, 0f)
                    },
            ) {
                drawRoundRect(
                    Brush.horizontalGradient(listOf(Retro.ochre, Retro.ink)),
                    size = Size(size.width, size.height),
                    cornerRadius = CornerRadius(4.dp.toPx()),
                    alpha = 0.85f,
                )
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            BasicText("LOGGA UT", style = RetroFont.label(14.sp))
            BasicText(
                if (guardOpen) "Tryck igen för att logga ut" else "Lyft skyddet först",
                style = RetroFont.label(10.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium, color = Retro.labelOnDarkSoft),
            )
        }
        RetroKeyFrame(
            onPower,
            Modifier.width(58.dp).semantics { contentDescription = "Logga ut" },
            RetroKeyTint.Accent,
            enabled = guardOpen,
            height = 52.dp,
        ) {
            PowerGlyph(RetroKeyTint.Accent.label.copy(alpha = if (guardOpen) 1f else 0.5f))
        }
    }
}

/** Replays the onboarding cards from the learner's next lesson (iOS `replayIntroduction`). Progress is untouched. */
@Composable
private fun ReplayIntroduction(onReplay: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().retroRecess().padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            BasicText("INTRODUKTION", style = RetroFont.label(14.sp))
            BasicText(
                "Visa guiden igen från din nästa lektion",
                style = RetroFont.label(10.sp, weight = androidx.compose.ui.text.font.FontWeight.Medium, color = Retro.labelOnDarkSoft),
            )
        }
        RetroKeyFrame(
            onReplay,
            Modifier.width(58.dp).semantics { contentDescription = "Visa introduktionen igen" },
            RetroKeyTint.Bone,
            height = 52.dp,
        ) {
            ReplayGlyph(RetroKeyTint.Bone.label)
        }
    }
}

/** `arrow.counterclockwise` stand-in: an open arc with an arrowhead. */
@Composable
private fun ReplayGlyph(color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier.size(22.dp)) {
        val stroke = size.width * 0.11f
        val inset = stroke / 2 + size.width * 0.08f
        drawArc(
            color,
            startAngle = -80f,
            sweepAngle = 290f,
            useCenter = false,
            topLeft = Offset(inset, inset),
            size = Size(size.width - 2 * inset, size.height - 2 * inset),
            style = Stroke(stroke, cap = StrokeCap.Round),
        )
        val tipX = size.width / 2 + size.width * 0.02f
        val tipY = inset
        val head = androidx.compose.ui.graphics.Path().apply {
            moveTo(tipX - stroke * 1.6f, tipY)
            lineTo(tipX + stroke * 0.9f, tipY - stroke * 1.6f)
            lineTo(tipX + stroke * 0.9f, tipY + stroke * 1.6f)
            close()
        }
        drawPath(head, color)
    }
}

/** Power symbol drawn on canvas: the ⏻ glyph is missing from the bundled and system fonts. */
@Composable
private fun PowerGlyph(color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier.size(22.dp)) {
        val stroke = size.width * 0.12f
        val inset = stroke / 2 + size.width * 0.06f
        drawArc(
            color,
            startAngle = -60f,
            sweepAngle = 300f,
            useCenter = false,
            topLeft = Offset(inset, inset),
            size = Size(size.width - 2 * inset, size.height - 2 * inset),
            style = Stroke(stroke, cap = StrokeCap.Round),
        )
        drawLine(color, Offset(size.width / 2, size.height * 0.04f), Offset(size.width / 2, size.height * 0.5f), stroke, StrokeCap.Round)
    }
}
