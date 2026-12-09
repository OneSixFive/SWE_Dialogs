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

data class LessonProgress(val isCompleted: Boolean, val speakingComplete: Boolean)

/**
 * Per-lesson progress from the server's lesson-session summaries. Server-first:
 * kept in memory only; the path draws unlit until the first refresh.
 */
class LessonProgressRepository(private val backend: BackendClient) {
    private val _progress = MutableStateFlow<Map<String, LessonProgress>>(emptyMap())
    val progress: StateFlow<Map<String, LessonProgress>> = _progress.asStateFlow()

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
            )
        }
    }

    fun clear() {
        _progress.value = emptyMap()
    }

    /**
     * Marks lessons done (iOS `LessonSessionStore.markCompleted`). The upsert
     * replaces messages and the generated lesson, so an existing session is
     * fetched and sent back whole with only its state changed.
     */
    suspend fun markCompleted(lessonIds: List<String>) {
        _progress.update { current ->
            current + lessonIds.associateWith { LessonProgress(true, current[it]?.speakingComplete == true) }
        }
        try {
            lessonIds.forEach { markCompleted(it) }
        } finally {
            runCatching { refresh() }
        }
    }

    private suspend fun markCompleted(lessonId: String) {
        val now = Instant.now().truncatedTo(ChronoUnit.SECONDS).toString()
        val existing: JsonObject? = try {
            backend.get("/me/lesson-sessions/$lessonId")
        } catch (error: BackendError.Api) {
            if (error.status == 404) null else throw error
        }
        val baseState = existing?.get("state") as? JsonObject ?: freshState(lessonId)
        val state = JsonObject(
            baseState + mapOf(
                "phase" to JsonPrimitive("completed"),
                "is_completed" to JsonPrimitive(true),
                "updated_at" to JsonPrimitive(now),
            ),
        )
        val body = buildJsonObject {
            put("state", state)
            put("generated_lesson", existing?.get("generated_lesson") ?: JsonNull)
            put("messages", existing?.get("messages") ?: JsonArray(emptyList()))
            existing?.get("chat_summary")?.let { put("chat_summary", it) }
            put("client_updated_at", now)
            put("base_server_updated_at", existing?.get("server_updated_at") ?: JsonNull)
            put("reset_generation", false)
            existing?.get("lesson_artifact_id")?.let { put("lesson_artifact_id", it) }
        }
        backend.put<JsonObject, JsonObject>("/me/lesson-sessions/$lessonId", body)
    }

    private fun freshState(lessonId: String) = buildJsonObject {
        put("lesson_id", lessonId)
        put("phase", "notStarted")
        put("current_question_id", JsonNull)
        put("translation_quiz", JsonNull)
        put("current_translation_index", JsonNull)
        put("translation_attempts", JsonArray(emptyList()))
        put("mistake_notes", JsonArray(emptyList()))
        put("audio_file_name", JsonNull)
        put("is_completed", false)
    }
}
