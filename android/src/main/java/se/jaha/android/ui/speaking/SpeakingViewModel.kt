package se.jaha.android.ui.speaking

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import se.jaha.android.AppContainer
import se.jaha.android.data.BackendError
import se.jaha.android.data.SpeakingClient
import se.jaha.android.service.MediaPlaybackService
import java.util.UUID

sealed interface Connection {
    data object Idle : Connection
    data object Preparing : Connection
    data object Active : Connection
    data object Ending : Connection
    data object Completed : Connection
    data class Failed(val message: String) : Connection
}

enum class TurnPhase { WaitingForTutor, TutorSpeaking, LearnerTurn, Recording }

/** Port of iOS `SpeakingPracticeViewModel`, non-destructive across backgrounding & process death. */
class SpeakingViewModel(
    private val container: AppContainer,
    private val lessonId: String,
    private val savedState: SavedStateHandle,
) : ViewModel() {
    var connection by mutableStateOf<Connection>(Connection.Idle)
        private set
    var phase by mutableStateOf(TurnPhase.WaitingForTutor)
        private set
    var notice by mutableStateOf<String?>(null)
        private set
    var tutorText by mutableStateOf<String?>(null)
        private set
    var tutorTextRevealed by mutableStateOf(false)
    var replyHint by mutableStateOf<String?>(null)
        private set
    var replyHintRevealed by mutableStateOf(false)
    var loadingReplyHint by mutableStateOf(false)
        private set
    var replyHintTranslation by mutableStateOf<String?>(null)
        private set
    var replyHintTranslationRevealed by mutableStateOf(false)
        private set
    var waitingForReplyHintTranslation by mutableStateOf(false)
        private set
    var tutorTranslation by mutableStateOf<String?>(null)
        private set
    var translationRevealed by mutableStateOf(false)
        private set
    var waitingForTranslation by mutableStateOf(false)
        private set
    var microphoneDenied by mutableStateOf(false)
        private set
    var openingWaitStartedAt by mutableStateOf<Long?>(null)
        private set
    var expectedOpeningWait by mutableStateOf(DEFAULT_OPENING_WAIT)
        private set
    /** The server's estimate has arrived; until then the strip says "Ansluter…". */
    var hasOpeningEstimate by mutableStateOf(false)
        private set
    var countdown by mutableStateOf<Int?>(null)
        private set
    /** From the ready list until the plan status call has answered. */
    var hasPlan by mutableStateOf(container.readyLessons.hasSpeakingPlan(lessonId))
        private set
    /** The plan status call has answered (or failed); the walkthrough card waits for it. */
    var planChecked by mutableStateOf(false)
        private set
    var recreatingPlan by mutableStateOf(false)
        private set
    var planRecreated by mutableStateOf(false)
        private set
    var planNotice by mutableStateOf<String?>(null)
        private set

    private val lessonNumber: Int?
        get() = container.curriculum.state.value.lessons.firstOrNull { it.id == lessonId }?.number

    private var client: SpeakingClient? = null
    private var turnJob: Job? = null
    private var reconcileJob: Job? = null
    private var hintJob: Job? = null
    private var hintTranslationJob: Job? = null
    private var translationJob: Job? = null
    private var timeoutJob: Job? = null
    private var recordLimitJob: Job? = null
    private var startJob: Job? = null

    private var inBackground = false
    private var expiresAtMs: Long? = null
    private var lastCommittedTurnNumber = 0
    private var lastPlayedTurnNumber = 0
    private var pendingLearnerTurn: Pair<String, ByteArray>? = null
    private var needsForegroundReconciliation = false

    init {
        viewModelScope.launch {
            resumeSavedSessionIfAvailable()
            runCatching { SpeakingClient.planStatus(container.backend, lessonId) }
                .onSuccess { hasPlan = it.exists && !it.generating }
            planChecked = true
        }
    }

    val showsRecreatePlan get() = connection == Connection.Idle && (hasPlan || recreatingPlan)
    val canRecreatePlan get() = connection == Connection.Idle && hasPlan && !recreatingPlan
    val canRetry get() = connection is Connection.Failed && !microphoneDenied
    val canReplayTutor get() = connection == Connection.Active && phase == TurnPhase.LearnerTurn && tutorText != null
    private val canRequestReplyHint
        get() = connection == Connection.Active && (phase == TurnPhase.LearnerTurn || phase == TurnPhase.Recording) && tutorText != null
    val replyHintKeyEnabled get() = replyHint != null || (canRequestReplyHint && !loadingReplyHint)
    val talkEnabled get() = connection == Connection.Active && (phase == TurnPhase.LearnerTurn || phase == TurnPhase.Recording)
    val preparingOpening
        get() = openingWaitStartedAt != null && (connection == Connection.Preparing || connection == Connection.Active)

    fun onBackground() {
        if (inBackground) return
        inBackground = true
        when (connection) {
            Connection.Active -> when (phase) {
                TurnPhase.Recording -> {
                    recordLimitJob?.cancel()
                    recordLimitJob = null
                    client?.cancelRecording()
                    phase = TurnPhase.LearnerTurn
                    notice = "Inspelningen avbröts i bakgrunden. Tryck för att prata igen."
                    MediaPlaybackService.stop(container.appContext)
                }
                TurnPhase.LearnerTurn -> {
                    if (turnJob?.isActive != true) {
                        MediaPlaybackService.stop(container.appContext)
                    }
                }
                TurnPhase.WaitingForTutor, TurnPhase.TutorSpeaking -> {
                    // Keep MediaPlaybackService running so Android 14-16 does not freeze AudioTrack / OkHttp.
                }
            }
            Connection.Preparing -> {
                // Keep MediaPlaybackService running while opening turn prepares.
            }
            else -> Unit
        }
    }

    fun onForeground() {
        val wasBackgrounded = inBackground
        inBackground = false
        if (!wasBackgrounded) return
        if (connection != Connection.Active && connection != Connection.Preparing) return

        // Never interrupt a healthy in-flight `startJob` or `turnJob`.
        if (startJob?.isActive == true || turnJob?.isActive == true) return

        if (needsForegroundReconciliation) {
            scheduleReconciliation()
        } else if (connection == Connection.Active && phase == TurnPhase.LearnerTurn) {
            refreshSessionStatusQuietly()
        }
    }

    fun recreatePlan() {
        if (!canRecreatePlan) return
        recreatingPlan = true
        planNotice = null
        viewModelScope.launch {
            try {
                SpeakingClient.regeneratePlan(container.backend, lessonId)
                hasPlan = false
                planRecreated = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                planNotice = "Planen kunde inte skapas om: ${message(e)}"
            } finally {
                recreatingPlan = false
            }
        }
    }

    /** Called by the screen when RECORD_AUDIO was refused. */
    fun microphoneRefused() {
        microphoneDenied = true
        connection = Connection.Failed("Appen behöver tillgång till mikrofonen för talövningen.")
    }

    fun start() {
        if (connection != Connection.Idle && !canRetry) return
        cancelTimers()
        reconcileJob?.cancel()
        reconcileJob = null
        microphoneDenied = false
        notice = null
        tutorText = null
        tutorTextRevealed = false
        lastCommittedTurnNumber = 0
        lastPlayedTurnNumber = 0
        pendingLearnerTurn = null
        needsForegroundReconciliation = false
        expiresAtMs = null
        clearReplyHint()
        clearTranslation()
        connection = Connection.Preparing
        phase = TurnPhase.WaitingForTutor
        openingWaitStartedAt = System.currentTimeMillis()
        expectedOpeningWait = DEFAULT_OPENING_WAIT
        hasOpeningEstimate = false
        countdown = null

        // Start FGS while the screen is visible so backgrounding mid-preparation keeps network & AudioTrack alive.
        MediaPlaybackService.acquireSpeaking(container.appContext, lessonNumber)

        startJob = viewModelScope.launch {
            val speaking = createClient()
            client = speaking
            try {
                val info = speaking.start(lessonId)
                val deadline = System.currentTimeMillis() + info.timeoutSeconds.coerceIn(1, 600) * 1000L
                expiresAtMs = deadline
                scheduleTimeout(deadline)
                saveSessionHandle(info.sessionId)
                info.expectedWaitSeconds?.let {
                    // The server's estimate counts from its start; restart the strip with it.
                    openingWaitStartedAt = System.currentTimeMillis()
                    expectedOpeningWait = it.coerceAtLeast(1)
                }
                hasOpeningEstimate = true
                connection = Connection.Active
                runTurn(audio = null, clientTurnId = "opening")
            } catch (e: CancellationException) {
                withContext(NonCancellable) { stopClient(notifyServer = true) }
                clearSessionHandle()
                clearOpening()
                connection = Connection.Idle
                throw e
            } catch (e: Exception) {
                if (inBackground) {
                    needsForegroundReconciliation = true
                    MediaPlaybackService.stop(container.appContext)
                    return@launch
                }
                stopClient(notifyServer = true)
                clearSessionHandle()
                clearOpening()
                connection = Connection.Failed(message(e))
            } finally {
                startJob = null
            }
        }
    }

    fun retry() {
        viewModelScope.launch {
            end()
            start()
        }
    }

    fun talkTapped() {
        val speaking = client ?: return
        if (connection != Connection.Active) return
        when (phase) {
            TurnPhase.LearnerTurn -> try {
                speaking.startRecording()
                notice = null
                phase = TurnPhase.Recording
                recordLimitJob = viewModelScope.launch {
                    delay(MAX_RECORDING_MS)
                    if (phase == TurnPhase.Recording) finishRecording()
                }
            } catch (e: Exception) {
                notice = message(e)
            }
            TurnPhase.Recording -> finishRecording()
            else -> Unit
        }
    }

    fun replayTapped() {
        val speaking = client ?: return
        if (!canReplayTutor) return
        notice = null
        phase = TurnPhase.TutorSpeaking
        MediaPlaybackService.acquireSpeaking(container.appContext, lessonNumber)
        turnJob = viewModelScope.launch {
            try {
                speaking.replayLastTutorSpeech()
                if (connection == Connection.Active) {
                    phase = TurnPhase.LearnerTurn
                    if (inBackground) MediaPlaybackService.stop(container.appContext)
                }
            } finally {
                turnJob = null
            }
        }
    }

    fun replyHintTapped() {
        if (replyHintRevealed) { replyHintRevealed = false; return }
        if (replyHint != null) {
            replyHintRevealed = true
            loadReplyHintTranslation()
            return
        }
        val speaking = client ?: return
        if (!canRequestReplyHint || loadingReplyHint) return
        loadingReplyHint = true
        notice = null
        hintJob = viewModelScope.launch {
            try {
                val text = speaking.suggestReply().trim()
                replyHint = text.ifEmpty { null }
                replyHintRevealed = replyHint != null
                if (replyHint != null) loadReplyHintTranslation()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!inBackground) notice = message(e)
            } finally {
                loadingReplyHint = false
            }
        }
    }

    fun replyHintTranslationTapped() {
        if (replyHintTranslationRevealed) { replyHintTranslationRevealed = false; return }
        if (replyHintTranslation != null) { replyHintTranslationRevealed = true; return }
        waitingForReplyHintTranslation = true
        loadReplyHintTranslation()
    }

    private fun loadReplyHintTranslation() {
        if (replyHintTranslation != null || hintTranslationJob != null) return
        val speaking = client
        val hint = replyHint
        if (speaking == null || hint == null) {
            waitingForReplyHintTranslation = false
            return
        }
        hintTranslationJob = viewModelScope.launch {
            try {
                val result = speaking.translateReplyHint()
                val translation = result.translation.trim()
                if (result.text.trim() == hint.trim() && translation.isNotEmpty()) {
                    replyHintTranslation = translation
                    if (waitingForReplyHintTranslation) replyHintTranslationRevealed = true
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (waitingForReplyHintTranslation && !inBackground) notice = message(e)
            } finally {
                waitingForReplyHintTranslation = false
                hintTranslationJob = null
            }
        }
    }

    fun tutorTextTapped() {
        tutorTextRevealed = !tutorTextRevealed
        if (tutorTextRevealed) loadTranslation()
    }

    fun translationTapped() {
        if (translationRevealed) { translationRevealed = false; return }
        if (tutorTranslation != null) { translationRevealed = true; return }
        waitingForTranslation = true
        loadTranslation()
    }

    fun hideRevealed() {
        tutorTextRevealed = false
        replyHintRevealed = false
    }

    private fun loadTranslation() {
        if (tutorTranslation != null || translationJob != null) return
        val speaking = client
        val line = tutorText
        if (speaking == null || line == null) {
            waitingForTranslation = false
            return
        }
        translationJob = viewModelScope.launch {
            try {
                val result = speaking.translateTutorLine()
                val translation = result.translation.trim()
                if (result.text.trim() == line.trim() && translation.isNotEmpty()) {
                    tutorTranslation = translation
                    if (waitingForTranslation) translationRevealed = true
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (waitingForTranslation && !inBackground) notice = message(e)
            } finally {
                waitingForTranslation = false
                translationJob = null
            }
        }
    }

    private fun clearTranslation() {
        translationJob?.cancel()
        translationJob = null
        tutorTranslation = null
        translationRevealed = false
        waitingForTranslation = false
    }

    private fun clearReplyHint() {
        hintJob?.cancel()
        hintJob = null
        replyHint = null
        replyHintRevealed = false
        loadingReplyHint = false
        hintTranslationJob?.cancel()
        hintTranslationJob = null
        replyHintTranslation = null
        replyHintTranslationRevealed = false
        waitingForReplyHintTranslation = false
    }

    suspend fun end() {
        if (connection == Connection.Ending || connection == Connection.Completed) return
        connection = Connection.Ending
        cancelTimers()
        startJob?.cancel()
        startJob = null
        turnJob?.cancel()
        turnJob = null
        reconcileJob?.cancel()
        reconcileJob = null
        pendingLearnerTurn = null
        needsForegroundReconciliation = false
        clearSessionHandle()
        clearReplyHint()
        clearTranslation()
        withContext(NonCancellable) { stopClient(notifyServer = true) }
        clearOpening()
        phase = TurnPhase.WaitingForTutor
        connection = Connection.Idle
    }

    private fun finishRecording() {
        recordLimitJob?.cancel()
        recordLimitJob = null
        val recording = client?.finishRecording()
        if (recording == null || recording.seconds < MIN_RECORDING_SECONDS) {
            notice = "That was too short. Tap, speak, then tap again."
            phase = TurnPhase.LearnerTurn
            return
        }
        val turnId = UUID.randomUUID().toString().lowercase()
        pendingLearnerTurn = turnId to recording.wav
        runTurn(audio = recording.wav, clientTurnId = turnId)
    }

    private fun runTurn(audio: ByteArray?, clientTurnId: String?) {
        val speaking = client ?: return
        phase = TurnPhase.WaitingForTutor
        // Keep FGS active while the turn is in flight and while the tutor speaks in background.
        if (!inBackground) {
            MediaPlaybackService.acquireSpeaking(container.appContext, lessonNumber)
        }
        val before: (suspend () -> Unit)? = if (audio == null) ({ countDownToOpening() }) else null
        turnJob = viewModelScope.launch {
            try {
                val result = speaking.performTurn(
                    audio = audio,
                    clientTurnId = clientTurnId,
                    beforeSpeech = before,
                    onTurnCommitted = { number, text ->
                        if (number != null) lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, number)
                        if (text.isNotEmpty()) tutorText = text
                        pendingLearnerTurn = null
                    },
                ) { text ->
                    tutorText = text.ifEmpty { null }
                    tutorTextRevealed = false
                    clearReplyHint()
                    clearTranslation()
                    phase = TurnPhase.TutorSpeaking
                }
                if (connection != Connection.Active) return@launch
                pendingLearnerTurn = null
                val played = result.turnNumber ?: lastCommittedTurnNumber
                lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, played)
                lastPlayedTurnNumber = maxOf(lastPlayedTurnNumber, played)
                saveSessionHandle(speaking.currentSessionId)
                if (result.practiceComplete) {
                    completePractice()
                } else {
                    phase = TurnPhase.LearnerTurn
                    if (inBackground) MediaPlaybackService.stop(container.appContext)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (connection != Connection.Active) return@launch
                handleTurnFailure(e, wasOpening = audio == null)
            } finally {
                turnJob = null
            }
        }
    }

    private suspend fun handleTurnFailure(e: Exception, wasOpening: Boolean) {
        if (e is BackendError.Api && e.status == 404) {
            fail("Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.", notifyServer = false)
            return
        }
        if (inBackground) {
            needsForegroundReconciliation = true
            MediaPlaybackService.stop(container.appContext)
            return
        }
        if (wasOpening && lastCommittedTurnNumber == 0) {
            fail(message(e), notifyServer = true)
            return
        }
        if (lastCommittedTurnNumber > lastPlayedTurnNumber) {
            needsForegroundReconciliation = true
            scheduleReconciliation()
            return
        }
        pendingLearnerTurn = null
        notice = message(e)
        phase = TurnPhase.LearnerTurn
    }

    private suspend fun resumeSavedSessionIfAvailable() {
        val savedSessionId = savedState.get<String>(KEY_SESSION_ID) ?: return
        val savedExpiresAt = savedState.get<Long>(KEY_EXPIRES_AT) ?: 0L
        if (savedExpiresAt <= System.currentTimeMillis()) {
            clearSessionHandle()
            return
        }
        val speaking = createClient()
        speaking.resumeSession(lessonId, savedSessionId)
        client = speaking
        lastCommittedTurnNumber = savedState.get<Int>(KEY_LAST_TURN) ?: 0
        lastPlayedTurnNumber = lastCommittedTurnNumber
        tutorText = savedState.get<String>(KEY_TUTOR_TEXT)
        expiresAtMs = savedExpiresAt
        scheduleTimeout(savedExpiresAt)
        connection = Connection.Active
        phase = TurnPhase.WaitingForTutor
        performReconciliation(isInitialProcessRestore = true)
    }

    private fun scheduleReconciliation() {
        if (reconcileJob?.isActive == true) return
        reconcileJob = viewModelScope.launch {
            performReconciliation(isInitialProcessRestore = false)
        }
    }

    private fun refreshSessionStatusQuietly() {
        val speaking = client ?: return
        if (reconcileJob?.isActive == true) return
        reconcileJob = viewModelScope.launch {
            try {
                val status = speaking.sessionStatus()
                if (connection != Connection.Active) return@launch
                val deadline = System.currentTimeMillis() + status.remainingSeconds.coerceAtLeast(1) * 1000L
                expiresAtMs = deadline
                scheduleTimeout(deadline)
                saveSessionHandle(speaking.currentSessionId)
                if (status.status == "completed") {
                    completePractice()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: BackendError.Api) {
                if (e.status == 404) {
                    fail("Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.", notifyServer = false)
                }
            } catch (_: Exception) {
                // Ignore transient status refresh error when already idle on LearnerTurn.
            } finally {
                reconcileJob = null
            }
        }
    }

    private suspend fun performReconciliation(isInitialProcessRestore: Boolean) {
        try {
            if (client?.currentSessionId == null && connection == Connection.Preparing) {
                needsForegroundReconciliation = false
                connection = Connection.Idle
                start()
                return
            }
            val speaking = client ?: return
            val status = speaking.sessionStatus()
            needsForegroundReconciliation = false

            val deadline = System.currentTimeMillis() + status.remainingSeconds.coerceAtLeast(1) * 1000L
            expiresAtMs = deadline
            scheduleTimeout(deadline)
            connection = Connection.Active

            if (status.status == "completed") {
                if (status.turnNumber > lastPlayedTurnNumber && status.hasLatestAudio) {
                    phase = TurnPhase.WaitingForTutor
                    runCatching {
                        speaking.recoverLatestTurn(
                            beforeSpeech = null,
                            onTurnCommitted = { number, text ->
                                if (number != null) lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, number)
                                if (text.isNotEmpty()) tutorText = text
                            },
                        ) { text ->
                            tutorText = text.ifEmpty { tutorText }
                            tutorTextRevealed = false
                            clearReplyHint()
                            clearTranslation()
                            phase = TurnPhase.TutorSpeaking
                        }
                    }
                    lastPlayedTurnNumber = maxOf(lastPlayedTurnNumber, status.turnNumber)
                } else if (!status.latestTutorText.isNullOrBlank()) {
                    tutorText = status.latestTutorText
                }
                pendingLearnerTurn = null
                completePractice()
                return
            }

            if (status.status == "turn_in_progress" || (status.turnNumber > lastPlayedTurnNumber && status.hasLatestAudio)) {
                phase = TurnPhase.WaitingForTutor
                val shouldCountDown = status.turnNumber <= 1 && lastPlayedTurnNumber == 0
                val before: (suspend () -> Unit)? = if (shouldCountDown) ({ countDownToOpening() }) else null
                val recovered = speaking.recoverLatestTurn(
                    beforeSpeech = before,
                    onTurnCommitted = { number, text ->
                        if (number != null) lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, number)
                        if (text.isNotEmpty()) tutorText = text
                        pendingLearnerTurn = null
                    },
                ) { text ->
                    clearOpening()
                    tutorText = text.ifEmpty { tutorText }
                    tutorTextRevealed = false
                    clearReplyHint()
                    clearTranslation()
                    phase = TurnPhase.TutorSpeaking
                }
                if (recovered != null) {
                    clearOpening()
                    pendingLearnerTurn = null
                    val played = recovered.turnNumber ?: status.turnNumber
                    lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, played)
                    lastPlayedTurnNumber = maxOf(lastPlayedTurnNumber, played)
                    saveSessionHandle(speaking.currentSessionId)
                    if (recovered.practiceComplete) {
                        completePractice()
                    } else {
                        phase = TurnPhase.LearnerTurn
                        if (inBackground) MediaPlaybackService.stop(container.appContext)
                    }
                    return
                }
            }

            if (status.status == "preparing_plan" || (status.turnNumber == 0 && status.status == "awaiting_learner")) {
                if (openingWaitStartedAt == null) openingWaitStartedAt = System.currentTimeMillis()
                runTurn(audio = null, clientTurnId = "opening")
                return
            }

            val pending = pendingLearnerTurn
            if (pending != null && status.latestClientTurnId != pending.first) {
                runTurn(audio = pending.second, clientTurnId = pending.first)
                return
            }

            pendingLearnerTurn = null
            clearOpening()
            if (!status.latestTutorText.isNullOrBlank() && tutorText == null) {
                tutorText = status.latestTutorText
            }
            lastCommittedTurnNumber = maxOf(lastCommittedTurnNumber, status.turnNumber)
            lastPlayedTurnNumber = maxOf(lastPlayedTurnNumber, status.turnNumber)
            saveSessionHandle(speaking.currentSessionId)
            phase = TurnPhase.LearnerTurn
            if (inBackground) MediaPlaybackService.stop(container.appContext)
        } catch (e: CancellationException) {
            throw e
        } catch (e: BackendError.Api) {
            if (e.status == 404) {
                clearSessionHandle()
                if (isInitialProcessRestore) {
                    cancelTimers()
                    stopClient(notifyServer = false)
                    clearOpening()
                    connection = Connection.Idle
                } else {
                    fail("Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.", notifyServer = false)
                }
            } else {
                handleReconcileError(e, isInitialProcessRestore)
            }
        } catch (e: Exception) {
            handleReconcileError(e, isInitialProcessRestore)
        } finally {
            reconcileJob = null
        }
    }

    private suspend fun handleReconcileError(e: Exception, isInitialProcessRestore: Boolean) {
        when {
            inBackground -> {
                needsForegroundReconciliation = true
                MediaPlaybackService.stop(container.appContext)
            }
            isInitialProcessRestore -> {
                cancelTimers()
                stopClient(notifyServer = false)
                clearOpening()
                connection = Connection.Idle
            }
            lastPlayedTurnNumber > 0 -> {
                clearOpening()
                notice = message(e)
                phase = TurnPhase.LearnerTurn
            }
            else -> fail(message(e), notifyServer = true)
        }
    }

    private fun createClient(): SpeakingClient =
        SpeakingClient(container.backend, container.appContext).apply {
            onRecordingInterrupted = {
                viewModelScope.launch {
                    if (connection == Connection.Active && phase == TurnPhase.Recording) {
                        recordLimitJob?.cancel()
                        recordLimitJob = null
                        phase = TurnPhase.LearnerTurn
                        notice = "Inspelningen avbröts. Tryck för att prata igen."
                    }
                }
            }
        }

    private suspend fun countDownToOpening() {
        openingWaitStartedAt = null
        hasOpeningEstimate = false
        if (inBackground) {
            countdown = null
            return
        }
        for (value in listOf(3, 2, 1)) {
            if (inBackground) break
            countdown = value
            delay(1000)
        }
        countdown = null
    }

    private suspend fun completePractice() {
        connection = Connection.Completed
        cancelTimers()
        clearSessionHandle()
        // The final line stays on screen with its EN key; fetch its translation before closing.
        val speaking = client
        val line = tutorText
        if (tutorTranslation == null && speaking != null && line != null) {
            translationJob?.cancel()
            translationJob = null
            val result = withTimeoutOrNull(FINAL_TRANSLATION_MS) { runCatching { speaking.translateTutorLine() }.getOrNull() }
            val translation = result?.translation?.trim().orEmpty()
            if (result != null && result.text.trim() == line.trim() && translation.isNotEmpty()) {
                tutorTranslation = translation
                if (waitingForTranslation) translationRevealed = true
            }
            waitingForTranslation = false
        }
        stopClient(notifyServer = true)
        runCatching { container.progress.refresh() }
    }

    private suspend fun fail(message: String, notifyServer: Boolean = true) {
        connection = Connection.Ending
        cancelTimers()
        clearSessionHandle()
        stopClient(notifyServer = notifyServer)
        clearOpening()
        phase = TurnPhase.WaitingForTutor
        connection = Connection.Failed(message)
    }

    private fun scheduleTimeout(deadlineMs: Long) {
        timeoutJob?.cancel()
        val remaining = (deadlineMs - System.currentTimeMillis()).coerceIn(1_000L, 600_000L)
        timeoutJob = viewModelScope.launch {
            delay(remaining)
            val currentDeadline = expiresAtMs
            if (currentDeadline != null && System.currentTimeMillis() < currentDeadline - 500L) {
                scheduleTimeout(currentDeadline)
                return@launch
            }
            fail("This Speaking practice reached the 10-minute safety limit.", notifyServer = true)
        }
    }

    private fun cancelTimers() {
        timeoutJob?.cancel()
        timeoutJob = null
        recordLimitJob?.cancel()
        recordLimitJob = null
    }

    private fun clearOpening() {
        openingWaitStartedAt = null
        hasOpeningEstimate = false
        countdown = null
    }

    private suspend fun stopClient(notifyServer: Boolean) {
        val active = client
        client = null
        MediaPlaybackService.releaseSpeaking(container.appContext)
        active?.stop(notifyServer = notifyServer)
    }

    private fun saveSessionHandle(sessionId: String?) {
        if (sessionId == null) return
        savedState[KEY_SESSION_ID] = sessionId
        savedState[KEY_LAST_TURN] = lastPlayedTurnNumber
        expiresAtMs?.let { savedState[KEY_EXPIRES_AT] = it }
        tutorText?.let { savedState[KEY_TUTOR_TEXT] = it }
    }

    private fun clearSessionHandle() {
        savedState.remove<String>(KEY_SESSION_ID)
        savedState.remove<Int>(KEY_LAST_TURN)
        savedState.remove<Long>(KEY_EXPIRES_AT)
        savedState.remove<String>(KEY_TUTOR_TEXT)
    }

    private fun message(e: Exception) = when (e) {
        is BackendError.Api -> e.detail
        is BackendError.Network -> "Ingen anslutning. Försök igen."
        else -> e.message ?: "Något gick fel."
    }

    override fun onCleared() {
        val active = client
        client = null
        MediaPlaybackService.releaseSpeaking(container.appContext)
        if (active != null) {
            // viewModelScope is gone; end the server session on the app scope.
            container.appScope.launch { active.stop(notifyServer = true) }
        }
    }

    companion object {
        const val DEFAULT_OPENING_WAIT = 6
        private const val MIN_RECORDING_SECONDS = 0.5
        private const val MAX_RECORDING_MS = 60_000L
        private const val FINAL_TRANSLATION_MS = 8_000L
        private const val KEY_SESSION_ID = "speaking_session_id"
        private const val KEY_LAST_TURN = "speaking_last_turn"
        private const val KEY_EXPIRES_AT = "speaking_expires_at"
        private const val KEY_TUTOR_TEXT = "speaking_tutor_text"
    }
}
