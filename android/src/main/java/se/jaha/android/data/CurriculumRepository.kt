package se.jaha.android.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

enum class LessonLevel(val tag: String) { A2("A2"), B1("B1"), B2("B2") }

/**
 * One lesson brief. [payload] is the brief exactly as served; the lesson chat
 * sends it back verbatim. Lesson and week numbers restart at 1 per level.
 */
data class CurriculumLesson(
    val id: String,
    val level: LessonLevel,
    val stage: Int,
    val week: Int,
    val day: Int,
    val number: Int,
    val weekNumber: Int,
    val payload: JsonObject,
)

data class CurriculumState(
    val lessons: List<CurriculumLesson> = emptyList(),
    val isLoading: Boolean = false,
    val error: String? = null,
)

/**
 * Lesson briefs from `GET /curriculum` (the backend reads `Materials/Lessons`).
 * The last good copy and its ETag are cached in app files, so a refresh with an
 * unchanged curriculum costs a 304 and the app works offline.
 */
class CurriculumRepository(filesDir: File, private val backend: BackendClient) {
    private val cacheFile = File(filesDir, "curriculum.json")
    private val etagFile = File(filesDir, "curriculum.etag")
    private val mutex = Mutex()
    private val _state = MutableStateFlow(CurriculumState())
    val state: StateFlow<CurriculumState> = _state.asStateFlow()

    suspend fun loadCache() = mutex.withLock<Unit> {
        if (_state.value.lessons.isNotEmpty()) return@withLock
        val lessons = withContext(Dispatchers.IO) {
            runCatching { parse(backend.json, cacheFile.readText()) }.getOrNull()
        }
        if (lessons != null) _state.update { it.copy(lessons = lessons, error = null) }
    }

    suspend fun refresh() = mutex.withLock<Unit> {
        val hasLessons = _state.value.lessons.isNotEmpty()
        _state.update { it.copy(isLoading = !hasLessons) }
        try {
            val etag = if (hasLessons) withContext(Dispatchers.IO) { etagFile.takeIf { it.exists() }?.readText() } else null
            val response = backend.send(
                "GET",
                "/curriculum",
                headers = etag?.let { mapOf("If-None-Match" to it) } ?: emptyMap(),
                passStatuses = setOf(304),
            )
            if (response.status == 304) {
                _state.update { it.copy(isLoading = false, error = null) }
                return@withLock
            }
            val text = response.body.toString(Charsets.UTF_8)
            val lessons = withContext(Dispatchers.Default) { parse(backend.json, text) }
            withContext(Dispatchers.IO) {
                cacheFile.writeText(text)
                response.headers["ETag"]?.let(etagFile::writeText) ?: etagFile.delete()
            }
            _state.value = CurriculumState(lessons = lessons)
        } catch (error: Exception) {
            _state.update {
                it.copy(
                    isLoading = false,
                    error = if (it.lessons.isEmpty()) "Kunde inte hämta lektionerna." else null,
                )
            }
        }
    }

    companion object {
        /** Validates like iOS `CurriculumStore.decodeResource` and orders A2 before B1 before B2, then stage, week, day. */
        fun parse(json: Json, text: String): List<CurriculumLesson> {
            val root = json.parseToJsonElement(text).jsonObject
            val raw = root.getValue("lessons").jsonArray.map { it.jsonObject }
            val count = root.getValue("lesson_count").jsonPrimitive.int
            require(count == raw.size) { "Curriculum lesson count mismatch: expected $count, found ${raw.size}." }

            data class Brief(val id: String, val level: LessonLevel, val stage: Int, val week: Int, val day: Int, val payload: JsonObject)
            val briefs = raw.map { payload ->
                val id = payload.getValue("id").jsonPrimitive.content
                val position = payload.getValue("course_position").jsonObject
                Brief(
                    id = id,
                    level = levelFromId(id),
                    stage = position.getValue("stage").jsonPrimitive.int,
                    week = position.getValue("week").jsonPrimitive.int,
                    day = position.getValue("day").jsonPrimitive.int,
                    payload = payload,
                )
            }.sortedWith(compareBy({ it.level.ordinal }, { it.stage }, { it.week }, { it.day }))
            require(briefs.map { it.id }.toSet().size == briefs.size) { "Duplicate lesson IDs in curriculum." }

            val lessonCounters = mutableMapOf<LessonLevel, Int>()
            val weekNumbers = mutableMapOf<Triple<LessonLevel, Int, Int>, Int>()
            val weekCounters = mutableMapOf<LessonLevel, Int>()
            return briefs.map { brief ->
                val number = (lessonCounters[brief.level] ?: 0) + 1
                lessonCounters[brief.level] = number
                val weekKey = Triple(brief.level, brief.stage, brief.week)
                val weekNumber = weekNumbers.getOrPut(weekKey) {
                    ((weekCounters[brief.level] ?: 0) + 1).also { weekCounters[brief.level] = it }
                }
                CurriculumLesson(brief.id, brief.level, brief.stage, brief.week, brief.day, number, weekNumber, brief.payload)
            }
        }

        /** Same rule as iOS `LessonLevel.fromLessonID`: the id prefix, B1 by default. */
        fun levelFromId(id: String): LessonLevel {
            val lowercased = id.lowercase()
            return when {
                lowercased.startsWith("a2_") -> LessonLevel.A2
                lowercased.startsWith("b2_") -> LessonLevel.B2
                else -> LessonLevel.B1
            }
        }
    }
}
