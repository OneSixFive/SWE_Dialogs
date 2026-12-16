package se.jaha.android.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import okhttp3.RequestBody.Companion.toRequestBody

object PracticeStatus {
    const val GENERATING = "generating"
    const val ACTIVE = "active"
    const val COMPLETED = "completed"
    const val ABANDONED = "abandoned"
    const val FAILED = "failed"
}

@Serializable
data class VocabularySummary(
    val id: String,
    @SerialName("course_level") val courseLevel: String,
    @SerialName("stage_number") val stageNumber: Int,
    val status: String,
    @SerialName("current_question_index") val currentQuestionIndex: Int,
    @SerialName("answered_count") val answeredCount: Int,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("completed_at") val completedAt: String? = null,
)

@Serializable
private data class VocabularyList(val practices: List<VocabularySummary>)

@Serializable
data class VocabularyQuestion(val id: String, @SerialName("sentence_en") val sentenceEn: String)

@Serializable
data class VocabularyQuiz(
    @SerialName("opening_text") val openingText: String? = null,
    val questions: List<VocabularyQuestion> = emptyList(),
)

@Serializable
data class VocabularyState(
    @SerialName("current_question_index") val currentQuestionIndex: Int = 0,
    @SerialName("answered_question_ids") val answeredQuestionIds: List<String> = emptyList(),
    val completed: Boolean? = null,
)

@Serializable
data class VocabularyMessage(
    val id: String,
    val role: String,
    val content: String,
    @SerialName("created_at") val createdAt: String = nowIso(),
) {
    val isUser get() = role == "user"
}

/** A whole practice. The server owns every field; the app only shows it and posts actions. */
@Serializable
data class VocabularyPractice(
    val id: String,
    @SerialName("course_level") val courseLevel: String,
    @SerialName("stage_number") val stageNumber: Int,
    val status: String,
    @SerialName("current_question_index") val currentQuestionIndex: Int,
    @SerialName("answered_count") val answeredCount: Int,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("completed_at") val completedAt: String? = null,
    val quiz: VocabularyQuiz? = null,
    val state: VocabularyState = VocabularyState(),
    val messages: List<VocabularyMessage> = emptyList(),
) {
    val summary
        get() = VocabularySummary(id, courseLevel, stageNumber, status, currentQuestionIndex, answeredCount, createdAt, updatedAt, completedAt)

    val isActive get() = status == PracticeStatus.ACTIVE

    val activeQuestion: VocabularyQuestion?
        get() = quiz?.questions?.getOrNull(state.currentQuestionIndex)

    /** iOS `canAdvance`: the current sentence has an answer. */
    val canAdvance: Boolean
        get() = isActive && activeQuestion?.id?.let { it in state.answeredQuestionIds } == true
}

@Serializable
private data class VocabularyMessageRequest(
    @SerialName("latest_user_message") val latestUserMessage: String,
    @SerialName("translation_lookup") val translationLookup: TranslationLookup? = null,
)

/** Port of iOS `VocabularyPracticeStore`: list + sessions, server-first. */
class VocabularyRepository(
    private val backend: BackendClient,
    private val appScope: CoroutineScope,
) {
    private val _practices = MutableStateFlow<List<VocabularySummary>>(emptyList())
    val practices: StateFlow<List<VocabularySummary>> = _practices.asStateFlow()
    private val _sessions = MutableStateFlow<Map<String, VocabularyPractice>>(emptyMap())
    val sessions: StateFlow<Map<String, VocabularyPractice>> = _sessions.asStateFlow()

    suspend fun refresh() {
        val list: VocabularyList = backend.get("/me/vocabulary-practices")
        _practices.value = list.practices.sortedByDescending { it.createdAt }
    }

    suspend fun create(): VocabularyPractice =
        appScope.async { update(postEmpty("/me/vocabulary-practices")) }.await()

    suspend fun load(id: String): VocabularyPractice =
        update(backend.get("/me/vocabulary-practices/$id"))

    suspend fun send(id: String, text: String, lookup: TranslationLookup? = null): VocabularyPractice =
        appScope.async {
            val previous = _sessions.value[id]
            val previousCount = previous?.messages?.size ?: 0
            // Optimistic user line; the server's answer replaces the whole practice.
            _sessions.update { map ->
                val practice = map[id] ?: return@update map
                map + (id to practice.copy(messages = practice.messages + VocabularyMessage(java.util.UUID.randomUUID().toString(), "user", text)))
            }
            try {
                update(backend.post("/me/vocabulary-practices/$id/messages", VocabularyMessageRequest(text, lookup)))
            } catch (e: Exception) {
                // Server may have committed the reply before the socket dropped; reconcile first.
                val refreshed = runCatching { load(id) }.getOrNull()
                if (refreshed != null && refreshed.messages.size > previousCount) {
                    return@async refreshed
                }
                if (refreshed == null && previous != null) {
                    _sessions.update { it + (id to previous) }
                }
                throw e
            }
        }.await()

    suspend fun advance(id: String): VocabularyPractice =
        appScope.async { update(postEmpty("/me/vocabulary-practices/$id/next")) }.await()

    suspend fun abandon(id: String): VocabularyPractice =
        appScope.async { update(postEmpty("/me/vocabulary-practices/$id/abandon")) }.await()

    fun clear() {
        _practices.value = emptyList()
        _sessions.value = emptyMap()
    }

    private suspend fun postEmpty(path: String): VocabularyPractice {
        val response = backend.send("POST", path, body = ByteArray(0).toRequestBody(BackendClient.JSON))
        return backend.decode(VocabularyPractice.serializer(), response.body)
    }

    private fun update(practice: VocabularyPractice): VocabularyPractice {
        _sessions.update { it + (practice.id to practice) }
        _practices.update { list ->
            (list.filterNot { it.id == practice.id } + practice.summary).sortedByDescending { it.createdAt }
        }
        return practice
    }
}
