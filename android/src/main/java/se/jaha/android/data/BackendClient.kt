package se.jaha.android.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.serializer
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Headers
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

sealed class BackendError(message: String, cause: Throwable? = null) : Exception(message, cause) {
    /** No session token is stored; the app shows sign-in. */
    class MissingSession : BackendError("Missing session.")

    /** The request never got an HTTP answer (offline, DNS, TLS, timeout). */
    class Network(cause: Throwable) : BackendError("Network error.", cause)

    /** Non-2xx answer. [detail] is FastAPI's `{"detail": "..."}` when present. */
    class Api(val status: Int, val detail: String, val body: String = "") : BackendError("HTTP $status: $detail")
}

/** Raw answer for calls that need headers or bytes (ETag, audio). */
class BackendResponse(val status: Int, val headers: Headers, val body: ByteArray)

/**
 * Single HTTP client for the Jaha backend. Authenticated calls carry the
 * session token; a 401 on one clears the session so the app returns to
 * sign-in (as iOS `AppSessionStore` does).
 */
class BackendClient(
    baseUrl: String,
    private val http: OkHttpClient,
    val json: Json,
    private val tokenProvider: () -> String?,
    private val onUnauthorized: suspend () -> Boolean,
) {
    private val baseUrl = baseUrl.trimEnd('/')

    suspend inline fun <reified T> get(path: String, query: Map<String, String> = emptyMap(), auth: Boolean = true): T =
        decode(serializer<T>(), send("GET", path, query, null, emptyMap(), auth).body)

    suspend inline fun <reified B, reified T> post(path: String, body: B, auth: Boolean = true): T =
        decode(serializer<T>(), send("POST", path, emptyMap(), jsonBody(serializer<B>(), body), emptyMap(), auth).body)

    suspend inline fun <reified B, reified T> put(path: String, body: B, auth: Boolean = true): T =
        decode(serializer<T>(), send("PUT", path, emptyMap(), jsonBody(serializer<B>(), body), emptyMap(), auth).body)

    fun <T> decode(serializer: KSerializer<T>, bytes: ByteArray): T =
        json.decodeFromString(serializer, bytes.toString(Charsets.UTF_8))

    fun <B> jsonBody(serializer: KSerializer<B>, body: B): RequestBody =
        json.encodeToString(serializer, body).toRequestBody(JSON)

    /**
     * Sends one request. Returns 2xx answers and any status listed in
     * [passStatuses] (e.g. 304); throws [BackendError] otherwise.
     */
    suspend fun send(
        method: String,
        path: String,
        query: Map<String, String> = emptyMap(),
        body: RequestBody? = null,
        headers: Map<String, String> = emptyMap(),
        auth: Boolean = true,
        passStatuses: Set<Int> = emptySet(),
    ): BackendResponse {
        return sendOnce(method, path, query, body, headers, auth, passStatuses, allowRetryAfterRenew = auth)
    }

    private suspend fun sendOnce(
        method: String,
        path: String,
        query: Map<String, String>,
        body: RequestBody?,
        headers: Map<String, String>,
        auth: Boolean,
        passStatuses: Set<Int>,
        allowRetryAfterRenew: Boolean,
    ): BackendResponse {
        val url = (baseUrl + path).toHttpUrl().newBuilder().apply {
            query.forEach { (name, value) -> addQueryParameter(name, value) }
        }.build()
        val builder = Request.Builder().url(url).method(method, body).header("Accept", "application/json")
        headers.forEach { (name, value) -> builder.header(name, value) }
        if (auth) {
            val token = tokenProvider() ?: throw BackendError.MissingSession()
            builder.header("Authorization", "Bearer $token")
        }

        // Read on OkHttp's thread: the caller is usually on the main thread, and cancelling covers the body too.
        val result = try {
            http.newCall(builder.build()).await { response ->
                response.use { BackendResponse(it.code, it.headers, it.body?.bytes() ?: ByteArray(0)) }
            }
        } catch (error: IOException) {
            throw BackendError.Network(error)
        }
        if (result.status in 200..299 || result.status in passStatuses) return result
        if (auth && result.status == 401 && allowRetryAfterRenew && onUnauthorized()) {
            return sendOnce(method, path, query, body, headers, auth, passStatuses, allowRetryAfterRenew = false)
        }
        throw BackendError.Api(result.status, errorDetail(result.body), result.body.toString(Charsets.UTF_8))
    }

    /**
     * Opens a streamed answer (e.g. NDJSON); the caller reads and closes it.
     * Non-2xx answers (except [passStatuses]) throw [BackendError.Api] like [send].
     */
    suspend fun openStream(
        method: String,
        path: String,
        body: RequestBody? = null,
        headers: Map<String, String> = emptyMap(),
        timeoutSeconds: Long = 60,
        passStatuses: Set<Int> = emptySet(),
    ): Response {
        return openStreamOnce(method, path, body, headers, timeoutSeconds, passStatuses, allowRetryAfterRenew = true)
    }

    private suspend fun openStreamOnce(
        method: String,
        path: String,
        body: RequestBody?,
        headers: Map<String, String>,
        timeoutSeconds: Long,
        passStatuses: Set<Int>,
        allowRetryAfterRenew: Boolean,
    ): Response {
        val builder = Request.Builder().url((baseUrl + path).toHttpUrl()).method(method, body)
            .header("Accept", "application/x-ndjson, application/json")
        headers.forEach { (name, value) -> builder.header(name, value) }
        val token = tokenProvider() ?: throw BackendError.MissingSession()
        builder.header("Authorization", "Bearer $token")
        val call = http.newCall(builder.build())
        call.timeout().timeout(timeoutSeconds, java.util.concurrent.TimeUnit.SECONDS)
        val response = try {
            call.await { it }
        } catch (error: IOException) {
            throw BackendError.Network(error)
        }
        if (response.isSuccessful || response.code in passStatuses) return response
        val code = response.code
        val bytes = try {
            withContext(Dispatchers.IO) { response.use { it.body?.bytes() ?: ByteArray(0) } }
        } catch (error: IOException) {
            throw BackendError.Network(error)
        }
        if (code == 401 && allowRetryAfterRenew && onUnauthorized()) {
            return openStreamOnce(method, path, body, headers, timeoutSeconds, passStatuses, allowRetryAfterRenew = false)
        }
        throw BackendError.Api(code, errorDetail(bytes), bytes.toString(Charsets.UTF_8))
    }

    private fun errorDetail(body: ByteArray): String {
        val text = body.toString(Charsets.UTF_8)
        return runCatching {
            ((json.parseToJsonElement(text) as JsonObject)["detail"] as JsonPrimitive).contentOrNull
        }.getOrNull() ?: text.ifBlank { "Backend request failed." }
    }

    companion object {
        val JSON = "application/json; charset=utf-8".toMediaType()
    }
}

/** Runs [read] on OkHttp's thread, where blocking on the body is allowed. */
private suspend fun <T> Call.await(read: (Response) -> T): T = suspendCancellableCoroutine { continuation ->
    continuation.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onResponse(call: Call, response: Response) {
            val result = try {
                read(response)
            } catch (error: IOException) {
                continuation.resumeWithException(error)
                return
            }
            continuation.resume(result)
        }

        override fun onFailure(call: Call, e: IOException) {
            continuation.resumeWithException(e)
        }
    })
}
