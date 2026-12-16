package se.jaha.android.ui.onboarding

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import se.jaha.android.auth.AuthViewModel
import se.jaha.android.data.PlacementResult
import se.jaha.android.ui.shell.SignInScreen
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.SchoolComputer
import se.jaha.android.ui.theme.Wordmark

/** No login wall: welcome, optional placement test, then the tabs (iOS `OnboardingView`). */
@Composable
fun OnboardingScreen(vm: OnboardingViewModel, auth: AuthViewModel, onClose: (() -> Unit)? = null) {
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { vm.onBackground() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { vm.onForeground() }
    when (val step = vm.step) {
        OnboardingViewModel.Step.SignIn -> {
            BackHandler { vm.backToWelcome() }
            Box(Modifier.fillMaxSize()) {
                SignInScreen(auth)
                RetroKey(
                    "‹ Tillbaka",
                    onClick = vm::backToWelcome,
                    modifier = Modifier.safeDrawingPadding().padding(12.dp).width(120.dp),
                    tint = RetroKeyTint.Graphite,
                    height = 40.dp,
                    titleSize = 11.sp,
                )
            }
        }
        else -> Column(
            Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            Wordmark(44.sp, Modifier.padding(top = 16.dp))
            when (step) {
                is OnboardingViewModel.Step.Question -> Question(vm, step)
                is OnboardingViewModel.Step.Result -> Result(vm, step.result)
                else -> if (vm.recommendationOnly) {
                    if (vm.error != null) StartTestKey("Försök igen", vm)
                } else {
                    Welcome(vm)
                }
            }
            val status = when {
                vm.busy && vm.step is OnboardingViewModel.Step.Question -> "Kontrollerar …"
                vm.busy -> "Vänta …"
                else -> vm.error.orEmpty()
            }
            BasicText(
                status,
                style = RetroFont.label(12.sp, color = Retro.amber).copy(textAlign = TextAlign.Center),
                modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
            )
            if (onClose != null) {
                RetroKey(
                    "Tillbaka till Mer",
                    onClick = onClose,
                    modifier = Modifier.fillMaxWidth(),
                    tint = RetroKeyTint.Bone,
                    height = 48.dp,
                )
            }
        }
    }
}

@Composable
private fun Paper(content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(Retro.paper, RoundedCornerShape(3.dp)).padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) { content() }
}

@Composable
private fun Caption(text: String) {
    BasicText(text.uppercase(), style = RetroFont.label(10.sp, color = Retro.inkSoft))
}

@Composable
private fun Welcome(vm: OnboardingViewModel) {
    SchoolComputer(300.dp, Modifier.padding(vertical = 8.dp), pages = WELCOME_PAGES)
    StartTestKey("Gör nivåtestet", vm)
    RetroKey(
        "Börja från början",
        onClick = vm::startFromBeginning,
        modifier = Modifier.fillMaxWidth(),
        tint = RetroKeyTint.Bone,
        enabled = !vm.busy,
        height = 48.dp,
    )
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        BasicText(
            "Har du redan ett konto?",
            style = RetroFont.label(12.sp, weight = FontWeight.Medium, color = Retro.labelOnDarkSoft).copy(textAlign = TextAlign.End),
            modifier = Modifier.weight(1f),
        )
        RetroKey(
            "Logga in",
            onClick = vm::showSignIn,
            modifier = Modifier.width(120.dp),
            tint = RetroKeyTint.Graphite,
            enabled = !vm.busy,
            height = 42.dp,
            titleSize = 12.sp,
        )
    }
}

@Composable
private fun StartTestKey(title: String, vm: OnboardingViewModel) {
    RetroKey(
        title,
        onClick = vm::startTest,
        modifier = Modifier.fillMaxWidth(),
        tint = RetroKeyTint.Accent,
        enabled = !vm.busy,
        height = 56.dp,
        titleSize = 14.sp,
    )
}

@Composable
private fun Question(vm: OnboardingViewModel, step: OnboardingViewModel.Step.Question) {
    BasicText(
        "MENING ${step.number} AV HÖGST ${step.max}",
        style = RetroFont.label(11.sp, color = Retro.labelOnDarkSoft),
        modifier = Modifier.fillMaxWidth(),
    )
    Paper {
        Caption("Översätt till svenska")
        BasicText(step.sentence.english, style = RetroFont.reading(18.sp).copy(fontWeight = FontWeight.SemiBold))
        Box(Modifier.fillMaxWidth().height(1.dp).background(Retro.inkSoft))
        Box(Modifier.fillMaxWidth()) {
            if (vm.answer.isEmpty()) BasicText("Skriv på svenska …", style = RetroFont.reading(16.sp, color = Retro.inkSoft))
            BasicTextField(
                value = vm.answer,
                onValueChange = { vm.answer = it.take(400) },
                textStyle = RetroFont.reading(16.sp),
                cursorBrush = SolidColor(Retro.inkAccent),
                maxLines = 5,
                enabled = !vm.busy,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        RetroKey(
            "Jag vet inte",
            onClick = { vm.submit(skipped = true) },
            modifier = Modifier.weight(1f),
            tint = RetroKeyTint.Bone,
            enabled = !vm.busy,
            height = 52.dp,
            titleSize = 12.sp,
        )
        RetroKey(
            "Svara",
            onClick = { vm.submit(skipped = false) },
            modifier = Modifier.weight(1f),
            tint = RetroKeyTint.Accent,
            enabled = !vm.busy && vm.answer.isNotBlank(),
            height = 52.dp,
            titleSize = 14.sp,
        )
    }
}

@Composable
private fun Result(vm: OnboardingViewModel, result: PlacementResult) {
    val lesson = "nivå ${result.level}, lektion ${result.lessonNumber}"
    Paper {
        Caption(if (vm.recommendationOnly) "Rekommendation" else "Resultat")
        BasicText(
            if (vm.recommendationOnly) "Vi rekommenderar $lesson." else "Du börjar på $lesson.",
            style = RetroFont.reading(18.sp).copy(fontWeight = FontWeight.SemiBold),
        )
        if (!vm.recommendationOnly) {
            BasicText(result.message, style = RetroFont.reading(16.sp))
            if (result.level != "B1" || result.lessonNumber > 1) {
                BasicText(
                    "Lektionerna före den markeras som klara. Du kan alltid gå tillbaka till dem.",
                    style = RetroFont.reading(13.sp, color = Retro.inkSoft),
                )
            }
        }
    }
    if (vm.recommendationOnly) return
    RetroKey(
        "Börja här",
        onClick = vm::applyPlacement,
        modifier = Modifier.fillMaxWidth(),
        tint = RetroKeyTint.Accent,
        enabled = !vm.busy,
        height = 56.dp,
        titleSize = 14.sp,
    )
    RetroKey(
        "Börja från början istället",
        onClick = vm::startFromBeginning,
        modifier = Modifier.fillMaxWidth(),
        tint = RetroKeyTint.Bone,
        enabled = !vm.busy,
        height = 46.dp,
        titleSize = 12.sp,
    )
}

/** The welcome text, typed out on the computer's screen (same lines as iOS `OnboardingView.welcomePages`). */
private val WELCOME_PAGES = listOf(
    listOf("> HEJ! VÄLKOMMEN", "> TILL JAHA.", "> VARDAGSSVENSKA", "> B1–B2 MED KORTA", "> DIALOGER."),
    listOf("> GÖR ETT NIVÅTEST:", "> ÖVERSÄTT HÖGST", "> 5 MENINGAR, SÅ", "> BÖRJAR DU PÅ", "> RÄTT STÄLLE."),
)
