package se.jaha.android.data

import kotlinx.coroutines.delay
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File

/** Raised when the server holds a newer session; [current] is that session. */
class SessionConflict(val current: ServerSession) : Exception("Lesson session has newer server state.")

/** Backend calls for one lesson: session, generation, audio, Interactor. */
class LessonRepository(private val backend: BackendClient, private val audioDir: File) {
    private val json get() = backend.json

    suspend fun loadSession(lessonId: String): ServerSession? = try {
        parseSession(backend.get<JsonObject>("/me/lesson-sessions/$lessonId"))
    } catch (error: BackendError.Api) {
        if (error.status == 404) null else throw error
    }

    suspend fun upsert(
        state: LessonState,
        generatedLesson: GeneratedLesson?,
        messages: List<ChatMessage>,
        baseServerUpdatedAt: String?,
        resetGeneration: Boolean,
    ): ServerSession {
        val body = buildJsonObject {
            put("state", json.encodeToJsonElement(LessonState.serializer(), state.copy(audioFileName = null)))
            put("generated_lesson", generatedLesson?.raw ?: JsonNull)
            put("messages", json.encodeToJsonElement(ListSerializer(ChatMessage.serializer()), messages))
            put("client_updated_at", nowIso())
            put("base_server_updated_at", baseServerUpdatedAt?.let { kotlinx.serialization.json.JsonPrimitive(it) } ?: JsonNull)
            put("reset_generation", resetGeneration)
            generatedLesson?.artifactId?.let { put("lesson_artifact_id", it) }
        }
        try {
            return parseSession(backend.put<JsonObject, JsonObject>("/me/lesson-sessions/${state.lessonId}", body))
        } catch (error: BackendError.Api) {
            if (error.status == 409) {
                val current = runCatching {
                    json.parseToJsonElement(error.body).jsonObject["detail"]!!.jsonObject["current"]!!.jsonObject
                }.getOrNull()
                if (current != null) throw SessionConflict(parseSession(current))
            }
            throw error
        }
    }

    /** Resolves the shared lesson artifact, polling a running generation job. */
    /**
     * The shared lesson someone already generated, without generating one
     * (free). Returns null when none exists yet; the Boolean says whether its
     * audio is ready too.
     */
    suspend fun cachedSharedLesson(lessonId: String): Pair<GeneratedLesson, Boolean>? {
        val response: ArtifactResolveResponse = backend.post(
            "/lessons/artifacts/resolve",
            ArtifactResolveRequest(lessonId, requestAudio = false, onlyIfCached = true),
        )
        val artifact = response.artifact ?: return null
        return GeneratedLesson.parse(artifact.generatedLesson, artifact.id) to (response.audio?.status == "ready")
    }

    suspend fun resolveArtifact(lessonId: String, requestAudio: Boolean): GeneratedLesson {
        var response: ArtifactResolveResponse =
            backend.post("/lessons/artifacts/resolve", ArtifactResolveRequest(lessonId, requestAudio = requestAudio))
        repeat(180) {
            response.artifact?.let { return GeneratedLesson.parse(it.generatedLesson, it.id) }
            val jobId = response.jobId ?: throw BackendError.Api(502, "Lesson generation returned no job.")
            delay((response.retryAfterSeconds ?: 1).coerceAtLeast(1) * 1000L)
            response = backend.get("/lessons/artifacts/jobs/$jobId")
            if (response.status == "failed") throw BackendError.Api(502, "Lesson generation failed.")
        }
        throw BackendError.Api(504, "Lesson generation timed out.")
    }

    suspend fun regenerate(lessonId: String, operationKey: String, baseServerUpdatedAt: String): Pair<GeneratedLesson, ServerSession> {
        repeat(180) {
            val response: JsonObject = backend.post(
                "/me/lesson-sessions/$lessonId/regenerate",
                RegenerationRequest(operationKey, baseServerUpdatedAt),
            )
            val status = response["status"]?.jsonPrimitive?.contentOrNull
            val artifactObj = response["artifact"] as? JsonObject
            val artifact = artifactObj?.get("generated_lesson") as? JsonObject
            val artifactId = artifactObj?.get("id")?.jsonPrimitive?.contentOrNull
            val session = response["session"] as? JsonObject
            if (status == "succeeded" && artifact != null && session != null) {
                return GeneratedLesson.parse(artifact, artifactId) to parseSession(session)
            }
            if (status != "running") throw BackendError.Api(502, "Lesson regeneration failed.")
            val wait = response["retry_after_seconds"]?.jsonPrimitive?.contentOrNull?.toIntOrNull() ?: 1
            delay(wait.coerceAtLeast(1) * 1000L)
        }
        throw BackendError.Api(504, "Lesson regeneration timed out.")
    }

    suspend fun audioStatus(lessonId: String): AudioStatus = backend.get("/me/lesson-sessions/$lessonId/audio/status")

    suspend fun requestAudio(lessonId: String): AudioStatus {
        val response = backend.send("POST", "/me/lesson-sessions/$lessonId/audio/generate", body = ByteArray(0).toRequestBody())
        return backend.decode(AudioStatus.serializer(), response.body)
    }

    /** The lesson WAV for [contentHash], from the file cache or the server. */
    suspend fun audioFile(lessonId: String, contentHash: String): File {
        val file = File(audioDir, "$lessonId-${contentHash.take(32)}.wav")
        if (file.exists() && file.length() > 0) return file
        val response = backend.send(
            "GET",
            "/me/lesson-sessions/$lessonId/audio",
            query = mapOf("expected_content_hash" to contentHash),
        )
        if (response.headers["X-Lesson-Audio-Content-Hash"] != contentHash) {
            throw BackendError.Api(409, "Lesson audio generation changed.")
        }
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            audioDir.mkdirs()
            audioDir.listFiles { f -> f.name.startsWith("$lessonId-") }?.forEach { it.delete() }
            val tmp = File(audioDir, file.name + ".part")
            tmp.writeBytes(response.body)
            tmp.renameTo(file)
        }
        return file
    }

    suspend fun loadingEstimates(): LoadingEstimates = runCatching {
        backend.get<LoadingEstimates>("/me/loading-estimates")
    }.getOrDefault(LoadingEstimates())

    suspend fun dialogueTranslation(lessonId: String, artifactId: String?): DialogueTranslationResponse {
        val query = if (!artifactId.isNullOrBlank()) mapOf("artifact_id" to artifactId) else emptyMap()
        val response = backend.send(
            "GET",
            "/me/lesson-sessions/$lessonId/dialogue-translation",
            query = query,
        )
        return backend.decode(DialogueTranslationResponse.serializer(), response.body)
    }

    suspend fun sendMessage(request: LessonMessageRequest): InteractorResponse =
        backend.post("/lessons/message", request)

    private fun parseSession(obj: JsonObject): ServerSession {
        val artifactId = obj["lesson_artifact_id"]?.jsonPrimitive?.contentOrNull
        return ServerSession(
            state = json.decodeFromJsonElement(LessonState.serializer(), obj.getValue("state")),
            messages = (obj["messages"] as? JsonArray)?.let {
                json.decodeFromJsonElement(ListSerializer(ChatMessage.serializer()), it)
            } ?: emptyList(),
            generatedLesson = (obj["generated_lesson"] as? JsonObject)?.let { GeneratedLesson.parse(it, artifactId) },
            artifactId = artifactId,
            serverUpdatedAt = obj["server_updated_at"]?.jsonPrimitive?.contentOrNull,
            audioAutoGenerate = obj["audio_auto_generate"]?.jsonPrimitive?.booleanOrNull ?: true,
            isCompleted = obj["is_completed"]?.jsonPrimitive?.booleanOrNull ?: false,
        )
    }
}
