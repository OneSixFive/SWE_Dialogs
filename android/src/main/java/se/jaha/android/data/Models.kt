package se.jaha.android.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class UserSummary(
    val id: Int,
    val email: String? = null,
    /** Linked sign-in methods: "apple", "google" ("dev" for the test account, "guest" before sign-in). */
    val providers: List<String> = emptyList(),
) {
    /** An onboarding guest account that has no Apple/Google sign-in yet. */
    val isGuest: Boolean get() = providers == listOf("guest")
}

@Serializable
data class LinkResponse(
    /** "linked", "already_linked", or "switched" (a guest signed in to an account with its own progress). */
    val outcome: String,
    val user: UserSummary,
    /** Set when the app was signed in as a guest: keep this session instead. */
    @SerialName("session_token") val sessionToken: String? = null,
)

@Serializable
data class GuestAuthRequest(@SerialName("device_secret") val deviceSecret: String)

@Serializable
data class PlacementSentence(val id: String, val english: String)

@Serializable
data class PlacementResult(
    val level: String,
    val stage: Int,
    val week: Int = 1,
    @SerialName("lesson_id") val lessonId: String,
    val message: String,
) {
    /** Lesson numbers restart at 1 for each level; each stage has 4 weeks of 7 lessons. */
    val lessonNumber: Int get() = (stage - 1) * 28 + (week - 1) * 7 + 1
}

@Serializable
data class PlacementResponse(
    @SerialName("assessment_id") val assessmentId: String,
    val status: String,
    @SerialName("question_number") val questionNumber: Int,
    @SerialName("max_questions") val maxQuestions: Int = 5,
    val sentence: PlacementSentence? = null,
    val result: PlacementResult? = null,
)

@Serializable
data class PlacementAnswerRequest(
    @SerialName("question_number") val questionNumber: Int,
    val answer: String,
    val skipped: Boolean,
)

@Serializable
data class PlacementApplyResponse(
    @SerialName("lesson_id") val lessonId: String,
    @SerialName("completed_count") val completedCount: Int,
)

@Serializable
data class AuthResponse(
    @SerialName("session_token") val sessionToken: String,
    val user: UserSummary,
)

@Serializable
data class AuthStartRequest(
    val provider: String,
    @SerialName("verifier_hash") val verifierHash: String,
)

@Serializable
data class AuthStartResponse(
    val state: String,
    @SerialName("authorization_url") val authorizationUrl: String? = null,
)

@Serializable
data class AuthExchangeRequest(
    val state: String,
    val verifier: String,
)

@Serializable
data class GoogleExchangeRequest(
    val state: String,
    val verifier: String,
    @SerialName("id_token") val idToken: String,
)

@Serializable
data class DevLoginRequest(val secret: String)
