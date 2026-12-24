package se.jaha.android.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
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
import java.io.File

/** [hasOwnLesson] is false when the lesson was only marked done, so its session has no dialogue. */
@Serializable
data class LessonProgress(val isCompleted: Boolean, val speakingComplete: Boolean, val hasOwnLesson: Boolean)

/** The last known progress of one user, as stored on the phone. */
@Serializable
private data class StoredProgress(
    @SerialName("user_id") val userId: Int,
    val lessons: Map<String, LessonProgress>,
    /** Marked done here but not yet confirmed by the server. */
    @SerialName("pending_completed_ids") val pendingCompletedIds: Set<String> = emptySet(),
)

/**
 * Per-lesson progress from the server's lesson-session summaries. The last known
 * copy is kept in app files, so the path is right when the app starts offline;
 * marks made offline are sent with the next refresh.
 */
class LessonProgressRepository(filesDir: File, private val backend: BackendClient) {
    private val cacheFile = File(filesDir, "lesson_progress.json")
    private val refreshMutex = Mutex()
    private val fileMutex = Mutex()
    private val _progress = MutableStateFlow<Map<String, LessonProgress>>(emptyMap())
    val progress: StateFlow<Map<String, LessonProgress>> = _progress.asStateFlow()

    private var userId: Int? = null
    private var pendingCompletedIds: Set<String> = emptySet()
    private var isLoaded = false

    /** Shows the stored copy for this user until the first refresh. */
    suspend fun load(userId: Int) {
        if (this.userId == userId) return
        reset()
        this.userId = userId
        val stored = fileMutex.withLock {
            withContext(Dispatchers.IO) {
                runCatching { backend.json.decodeFromString(StoredProgress.serializer(), cacheFile.readText()) }.getOrNull()
            }
        }
        if (stored == null || stored.userId != userId || this.userId != userId || isLoaded) return
        pendingCompletedIds = pendingCompletedIds + stored.pendingCompletedIds
        _progress.value = withPendingCompletions(stored.lessons)
        isLoaded = true
    }

    /** Whether the learner has an own version of the lesson on the server; null until that is known. */
    fun hasOwnLesson(lessonId: String): Boolean? =
        if (isLoaded) _progress.value[lessonId]?.hasOwnLesson == true else null

    fun markHasOwnLesson(lessonId: String) {
        _progress.update { current ->
            val known = current[lessonId] ?: LessonProgress(isCompleted = false, speakingComplete = false, hasOwnLesson = true)
            current + (lessonId to known.copy(hasOwnLesson = true))
        }
    }

    suspend fun refresh() = refreshMutex.withLock<Unit> {
        val refreshedUserId = userId
        // A failure keeps the marks pending; they stay lit and are sent again next time.
        try {
            sendPendingCompletions()
        } catch (_: BackendError) {
        }
        val response: JsonObject = backend.get(
            "/me/lesson-sessions",
            query = mapOf("summary_only" to "true", "limit" to "1000"),
        )
        if (userId != refreshedUserId) return@withLock
        _progress.value = withPendingCompletions(
            response.getValue("sessions").jsonArray.associate { element ->
                val session = element.jsonObject
                session.getValue("lesson_id").jsonPrimitive.content to LessonProgress(
                    isCompleted = session["is_completed"]?.jsonPrimitive?.booleanOrNull == true ||
                        session["status"]?.jsonPrimitive?.content == "completed",
                    speakingComplete = session["has_speaking_complete"]?.jsonPrimitive?.booleanOrNull == true,
                    hasOwnLesson = session["has_generated_lesson"]?.jsonPrimitive?.booleanOrNull ?: true,
                )
            },
        )
        isLoaded = true
        persist()
    }

    /** Signed out: forgets the stored copy too. */
    suspend fun clear() {
        reset()
        fileMutex.withLock { withContext(Dispatchers.IO) { cacheFile.delete() } }
    }

    private fun reset() {
        userId = null
        isLoaded = false
        pendingCompletedIds = emptySet()
        _progress.value = emptyMap()
    }

    /**
     * Marks one or many lessons done atomically on the server (preserves existing
     * generated dialogues and chat history; no evaluator jobs).
     */
    suspend fun markCompleted(lessonIds: List<String>) {
        if (lessonIds.isEmpty()) return
        pendingCompletedIds = pendingCompletedIds + lessonIds
        _progress.update(::withPendingCompletions)
        persist()
        refresh()
    }

    private suspend fun sendPendingCompletions() {
        val lessonIds = pendingCompletedIds
        if (lessonIds.isEmpty()) return
        val sentForUserId = userId
        val body = buildJsonObject {
            put("completed_lesson_ids", JsonArray(lessonIds.map(::JsonPrimitive)))
        }
        backend.post<JsonObject, JsonObject>("/me/lesson-progress/mark-completed", body)
        if (userId != sentForUserId) return
        pendingCompletedIds = pendingCompletedIds - lessonIds
        persist()
    }

    private fun withPendingCompletions(lessons: Map<String, LessonProgress>): Map<String, LessonProgress> =
        lessons + pendingCompletedIds.associateWith {
            LessonProgress(true, lessons[it]?.speakingComplete == true, lessons[it]?.hasOwnLesson == true)
        }

    /**
     * Resets completion status on all completed lessons without erasing generated
     * dialogues, chat history, audio, or speaking turns.
     */
    suspend fun resetCompleted() {
        refreshMutex.withLock {
            backend.post<JsonObject, JsonObject>("/me/lesson-progress/reset-completed", buildJsonObject {})
            pendingCompletedIds = emptySet()
            _progress.update { current ->
                current.mapValues { (_, value) -> value.copy(isCompleted = false) }
            }
            persist()
        }
        runCatching { refresh() }
    }

    /** Leaving the screen must not lose a mark, so the write is not cancelled with it. */
    private suspend fun persist() = withContext(NonCancellable) {
        fileMutex.withLock {
            val userId = userId ?: return@withLock
            val stored = StoredProgress(userId, _progress.value, pendingCompletedIds)
            withContext(Dispatchers.IO) {
                runCatching {
                    val temporary = File(cacheFile.path + ".part")
                    temporary.writeText(backend.json.encodeToString(StoredProgress.serializer(), stored))
                    temporary.renameTo(cacheFile)
                }
            }
        }
    }
}
