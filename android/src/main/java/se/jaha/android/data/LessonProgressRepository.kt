package se.jaha.android.data

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.time.Instant
import java.time.temporal.ChronoUnit

/** [hasOwnLesson] is false when the lesson was only marked done, so its session has no dialogue. */
data class LessonProgress(val isCompleted: Boolean, val speakingComplete: Boolean, val hasOwnLesson: Boolean)

/**
 * Per-lesson progress from the server's lesson-session summaries. Server-first:
 * kept in memory only; the path draws unlit until the first refresh.
 */
class LessonProgressRepository(private val backend: BackendClient) {
    private val _progress = MutableStateFlow<Map<String, LessonProgress>>(emptyMap())
    val progress: StateFlow<Map<String, LessonProgress>> = _progress.asStateFlow()

    private var isLoaded = false

    /** Whether the learner has an own version of the lesson on the server; null until that is known. */
    fun hasOwnLesson(lessonId: String): Boolean? =
        if (isLoaded) _progress.value[lessonId]?.hasOwnLesson == true else null

    fun markHasOwnLesson(lessonId: String) {
        _progress.update { current ->
            val known = current[lessonId] ?: LessonProgress(isCompleted = false, speakingComplete = false, hasOwnLesson = true)
            current + (lessonId to known.copy(hasOwnLesson = true))
        }
    }

    suspend fun refresh() {
        val response: JsonObject = backend.get(
            "/me/lesson-sessions",
            query = mapOf("summary_only" to "true", "limit" to "1000"),
        )
        _progress.value = response.getValue("sessions").jsonArray.associate { element ->
            val session = element.jsonObject
            session.getValue("lesson_id").jsonPrimitive.content to LessonProgress(
                isCompleted = session["is_completed"]?.jsonPrimitive?.booleanOrNull == true ||
                    session["status"]?.jsonPrimitive?.content == "completed",
                speakingComplete = session["has_speaking_complete"]?.jsonPrimitive?.booleanOrNull == true,
                hasOwnLesson = session["has_generated_lesson"]?.jsonPrimitive?.booleanOrNull ?: true,
            )
        }
        isLoaded = true
    }

    fun clear() {
        isLoaded = false
        _progress.value = emptyMap()
    }

    /**
     * Marks one or many lessons done atomically on the server (preserves existing
     * generated dialogues and chat history; no evaluator jobs).
     */
    suspend fun markCompleted(lessonIds: List<String>) {
        if (lessonIds.isEmpty()) return
        _progress.update { current ->
            current + lessonIds.associateWith {
                LessonProgress(true, current[it]?.speakingComplete == true, current[it]?.hasOwnLesson == true)
            }
        }
        try {
            val body = buildJsonObject {
                put("completed_lesson_ids", JsonArray(lessonIds.map(::JsonPrimitive)))
            }
            backend.post<JsonObject, JsonObject>("/me/lesson-progress/mark-completed", body)
        } finally {
            runCatching { refresh() }
        }
    }

    /**
     * Resets completion status on all completed lessons without erasing generated
     * dialogues, chat history, audio, or speaking turns.
     */
    suspend fun resetCompleted() {
        backend.post<JsonObject, JsonObject>("/me/lesson-progress/reset-completed", buildJsonObject {})
        _progress.update { current ->
            current.mapValues { (_, value) -> value.copy(isCompleted = false) }
        }
        runCatching { refresh() }
    }
}
