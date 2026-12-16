package se.jaha.android.ui.onboarding

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.KSerializer
import okhttp3.RequestBody.Companion.toRequestBody
import se.jaha.android.AppContainer
import se.jaha.android.data.BackendClient
import se.jaha.android.data.BackendError
import se.jaha.android.data.PlacementAnswerRequest
import se.jaha.android.data.PlacementApplyResponse
import se.jaha.android.data.PlacementResponse
import se.jaha.android.data.PlacementResult
import se.jaha.android.data.PlacementSentence
import se.jaha.android.data.SessionState

/**
 * First launch without an account (iOS `OnboardingView`): a welcome, then an
 * optional placement test (at most five English sentences, graded by the
 * backend's Level assessor) that places the learner at a level and stage.
 * Everything runs on a guest account; signing in lives in Mer.
 */
class OnboardingViewModel(
    private val container: AppContainer,
    private val savedState: SavedStateHandle,
    val recommendationOnly: Boolean = false,
) : ViewModel() {
    sealed interface Step {
        data object Welcome : Step
        data object SignIn : Step
        data class Question(val sentence: PlacementSentence, val number: Int, val max: Int) : Step
        data class Result(val result: PlacementResult) : Step
    }

    var step by mutableStateOf<Step>(Step.Welcome)
        private set
    private var _answer by mutableStateOf(savedState.get<String>(KEY_ANSWER).orEmpty())
    var answer: String
        get() = _answer
        set(value) {
            _answer = value
            savedState[KEY_ANSWER] = value
        }
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    private var assessmentId: String?
        get() = savedState.get<String>(KEY_ASSESSMENT_ID)
        set(value) {
            if (value == null) savedState.remove<String>(KEY_ASSESSMENT_ID) else savedState[KEY_ASSESSMENT_ID] = value
        }
    private var finished = false
    private var wasBackgrounded = false
    private val backend get() = container.backend
    private val session get() = container.sessionStore

    init {
        val savedId = assessmentId
        if (savedId != null) {
            reconcileStatus(allowSilentResetOnNotFound = true)
        } else if (recommendationOnly) {
            startTest()
        }
    }

    fun onBackground() {
        wasBackgrounded = true
    }

    fun onForeground() {
        if (!wasBackgrounded) return
        wasBackgrounded = false
        if (!busy && assessmentId != null) {
            reconcileStatus(allowSilentResetOnNotFound = false)
        }
    }

    fun showSignIn() {
        error = null
        step = Step.SignIn
    }

    fun backToWelcome() {
        step = Step.Welcome
    }

    /** After sign-out the next learner on this device starts from the welcome again. */
    fun resetIfFinished() {
        if (!finished) return
        finished = false
        assessmentId = null
        answer = ""
        error = null
        step = Step.Welcome
    }

    fun startTest() = launchStep {
        if (!recommendationOnly) ensureGuestSession()
        val query = if (recommendationOnly) mapOf("recommendation_only" to "true") else emptyMap()
        val response = postEmpty("/me/placement", PlacementResponse.serializer(), query)
        assessmentId = response.assessmentId
        answer = ""
        show(response)
    }

    fun submit(skipped: Boolean) {
        val question = step as? Step.Question ?: return
        val id = assessmentId ?: return
        val text = if (skipped) "" else answer.trim()
        launchStep {
            val response: PlacementResponse = try {
                backend.post(
                    "/me/placement/$id/answers",
                    PlacementAnswerRequest(question.number, text, skipped),
                )
            } catch (conflict: BackendError.Api) {
                if (conflict.status != 409) throw conflict
                pollUntilAdvanced(id, question.number)
            }
            if (response.status != "asking" || response.questionNumber > question.number) {
                answer = ""
            }
            show(response)
        }
    }

    fun applyPlacement() {
        if (recommendationOnly) return
        val id = assessmentId ?: return
        launchStep {
            postEmpty("/me/placement/$id/apply", PlacementApplyResponse.serializer())
            // Load the marked-done lessons first, so the path opens on the placed lesson.
            runCatching { container.progress.refresh() }
            finish()
        }
    }

    fun startFromBeginning() = launchStep {
        if (recommendationOnly) return@launchStep
        ensureGuestSession()
        finish()
    }

    private fun reconcileStatus(allowSilentResetOnNotFound: Boolean) {
        val id = assessmentId ?: return
        if (busy) return
        val previousQuestion = (step as? Step.Question)?.number
        busy = true
        viewModelScope.launch {
            try {
                if (!recommendationOnly) ensureGuestSession()
                val response: PlacementResponse = backend.get("/me/placement/$id")
                error = null
                if (previousQuestion != null && (response.status != "asking" || response.questionNumber > previousQuestion)) {
                    answer = ""
                }
                show(response)
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (api: BackendError.Api) {
                if (api.status == 404) {
                    assessmentId = null
                    if (allowSilentResetOnNotFound) {
                        step = Step.Welcome
                        if (recommendationOnly) {
                            busy = false
                            startTest()
                            return@launch
                        }
                    }
                }
            } catch (_: Exception) {
                // Keep existing state and typed draft for manual retry.
            } finally {
                busy = false
            }
        }
    }

    private suspend fun pollUntilAdvanced(id: String, previousQuestion: Int): PlacementResponse {
        var latest: PlacementResponse = backend.get("/me/placement/$id")
        repeat(15) {
            if (latest.status != "asking" || latest.questionNumber > previousQuestion) return latest
            delay(1000)
            latest = backend.get("/me/placement/$id")
        }
        return latest
    }

    private fun finish() {
        finished = true
        assessmentId = null
        answer = ""
        session.completeOnboarding()
    }

    private suspend fun <T> postEmpty(path: String, serializer: KSerializer<T>, query: Map<String, String> = emptyMap()): T {
        val response = backend.send("POST", path, query = query, body = "{}".toRequestBody(BackendClient.JSON))
        return backend.decode(serializer, response.body)
    }

    private suspend fun ensureGuestSession() {
        if (session.state.value is SessionState.SignedIn && session.token() != null) return
        session.authenticateGuest(backend)
    }

    private fun show(response: PlacementResponse) {
        val sentence = response.sentence
        val result = response.result
        if (response.status == "asking" && sentence != null) {
            step = Step.Question(sentence, response.questionNumber, response.maxQuestions)
        } else if (result != null) {
            if (recommendationOnly) assessmentId = null
            step = Step.Result(result)
        }
    }

    private fun launchStep(action: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        viewModelScope.launch {
            error = try {
                action()
                null
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (failure: BackendError.Api) {
                if (failure.status == 429) failure.detail else GENERIC_ERROR
            } catch (_: Exception) {
                GENERIC_ERROR
            } finally {
                busy = false
            }
        }
    }

    private companion object {
        const val GENERIC_ERROR = "Något gick fel. Kontrollera anslutningen och försök igen."
        const val KEY_ASSESSMENT_ID = "placement_assessment_id"
        const val KEY_ANSWER = "placement_answer"
    }
}
