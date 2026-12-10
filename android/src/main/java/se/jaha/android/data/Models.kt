package se.jaha.android.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class UserSummary(
    val id: Int,
    val email: String? = null,
    /** Linked sign-in methods: "apple", "google" ("dev" for the test account). */
    val providers: List<String> = emptyList(),
)

@Serializable
data class LinkResponse(
    val outcome: String,
    val user: UserSummary,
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
