package se.jaha.android.ui.speaking

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import se.jaha.android.AppContainer
import se.jaha.android.data.BackendError
import se.jaha.android.data.SpeakingClient

sealed interface Connection {
    data object Idle : Connection
    data object Preparing : Connection
    data object Active : Connection
    data object Ending : Connection
    data object Completed : Connection
    data class Failed(val message: String) : Connection
}

enum class TurnPhase { WaitingForTutor, TutorSpeaking, LearnerTurn, Recording }

/** Port of iOS `SpeakingPracticeViewModel`. */
class SpeakingViewModel(private val container: AppContainer, private val lessonId: String) : ViewModel() {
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
    var hasPlan by mutableStateOf(false)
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

    private var client: SpeakingClient? = null
    private var turnJob: Job? = null
    private var hintJob: Job? = null
    private var translationJob: Job? = null
    private var timeoutJob: Job? = null
    private var recordLimitJob: Job? = null
    private var startJob: Job? = null

    init {
        viewModelScope.launch {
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
        microphoneDenied = false
        notice = null
        tutorText = null
        tutorTextRevealed = false
        clearReplyHint()
        clearTranslation()
        connection = Connection.Preparing
        phase = TurnPhase.WaitingForTutor
        openingWaitStartedAt = System.currentTimeMillis()
        expectedOpeningWait = DEFAULT_OPENING_WAIT
        hasOpeningEstimate = false
        countdown = null
        startJob = viewModelScope.launch {
            val speaking = SpeakingClient(container.backend)
            client = speaking
            try {
                val info = speaking.start(lessonId)
                scheduleTimeout(info.timeoutSeconds)
                info.expectedWaitSeconds?.let {
                    // The server's estimate counts from its start; restart the strip with it.
                    openingWaitStartedAt = System.currentTimeMillis()
                    expectedOpeningWait = it.coerceAtLeast(1)
                }
                hasOpeningEstimate = true
                connection = Connection.Active
                runTurn(null)
            } catch (e: CancellationException) {
                withContext(NonCancellable) { stopClient() }
                clearOpening()
                connection = Connection.Idle
                throw e
            } catch (e: Exception) {
                stopClient()
                clearOpening()
                connection = Connection.Failed(message(e))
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
        turnJob = viewModelScope.launch {
            speaking.replayLastTutorSpeech()
            if (connection == Connection.Active) phase = TurnPhase.LearnerTurn
        }
    }

    fun replyHintTapped() {
        if (replyHintRevealed) { replyHintRevealed = false; return }
        if (replyHint != null) { replyHintRevealed = true; return }
        val speaking = client ?: return
        if (!canRequestReplyHint || loadingReplyHint) return
        loadingReplyHint = true
        notice = null
        hintJob = viewModelScope.launch {
            try {
                val text = speaking.suggestReply().trim()
                replyHint = text.ifEmpty { null }
                replyHintRevealed = replyHint != null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                notice = message(e)
            } finally {
                loadingReplyHint = false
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
                if (waitingForTranslation) notice = message(e)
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
    }

    suspend fun end() {
        if (connection == Connection.Ending || connection == Connection.Completed) return
        connection = Connection.Ending
        cancelTimers()
        startJob?.cancel()
        turnJob?.cancel()
        turnJob = null
        clearReplyHint()
        clearTranslation()
        withContext(NonCancellable) { stopClient() }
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
        runTurn(recording.wav)
    }

    private fun runTurn(audio: ByteArray?) {
        val speaking = client ?: return
        phase = TurnPhase.WaitingForTutor
        val before: (suspend () -> Unit)? = if (audio == null) ({ countDownToOpening() }) else null
        turnJob = viewModelScope.launch {
            try {
                val complete = speaking.performTurn(audio, before) { text ->
                    tutorText = text.ifEmpty { null }
                    tutorTextRevealed = false
                    clearReplyHint()
                    clearTranslation()
                    phase = TurnPhase.TutorSpeaking
                }
                if (connection != Connection.Active) return@launch
                if (complete) completePractice() else phase = TurnPhase.LearnerTurn
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (connection != Connection.Active) return@launch
                when {
                    e is BackendError.Api && e.status == 404 -> fail("This Speaking practice has ended. Please start again.")
                    audio == null -> fail(message(e))
                    else -> {
                        notice = message(e)
                        phase = TurnPhase.LearnerTurn
                    }
                }
            }
        }
    }

    private suspend fun countDownToOpening() {
        openingWaitStartedAt = null
        for (value in listOf(3, 2, 1)) {
            countdown = value
            delay(1000)
        }
        countdown = null
    }

    private suspend fun completePractice() {
        connection = Connection.Completed
        cancelTimers()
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
        stopClient()
        runCatching { container.progress.refresh() }
    }

    private suspend fun fail(message: String) {
        connection = Connection.Ending
        cancelTimers()
        stopClient()
        clearOpening()
        phase = TurnPhase.WaitingForTutor
        connection = Connection.Failed(message)
    }

    private fun scheduleTimeout(seconds: Int) {
        timeoutJob?.cancel()
        timeoutJob = viewModelScope.launch {
            delay(seconds.coerceIn(1, 600) * 1000L)
            fail("This Speaking practice reached the 10-minute safety limit.")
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

    private suspend fun stopClient() {
        val active = client
        client = null
        active?.stop()
    }

    private fun message(e: Exception) = when (e) {
        is BackendError.Api -> e.detail
        is BackendError.Network -> "Ingen anslutning. Försök igen."
        else -> e.message ?: "Något gick fel."
    }

    override fun onCleared() {
        val active = client
        client = null
        if (active != null) {
            // viewModelScope is gone; end the server session on the app scope.
            container.appScope.launch { active.stop() }
        }
    }

    companion object {
        const val DEFAULT_OPENING_WAIT = 6
        const val MIN_RECORDING_SECONDS = 0.5
        const val MAX_RECORDING_MS = 60_000L
        const val FINAL_TRANSLATION_MS = 8_000L
    }
}
