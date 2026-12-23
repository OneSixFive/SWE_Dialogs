package se.jaha.android.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/** Lesson phases, as iOS `LessonPhase` raw values. */
object Phase {
    const val NOT_STARTED = "notStarted"
    const val GENERATED = "generated"
    const val LISTENING = "listening"
    const val COMPREHENSION = "comprehension"
    const val DISCUSSION = "discussion"
    const val TRANSLATION = "translation"
    const val COMPLETED = "completed"
}

fun nowIso(): String = Instant.now().truncatedTo(ChronoUnit.MILLIS).toString()

@Serializable
data class TranslationQuiz(@SerialName("sentences_en") val sentencesEn: List<String>)

@Serializable
data class TranslationAttempt(
    val id: String = UUID.randomUUID().toString().uppercase(),
    @SerialName("sentence_index") val sentenceIndex: Int,
    val answer: String,
    @SerialName("created_at") val createdAt: String = nowIso(),
)

@Serializable
data class MistakeNote(val category: String, val note: String)

/** The lesson's client-owned state, same JSON as iOS `LessonState`. */
@Serializable
data class LessonState(
    @SerialName("lesson_id") val lessonId: String,
    val phase: String = Phase.NOT_STARTED,
    @SerialName("current_question_id") val currentQuestionId: String? = null,
    @SerialName("translation_quiz") val translationQuiz: TranslationQuiz? = null,
    @SerialName("current_translation_index") val currentTranslationIndex: Int? = null,
    @SerialName("translation_attempts") val translationAttempts: List<TranslationAttempt> = emptyList(),
    @SerialName("mistake_notes") val mistakeNotes: List<MistakeNote> = emptyList(),
    @SerialName("audio_file_name") val audioFileName: String? = null,
    @SerialName("is_completed") val isCompleted: Boolean = false,
    @SerialName("updated_at") val updatedAt: String = nowIso(),
)

@Serializable
data class ChatMessage(
    val id: String = UUID.randomUUID().toString().uppercase(),
    @SerialName("lesson_id") val lessonId: String,
    val role: String,
    val content: String,
    @SerialName("created_at") val createdAt: String = nowIso(),
) {
    val isUser get() = role == "user"
}

data class DialogueLine(val speaker: String, val text: String)
data class GeneratedQuestion(val id: String, val questionSv: String)

/**
 * A generated lesson. [raw] is the server's JSON, sent back verbatim (the
 * server checks its content hash against the artifact).
 */
data class GeneratedLesson(
    val raw: JsonObject,
    val lessonId: String,
    val artifactId: String?,
    val dialogue: List<DialogueLine>,
    val questions: List<GeneratedQuestion>,
) {
    companion object {
        fun parse(raw: JsonObject, artifactIdOverride: String? = null) = GeneratedLesson(
            raw = raw,
            lessonId = raw.getValue("lesson_id").jsonPrimitive.content,
            artifactId = artifactIdOverride ?: raw["artifact_id"]?.jsonPrimitive?.contentOrNull,
            dialogue = raw.getValue("dialogue").jsonArray.map {
                val line = it.jsonObject
                DialogueLine(line.getValue("speaker").jsonPrimitive.content, line.getValue("text").jsonPrimitive.content)
            },
            questions = raw.getValue("comprehension_questions").jsonArray.map {
                val question = it.jsonObject
                GeneratedQuestion(question.getValue("id").jsonPrimitive.content, question.getValue("question_sv").jsonPrimitive.content)
            },
        )
    }
}

@Serializable
data class StatePatch(
    val phase: String? = null,
    @SerialName("current_question_id") val currentQuestionId: String? = null,
    @SerialName("mistake_notes_add") val mistakeNotesAdd: List<MistakeNote> = emptyList(),
)

@Serializable
data class InteractorResponse(
    @SerialName("assistant_text") val assistantText: String,
    @SerialName("state_patch") val statePatch: StatePatch = StatePatch(),
    @SerialName("translation_quiz") val translationQuiz: TranslationQuiz? = null,
)

@Serializable
data class TranslationLookup(
    @SerialName("selected_text") val selectedText: String,
    @SerialName("source_kind") val sourceKind: String,
    @SerialName("source_id") val sourceId: String,
    @SerialName("source_surface") val sourceSurface: String?,
    @SerialName("surrounding_text") val surroundingText: String? = null,
    @SerialName("visible_course_level") val visibleCourseLevel: String?,
    @SerialName("created_at") val createdAt: String = nowIso(),
)

@Serializable
data class LessonMessageRequest(
    val payload: JsonObject,
    @SerialName("generated_lesson") val generatedLesson: JsonObject,
    val state: LessonState,
    @SerialName("chat_history") val chatHistory: List<ChatMessage>,
    @SerialName("latest_user_message") val latestUserMessage: String,
    val model: String = "gpt-6.1-sol",
    @SerialName("reasoning_effort") val reasoningEffort: String = "low",
    @SerialName("translation_lookup") val translationLookup: TranslationLookup? = null,
)

@Serializable
data class ArtifactResolveRequest(
    @SerialName("lesson_id") val lessonId: String,
    val mode: String = "shared",
    @SerialName("request_audio") val requestAudio: Boolean = true,
    /** Only look up the shared cache; the server answers "not_cached" instead of generating. */
    @SerialName("only_if_cached") val onlyIfCached: Boolean = false,
)

@Serializable
data class ArtifactAudioSummary(val status: String, @SerialName("content_hash") val contentHash: String? = null)

@Serializable
data class ArtifactSummary(
    val id: String,
    @SerialName("lesson_id") val lessonId: String,
    @SerialName("generated_lesson") val generatedLesson: JsonObject,
)

@Serializable
data class ArtifactResolveResponse(
    val resolution: String? = null,
    val artifact: ArtifactSummary? = null,
    val audio: ArtifactAudioSummary? = null,
    @SerialName("job_id") val jobId: Int? = null,
    val status: String? = null,
    @SerialName("retry_after_seconds") val retryAfterSeconds: Int? = null,
)

@Serializable
data class DialogueTranslationResponse(
    @SerialName("artifact_id") val artifactId: String,
    val translations: List<String>,
    @SerialName("question_translations") val questionTranslations: List<String> = emptyList(),
)

@Serializable
data class AudioStatus(
    val status: String,
    @SerialName("content_hash") val contentHash: String? = null,
    val retryable: Boolean = false,
)

@Serializable
data class LoadingEstimates(
    @SerialName("lesson_text_seconds") val lessonTextSeconds: Int = 40,
    @SerialName("lesson_audio_seconds") val lessonAudioSeconds: Int = 60,
)

@Serializable
data class RegenerationRequest(
    @SerialName("operation_key") val operationKey: String,
    @SerialName("base_server_updated_at") val baseServerUpdatedAt: String,
)

/** A lesson session as the server returns it (fields this app uses). */
data class ServerSession(
    val state: LessonState,
    val messages: List<ChatMessage>,
    val generatedLesson: GeneratedLesson?,
    val artifactId: String?,
    val serverUpdatedAt: String?,
    val audioAutoGenerate: Boolean,
    val isCompleted: Boolean,
)
