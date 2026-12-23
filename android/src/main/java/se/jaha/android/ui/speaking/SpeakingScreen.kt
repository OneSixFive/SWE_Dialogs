package se.jaha.android.ui.speaking

import se.jaha.android.ui.onboarding.presentPending
import se.jaha.android.ui.onboarding.coachAnchor
import se.jaha.android.ui.onboarding.CoachAnchor
import se.jaha.android.ui.onboarding.CoachMarkHost
import se.jaha.android.ui.onboarding.CoachMark
import se.jaha.android.ui.onboarding.Walkthrough
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.R
import se.jaha.android.ui.lesson.LoadingStrip
import se.jaha.android.ui.theme.AmberReadout
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyFrame
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.digitsStyle
import se.jaha.android.ui.theme.faceplateBackground
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.sin

enum class OperatorPose { Resting, Working, Listening, Talking }

/** Speaking practice (iOS `SpeakingPracticeView`): a push-to-talk call with the operator. */
@Composable
fun SpeakingScreen(container: AppContainer, lessonId: String, onClose: () -> Unit) {
    val vm: SpeakingViewModel = viewModel(key = "speaking-$lessonId") {
        SpeakingViewModel(container, lessonId, createSavedStateHandle())
    }
    // Onboarding walkthrough, second branch: a stored plan starts in seconds,
    // a new one makes the first Starta wait up to a minute.
    val coachQueue = remember { mutableStateOf<List<CoachMark>>(emptyList()) }
    LaunchedEffect(vm.planChecked) {
        if (vm.planChecked && vm.connection == Connection.Idle) coachQueue.presentPending(Walkthrough.speakingIdle(planReady = vm.hasPlan))
    }
    // The learner's first turn: how to answer, read and get help.
    val learnerTurn = vm.connection == Connection.Active && vm.phase == TurnPhase.LearnerTurn
    LaunchedEffect(learnerTurn) {
        if (learnerTurn) coachQueue.presentPending(Walkthrough.speakingTurn())
    }
    CoachMarkHost(coachQueue)
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val view = LocalView.current

    fun endAndClose() {
        scope.launch {
            vm.end()
            onClose()
        }
    }

    BackHandler { endAndClose() }
    // Non-destructive backgrounding: keep the session alive and let tutor speech finish in the background.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        vm.onBackground()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        vm.onForeground()
    }
    DisposableEffect(Unit) {
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false }
    }

    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) vm.start() else vm.microphoneRefused()
    }

    fun startWithPermission(retry: Boolean) {
        val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        when {
            !granted -> permission.launch(Manifest.permission.RECORD_AUDIO)
            retry -> vm.retry()
            else -> vm.start()
        }
    }

    val idleOrDone = vm.connection == Connection.Idle || vm.connection == Connection.Completed
    Column(
        Modifier
            .fillMaxSize()
            .faceplateBackground()
            .navigationBarsPadding()
            .pointerInput(Unit) { detectTapGestures { vm.hideRevealed() } }
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            RetroKey(if (idleOrDone) "Stäng" else "Avsluta", ::endAndClose, Modifier.width(110.dp), RetroKeyTint.Graphite, height = 48.dp, titleSize = 12.sp)
            if (vm.showsRecreatePlan) {
                RetroKey(if (vm.recreatingPlan) "…" else "↻", vm::recreatePlan, Modifier.width(56.dp), RetroKeyTint.Graphite, enabled = vm.canRecreatePlan, height = 48.dp, titleSize = 18.sp)
            }
            Spacer(Modifier.weight(1f))
            AmberReadout(statusTitle(vm).uppercase(), size = 13.sp)
        }

        Box(Modifier.weight(1f).fillMaxWidth()) {
            OperatorStage(pose(vm), Modifier.fillMaxSize()) { TalkKey(vm) }
            RevealedText(vm, Modifier.align(Alignment.TopCenter))
        }

        BasicText(
            statusDetail(vm).orEmpty(),
            style = RetroFont.label(12.sp, color = Retro.labelOnDarkSoft).copy(textAlign = TextAlign.Center),
            maxLines = 2,
            modifier = Modifier.fillMaxWidth().height(36.dp).padding(horizontal = 12.dp),
        )

        Box(Modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
            ControlSlot(
                vm,
                onStart = { startWithPermission(retry = false) },
                onRetry = { startWithPermission(retry = true) },
                onSettings = {
                    context.startActivity(
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)),
                    )
                },
            )
        }
    }
}

private fun pose(vm: SpeakingViewModel) = when (vm.connection) {
    Connection.Preparing -> OperatorPose.Working
    Connection.Active -> when (vm.phase) {
        TurnPhase.WaitingForTutor -> OperatorPose.Working
        TurnPhase.TutorSpeaking -> OperatorPose.Talking
        else -> OperatorPose.Listening
    }
    Connection.Idle, Connection.Completed -> OperatorPose.Listening
    else -> OperatorPose.Resting
}

private fun statusTitle(vm: SpeakingViewModel): String = when (val c = vm.connection) {
    Connection.Idle -> "Redo"
    Connection.Preparing -> "Förbereder…"
    Connection.Active -> when {
        vm.countdown != null -> "Gör dig redo"
        vm.preparingOpening -> "Förbereder…"
        else -> when (vm.phase) {
            TurnPhase.LearnerTurn -> "Din tur"
            TurnPhase.Recording -> "Lyssnar…"
            TurnPhase.WaitingForTutor -> "Läraren tänker…"
            TurnPhase.TutorSpeaking -> "Läraren talar"
        }
    }
    Connection.Ending -> "Avslutar…"
    Connection.Completed -> "Klart!"
    is Connection.Failed -> if (c.message.isEmpty()) "Fel" else "Fel"
}

private fun statusDetail(vm: SpeakingViewModel): String? {
    when (val c = vm.connection) {
        is Connection.Failed -> return c.message
        Connection.Active -> return vm.notice ?: when (vm.phase) {
            TurnPhase.LearnerTurn -> "Tryck på TALA, svara på svenska och tryck igen när du är klar."
            TurnPhase.Recording -> "Tryck igen när du är klar."
            else -> null
        }
        Connection.Idle -> return vm.planNotice
            ?: if (vm.recreatingPlan) "Skapar en ny plan…"
            else if (vm.planRecreated) "En ny plan skapas. Starta väntar på den."
            else "Mikrofonen startar först när du trycker på Starta."
        Connection.Completed -> return "Läraren har avslutat övningen."
        else -> return null
    }
}

private fun ringColor(vm: SpeakingViewModel): Color = when (vm.connection) {
    is Connection.Failed -> Retro.pencilRed
    Connection.Completed -> Retro.olive
    Connection.Active -> when (vm.phase) {
        TurnPhase.LearnerTurn -> Color(0.45f, 0.62f, 0.38f)
        TurnPhase.Recording -> Retro.accent
        TurnPhase.TutorSpeaking -> Retro.amber
        TurnPhase.WaitingForTutor -> Retro.ochre
    }
    else -> Retro.brassDark
}

@Composable
private fun TalkKey(vm: SpeakingViewModel) {
    val active = vm.connection == Connection.Active
    val recording = active && vm.phase == TurnPhase.Recording
    val waiting = (active && vm.phase == TurnPhase.WaitingForTutor) || vm.connection == Connection.Preparing
    val ring = ringColor(vm)
    val lit = vm.talkEnabled || vm.countdown != null
    val tint = if (!active) RetroKeyTint.Graphite else when (vm.phase) {
        TurnPhase.Recording -> RetroKeyTint.Accent
        TurnPhase.LearnerTurn -> RetroKeyTint.Olive
        else -> RetroKeyTint.Graphite
    }
    val breath = rememberInfiniteTransition(label = "breath")
    val scale by breath.animateFloat(1f, 1.06f, infiniteRepeatable(tween(1600), RepeatMode.Reverse), label = "scale")
    Box(Modifier.size(130.dp).coachAnchor(CoachAnchor.TalkKey), contentAlignment = Alignment.Center) {
        Box(Modifier.size(130.dp).blur(14.dp).background(ring.copy(alpha = if (lit) 0.45f else 0.1f), CircleShape))
        Box(Modifier.size(112.dp).background(Retro.inset, CircleShape))
        Canvas(Modifier.size(112.dp)) {
            drawCircle(ring.copy(alpha = if (lit) 0.95f else 0.3f), radius = size.minDimension / 2 - 1.5.dp.toPx(), style = Stroke(3.dp.toPx()))
            if (recording) {
                drawCircle(ring.copy(alpha = 0.5f), radius = (size.minDimension / 2) * scale, style = Stroke(3.dp.toPx()))
            }
        }
        RetroKeyFrame(
            vm::talkTapped,
            Modifier.size(96.dp),
            tint,
            enabled = vm.talkEnabled,
            height = 96.dp,
            cornerRadius = 48.dp,
            edge = 6.dp,
        ) {
            val countdown = vm.countdown
            when {
                countdown != null -> BasicText("$countdown", style = digitsStyle(40.sp, Retro.paper))
                waiting -> WaitingDots()
                else -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    val mark = when {
                        vm.connection is Connection.Failed -> "!"
                        vm.connection == Connection.Completed -> "✓"
                        recording -> "■"
                        else -> "●"
                    }
                    BasicText(mark, style = RetroFont.label(22.sp, color = tint.label))
                    BasicText("TALA", style = RetroFont.label(11.sp, color = tint.label))
                }
            }
        }
    }
}

@Composable
private fun WaitingDots() {
    val transition = rememberInfiniteTransition(label = "wait")
    val t by transition.animateFloat(0f, 3f, infiniteRepeatable(tween(900, easing = LinearEasing)), label = "dots")
    Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        repeat(3) { i ->
            Box(Modifier.size(7.dp).background(Retro.paper.copy(alpha = if (t.toInt() == i) 1f else 0.3f), CircleShape))
        }
    }
}

@Composable
private fun ControlSlot(vm: SpeakingViewModel, onStart: () -> Unit, onRetry: () -> Unit, onSettings: () -> Unit) {
    val started = vm.openingWaitStartedAt
    val hasText = vm.tutorText != null && (vm.connection == Connection.Active || vm.connection == Connection.Completed)
    when {
        vm.connection == Connection.Idle ->
            RetroKey("Starta", onStart, Modifier.fillMaxWidth().padding(horizontal = 30.dp).coachAnchor(CoachAnchor.StartKey), RetroKeyTint.Accent, height = 60.dp, titleSize = 15.sp)
        vm.microphoneDenied ->
            RetroKey("Öppna inställningar", onSettings, Modifier.fillMaxWidth().padding(horizontal = 30.dp), RetroKeyTint.Graphite, height = 60.dp, titleSize = 15.sp)
        vm.canRetry ->
            RetroKey("Försök igen", onRetry, Modifier.fillMaxWidth().padding(horizontal = 30.dp), RetroKeyTint.Graphite, height = 60.dp, titleSize = 15.sp)
        vm.preparingOpening && started != null -> OpeningStrip(started, vm.expectedOpeningWait, vm.hasOpeningEstimate)
        hasText -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                RetroKey(
                    if (vm.tutorTextRevealed) "Dölj texten" else "Visa lärarens ord",
                    vm::tutorTextTapped,
                    Modifier.width(200.dp).coachAnchor(CoachAnchor.RevealKey),
                    RetroKeyTint.Bone,
                    latched = vm.tutorTextRevealed,
                    height = 44.dp,
                    titleSize = 11.sp,
                )
                RetroKey("↺", vm::replayTapped, Modifier.width(56.dp).coachAnchor(CoachAnchor.ReplayKey), RetroKeyTint.Bone, enabled = vm.canReplayTutor, height = 44.dp, titleSize = 16.sp)
            }
            RetroKey(
                if (vm.loadingReplyHint) "…" else if (vm.replyHintRevealed) "Dölj förslaget" else "Hjälp mig svara",
                vm::replyHintTapped,
                Modifier.width(268.dp).coachAnchor(CoachAnchor.HintKey),
                RetroKeyTint.Bone,
                latched = vm.replyHintRevealed,
                enabled = vm.replyHintKeyEnabled,
                height = 44.dp,
                titleSize = 11.sp,
            )
        }
    }
}

@Composable
private fun OpeningStrip(startedAt: Long, expectedSeconds: Int, hasEstimate: Boolean) {
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(startedAt) {
        while (true) {
            now = System.currentTimeMillis()
            delay(500)
        }
    }
    val remaining = expectedSeconds - ((now - startedAt) / 1000).toInt()
    LoadingStrip(
        when {
            !hasEstimate -> "Ansluter…"
            remaining > 0 -> "Läraren förbereder samtalet · ca $remaining s"
            else -> "Nästan klart…"
        },
        Modifier.padding(horizontal = 30.dp),
    )
}

@Composable
private fun RevealedText(vm: SpeakingViewModel, modifier: Modifier) {
    val hasText = vm.tutorText != null && (vm.connection == Connection.Active || vm.connection == Connection.Completed)
    if (!hasText) return
    val text = if (vm.tutorTextRevealed) vm.tutorText else null
    val hint = if (vm.replyHintRevealed) vm.replyHint else null
    if (text == null && hint == null) return
    Column(
        modifier
            .fillMaxWidth()
            .heightIn(max = 300.dp)
            .verticalScroll(rememberScrollState())
            .pointerInput(Unit) { detectTapGestures { } },
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (text != null) {
            Column(
                Modifier.fillMaxWidth().background(Retro.paper, RoundedCornerShape(6.dp)).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    BasicText(text, style = RetroFont.reading(16.sp), modifier = Modifier.weight(1f))
                    RetroKey(
                        if (vm.waitingForTranslation) "…" else "EN",
                        vm::translationTapped,
                        Modifier.width(44.dp),
                        RetroKeyTint.Bone,
                        latched = vm.translationRevealed,
                        enabled = !vm.waitingForTranslation,
                        height = 30.dp,
                        titleSize = 11.sp,
                    )
                }
                val translation = vm.tutorTranslation
                if (vm.translationRevealed && translation != null) {
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Retro.ink.copy(alpha = 0.15f)))
                    BasicText(translation, style = RetroFont.reading(16.sp, color = Retro.ink.copy(alpha = 0.7f)))
                }
            }
        }
        if (hint != null) {
            Column(
                Modifier.fillMaxWidth().background(Retro.paper, RoundedCornerShape(6.dp)).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        BasicText("Du kan säga:", style = RetroFont.label(11.sp, color = Retro.ink.copy(alpha = 0.6f)))
                        BasicText(hint, style = RetroFont.reading(16.sp))
                    }
                    RetroKey(
                        if (vm.waitingForReplyHintTranslation) "…" else "EN",
                        vm::replyHintTranslationTapped,
                        Modifier.width(44.dp),
                        RetroKeyTint.Bone,
                        latched = vm.replyHintTranslationRevealed,
                        enabled = !vm.waitingForReplyHintTranslation,
                        height = 30.dp,
                        titleSize = 11.sp,
                    )
                }
                val hintTranslation = vm.replyHintTranslation
                if (vm.replyHintTranslationRevealed && hintTranslation != null) {
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Retro.ink.copy(alpha = 0.15f)))
                    BasicText(hintTranslation, style = RetroFont.reading(16.sp, color = Retro.ink.copy(alpha = 0.7f)))
                }
            }
        }
    }
}

// region Operator scene

private const val SRC_W = 932f
private const val SRC_H = 1456f
private const val CORD_EXIT_X = 415f

/** The operator artwork with the talk key in the foreground, joined by a coiled cord (1:1 port of iOS `OperatorStage`). */
@Composable
fun OperatorStage(pose: OperatorPose, modifier: Modifier = Modifier, key: @Composable () -> Unit) {
    var stageOrigin by remember { mutableStateOf(Offset.Zero) }
    var cordTo by remember { mutableStateOf<Offset?>(null) }
    var cordFrom by remember { mutableStateOf<Offset?>(null) }

    Box(
        modifier.onGloballyPositioned { coords ->
            stageOrigin = coords.positionInRoot()
        },
    ) {
        val from = cordFrom
        val to = cordTo
        if (from != null && to != null) {
            CoiledCord(
                from = from - stageOrigin,
                to = to - stageOrigin,
                modifier = Modifier.fillMaxSize(),
            )
        }

        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
            BoxWithConstraints(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(bottom = 30.dp),
                contentAlignment = Alignment.Center,
            ) {
                val sceneHeight = minOf(maxHeight, maxWidth * (SRC_H / SRC_W))
                Box(
                    Modifier
                        .height(sceneHeight)
                        .aspectRatio(SRC_W / SRC_H)
                        .onGloballyPositioned { coords ->
                            val origin = coords.positionInRoot()
                            val w = coords.size.width.toFloat()
                            val h = coords.size.height.toFloat()
                            val scale = w / SRC_W
                            cordTo = Offset(origin.x + CORD_EXIT_X * scale, origin.y + h - 2f * scale)
                        },
                ) {
                    OperatorScene(pose, Modifier.fillMaxSize())
                }
            }
            Box(
                Modifier.onGloballyPositioned { coords ->
                    val origin = coords.positionInRoot()
                    cordFrom = Offset(
                        origin.x + coords.size.width / 2f,
                        origin.y + coords.size.height / 2f,
                    )
                },
                contentAlignment = Alignment.Center,
            ) {
                key()
            }
        }
    }
}

/** Coiled telephone cord running from behind the talk key up into the operator's machine (port of iOS `CoiledCord`). */
@Composable
private fun CoiledCord(from: Offset, to: Offset, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val nearWidth = 12.dp.toPx()
        val farWidth = 6.dp.toPx()
        val c1 = Offset(from.x - 70.dp.toPx(), from.y - 30.dp.toPx())
        val c2 = Offset(to.x + 32.dp.toPx(), to.y + 130.dp.toPx())
        val samples = 90
        val points = Array(samples + 1) { index ->
            val t = index.toFloat() / samples
            Offset(
                x = cubicBezier(t, from.x, c1.x, c2.x, to.x),
                y = cubicBezier(t, from.y, c1.y, c2.y, to.y),
            )
        }
        fun widthAt(index: Int): Float = nearWidth + (farWidth - nearWidth) * index.toFloat() / samples

        val shadowShift = Offset(2.dp.toPx(), 4.dp.toPx())
        val shadowColor = Color.Black.copy(alpha = 0.28f)
        val bodyColor = Color(0.04f, 0.04f, 0.04f)
        val loopFill = Color(0.07f, 0.05f, 0.05f)
        val loopStroke = Color.Black.copy(alpha = 0.7f)
        val glintColor = Color(0.75f, 0.6f, 0.55f).copy(alpha = 0.38f)

        // Soft shadow on the faceplate.
        for (i in 1..samples) {
            drawLine(
                color = shadowColor,
                start = points[i - 1] + shadowShift,
                end = points[i] + shadowShift,
                strokeWidth = widthAt(i) + 2.dp.toPx(),
                cap = StrokeCap.Round,
            )
        }
        // Rubber core.
        for (i in 1..samples) {
            drawLine(
                color = bodyColor,
                start = points[i - 1],
                end = points[i],
                strokeWidth = widthAt(i) * 0.7f,
                cap = StrokeCap.Round,
            )
        }
        // Glossy overlapping coil turns with upper-left specular glint.
        var travelled = 0f
        var nextTurn = 0f
        val strokeWidth = 0.6.dp.toPx()
        for (i in 1..samples) {
            val a = points[i - 1]
            val b = points[i]
            val len = hypot((b.x - a.x).toDouble(), (b.y - a.y).toDouble()).toFloat()
            travelled += len
            if (travelled < nextTurn || len <= 0f) continue
            val w = widthAt(i)
            val angleDeg = (atan2((b.y - a.y).toDouble(), (b.x - a.x).toDouble()) * 180.0 / PI).toFloat()
            translate(left = b.x, top = b.y) {
                rotate(degrees = angleDeg, pivot = Offset.Zero) {
                    val loopTopLeft = Offset(-w * 0.32f, -w / 2f)
                    val loopSize = Size(w * 0.64f, w)
                    drawOval(color = loopFill, topLeft = loopTopLeft, size = loopSize)
                    drawOval(color = loopStroke, topLeft = loopTopLeft, size = loopSize, style = Stroke(strokeWidth))
                }
                drawOval(
                    color = glintColor,
                    topLeft = Offset(-w * 0.24f, -w * 0.34f),
                    size = Size(w * 0.26f, w * 0.30f),
                )
            }
            nextTurn = travelled + w * 0.4f
        }
    }
}

private fun cubicBezier(t: Float, p0: Float, p1: Float, p2: Float, p3: Float): Float {
    val u = 1f - t
    return u * u * u * p0 + 3f * u * u * t * p1 + 3f * u * t * t * p2 + t * t * t * p3
}

@Composable
fun OperatorScene(pose: OperatorPose, modifier: Modifier = Modifier) {
    val turned = pose == OperatorPose.Listening || pose == OperatorPose.Talking
    val talkAlpha by animateFloatAsState(if (turned) 1f else 0f, tween(220), label = "turn")
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(pose) {
        val interval = when (pose) {
            OperatorPose.Working -> 200L
            OperatorPose.Talking -> 110L
            else -> return@LaunchedEffect
        }
        while (true) {
            delay(interval)
            tick++
        }
    }
    val workPattern = remember { listOf(false, false, true, true, true, false, true, false, false, true, true) }
    val secondWork = pose == OperatorPose.Working && workPattern[tick % workPattern.size]
    val mouthOpen = pose == OperatorPose.Talking && run {
        if (tick % 23 < 3) false else ((tick.toLong() * 2_654_435_761L) ushr 13) % 8 < 5
    }

    BoxWithConstraints(modifier) {
        val scale = maxWidth / SRC_W
        Image(painterResource(R.drawable.operator_shadow), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds)
        Image(painterResource(R.drawable.operator_base), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds)
        Image(
            painterResource(if (secondWork) R.drawable.operator_work2 else R.drawable.operator_work),
            null,
            Modifier.fillMaxSize().alpha(1f - talkAlpha),
            contentScale = ContentScale.FillBounds,
        )
        Box(Modifier.fillMaxSize().alpha(talkAlpha)) {
            Image(painterResource(R.drawable.operator_talk), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds)
            Image(
                painterResource(R.drawable.operator_mouth),
                null,
                Modifier
                    .offset(x = scale * 647f, y = scale * 197f)
                    .size(width = scale * 196f, height = scale * 154f)
                    .alpha(if (mouthOpen) 1f else 0f),
                contentScale = ContentScale.FillBounds,
            )
        }
        Oscilloscope(
            Modifier
                .offset(x = scale * 152f, y = scale * (189f - if (turned) 2f else 0f))
                .size(width = scale * 116f, height = scale * 136f),
        )
    }
}

/** Amber oscilloscope face with a wandering trace (iOS `OscilloscopeGlass`). */
@Composable
private fun Oscilloscope(modifier: Modifier) {
    val transition = rememberInfiniteTransition(label = "scope")
    val t by transition.animateFloat(0f, 1000f, infiniteRepeatable(tween(1_000_000, easing = LinearEasing)), label = "t")
    Canvas(modifier) {
        val glass = Path().apply { addOval(androidx.compose.ui.geometry.Rect(Offset.Zero, size)) }
        clipPath(glass) {
            drawRect(
                Brush.radialGradient(
                    listOf(Color(0.42f, 0.25f, 0.07f), Color(0.22f, 0.12f, 0.03f), Color(0.06f, 0.04f, 0.02f)),
                    center = center,
                    radius = maxOf(size.width, size.height) * 0.62f,
                ),
            )
            val grid = Color(1f, 0.62f, 0.2f).copy(alpha = 0.28f)
            for (c in 1 until 6) drawLine(grid, Offset(size.width * c / 6, 0f), Offset(size.width * c / 6, size.height), 0.5f)
            for (r in 1 until 7) drawLine(grid, Offset(0f, size.height * r / 7), Offset(size.width, size.height * r / 7), 0.5f)
            val mid = size.height * 0.48f
            val envelope = 0.75 + 0.25 * sin(t * 0.7)
            val trace = Path()
            for (step in 0..80) {
                val u = step / 80.0
                val wave = 0.55 * sin(u * 15 - t * 4.1) + 0.3 * sin(u * 31 - t * 6.7 + 1.3) + 0.15 * sin(u * 57 + t * 2.9)
                val p = Offset((size.width * u).toFloat(), (mid - size.height * 0.2 * envelope * wave).toFloat())
                if (step == 0) trace.moveTo(p.x, p.y) else trace.lineTo(p.x, p.y)
            }
            drawPath(trace, Color(1f, 0.66f, 0.24f).copy(alpha = 0.5f), style = Stroke(size.width * 0.05f))
            drawPath(trace, Color(1f, 0.88f, 0.62f), style = Stroke(maxOf(0.8f, size.width * 0.014f)))
            drawRect(
                Brush.radialGradient(
                    0f to Color.Transparent,
                    0.6f to Color.Transparent,
                    1f to Color.Black.copy(alpha = 0.55f),
                    center = center,
                    radius = maxOf(size.width, size.height) * 0.52f,
                ),
            )
            drawOval(Color.White.copy(alpha = 0.07f), Offset(size.width * 0.16f, size.height * 0.08f), Size(size.width * 0.4f, size.height * 0.2f))
        }
    }
}

// endregion
