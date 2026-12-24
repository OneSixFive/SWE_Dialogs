package se.jaha.android.data

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

data class ReadyLesson(val lesson: GeneratedLesson, val audioReady: Boolean)

/**
 * What the server already has generated with its current setup (`GET /lessons/ready`):
 * shared lesson texts in full, audio and speaking plans as flags only. Cached in app
 * files with its ETag, so those lessons open at once, also offline, and an unchanged
 * list costs a 304.
 */
class ReadyLessonsRepository(filesDir: File, private val backend: BackendClient) {
    private data class ReadyList(val lessons: Map<String, ReadyLesson>, val speakingPlanLessonIds: Set<String>)

    private val cacheFile = File(filesDir, "ready_lessons.json")
    private val etagFile = File(filesDir, "ready_lessons.etag")
    private val mutex = Mutex()

    @Volatile
    private var list: ReadyList? = null

    fun lesson(lessonId: String): ReadyLesson? = list?.lessons?.get(lessonId)

    fun hasSpeakingPlan(lessonId: String): Boolean = list?.speakingPlanLessonIds?.contains(lessonId) == true

    suspend fun loadCache() = mutex.withLock<Unit> {
        if (list != null) return@withLock
        list = withContext(Dispatchers.IO) { runCatching { parse(backend.json, cacheFile.readText()) }.getOrNull() }
    }

    /** A failure keeps the last good copy; lessons then open through the per-lesson check. */
    suspend fun refresh() = mutex.withLock<Unit> {
        try {
            val etag = if (list != null) withContext(Dispatchers.IO) { etagFile.takeIf { it.exists() }?.readText() } else null
            val response = backend.send(
                "GET",
                "/lessons/ready",
                headers = etag?.let { mapOf("If-None-Match" to it) } ?: emptyMap(),
                passStatuses = setOf(304),
            )
            if (response.status == 304) return@withLock
            val text = response.body.toString(Charsets.UTF_8)
            list = withContext(Dispatchers.Default) { parse(backend.json, text) }
            withContext(Dispatchers.IO) {
                // Without the ETag a half-written list is downloaded again instead of trusted.
                etagFile.delete()
                cacheFile.writeText(text)
                response.headers["ETag"]?.let(etagFile::writeText)
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
        }
    }

    private fun parse(json: Json, text: String): ReadyList {
        val root = json.parseToJsonElement(text).jsonObject
        val lessons = root.getValue("lessons").jsonArray.associate { element ->
            val entry = element.jsonObject
            entry.getValue("lesson_id").jsonPrimitive.content to ReadyLesson(
                lesson = GeneratedLesson.parse(
                    entry.getValue("generated_lesson").jsonObject,
                    entry["artifact_id"]?.jsonPrimitive?.contentOrNull,
                ),
                audioReady = entry["audio_ready"]?.jsonPrimitive?.booleanOrNull == true,
            )
        }
        val plans = root.getValue("speaking_plan_lesson_ids").jsonArray.map { it.jsonPrimitive.content }
        return ReadyList(lessons, plans.toSet())
    }
}
