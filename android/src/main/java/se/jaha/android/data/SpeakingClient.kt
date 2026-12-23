package se.jaha.android.data

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import se.jaha.android.service.AudioFocusHelper
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

@Serializable
data class SpeakingStart(
    @SerialName("session_id") val sessionId: String,
    @SerialName("timeout_seconds") val timeoutSeconds: Int = 600,
    @SerialName("expected_wait_seconds") val expectedWaitSeconds: Int? = null,
)

@Serializable
data class SpeakingSessionStatus(
    @SerialName("session_id") val sessionId: String,
    val status: String,
    @SerialName("turn_number") val turnNumber: Int = 0,
    @SerialName("latest_client_turn_id") val latestClientTurnId: String? = null,
    @SerialName("latest_tutor_text") val latestTutorText: String? = null,
    @SerialName("has_latest_audio") val hasLatestAudio: Boolean = false,
    @SerialName("practice_complete") val practiceComplete: Boolean = false,
    @SerialName("remaining_seconds") val remainingSeconds: Int = 0,
)

@Serializable
data class SpeakingPlanStatus(val exists: Boolean = false, val generating: Boolean = false)

@Serializable
data class SpeakingTranslation(val text: String, val translation: String)

@Serializable
private data class SpeakingHint(val reply: String)

@Serializable
private data class SpeakingEvent(
    val type: String,
    @SerialName("turn_number") val turnNumber: Int? = null,
    val say: String? = null,
    @SerialName("practice_complete") val practiceComplete: Boolean? = null,
    val pcm: String? = null,
    val detail: String? = null,
)

data class SpeakingTurnResult(
    val turnNumber: Int?,
    val tutorText: String,
    val practiceComplete: Boolean,
)

class SpeakingInterrupted(message: String) : Exception(message)

class SpeakingRecording(val wav: ByteArray, val seconds: Double)

/**
 * One speaking call (iOS `SpeakingTurnClient`): opens the server session,
 * records the learner as 16 kHz WAV, and plays the tutor's streamed
 * 24 kHz PCM through an AudioTrack.
 */
class SpeakingClient(
    private val backend: BackendClient,
    context: Context,
) {
    private var lessonId: String? = null
    private var sessionId: String? = null
    private var recorder: AudioRecord? = null
    @Volatile private var recording = false
    private var recordThread: Thread? = null
    private var recordBuffer = ByteArrayOutputStream()
    private var track: AudioTrack? = null
    private var lastTutorAudio: List<ByteArray> = emptyList()

    private val audioFocus = AudioFocusHelper(
        context = context,
        focusGain = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
        onLoss = {
            if (recording) {
                cancelRecording()
                onRecordingInterrupted?.invoke()
            }
        },
    )

    var onRecordingInterrupted: (() -> Unit)? = null

    val currentSessionId: String? get() = sessionId

    private val base get() = "/me/lesson-sessions/$lessonId/speaking/sessions/$sessionId"

    suspend fun start(lessonId: String): SpeakingStart {
        val start: SpeakingStart = backend.decode(
            SpeakingStart.serializer(),
            backend.send("POST", "/me/lesson-sessions/$lessonId/speaking/sessions", body = ByteArray(0).toRequestBody()).body,
        )
        this.lessonId = lessonId
        sessionId = start.sessionId
        return start
    }

    fun resumeSession(lessonId: String, sessionId: String) {
        this.lessonId = lessonId
        this.sessionId = sessionId
    }

    @SuppressLint("MissingPermission") // The screen asks for RECORD_AUDIO before Starta.
    fun startRecording() {
        audioFocus.request()
        val minBuffer = AudioRecord.getMinBufferSize(RECORD_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val record = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            RECORD_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuffer, RECORD_RATE),
        )
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            throw IllegalStateException("The microphone recording could not be started.")
        }
        recordBuffer = ByteArrayOutputStream()
        record.startRecording()
        recorder = record
        recording = true
        recordThread = thread(name = "speaking-record") {
            val chunk = ByteArray(3200)
            while (recording) {
                val read = record.read(chunk, 0, chunk.size)
                if (read > 0) synchronized(recordBuffer) { recordBuffer.write(chunk, 0, read) }
            }
        }
    }

    fun finishRecording(): SpeakingRecording? {
        val record = recorder ?: return null
        recording = false
        recordThread?.join(500)
        recordThread = null
        runCatching { record.stop() }
        record.release()
        recorder = null
        val pcm = synchronized(recordBuffer) { recordBuffer.toByteArray() }
        return SpeakingRecording(wav(pcm), pcm.size / (RECORD_RATE * 2.0))
    }

    /** Safely discards an in-progress recording without closing the Speaking session. */
    fun cancelRecording() {
        val record = recorder ?: return
        recording = false
        recordThread?.join(500)
        recordThread = null
        runCatching { record.stop() }
        record.release()
        recorder = null
        synchronized(recordBuffer) { recordBuffer.reset() }
        audioFocus.abandon()
    }

    suspend fun sessionStatus(): SpeakingSessionStatus {
        check(sessionId != null) { "Speaking practice has not started." }
        return backend.get(base)
    }

    /**
     * Sends one recording (null for the tutor's opening) and returns once the
     * reply has finished playing, with turn metadata and whether practice is complete.
     */
    suspend fun performTurn(
        audio: ByteArray?,
        clientTurnId: String? = null,
        beforeSpeech: (suspend () -> Unit)?,
        onTurnCommitted: ((Int?, String) -> Unit)? = null,
        onTutorSpeechStarted: (String) -> Unit,
    ): SpeakingTurnResult {
        check(sessionId != null) { "Speaking practice has not started." }
        val body = audio?.toRequestBody("audio/wav".toMediaType()) ?: ByteArray(0).toRequestBody()
        val headers = if (!clientTurnId.isNullOrBlank()) mapOf("X-Speaking-Turn-Id" to clientTurnId) else emptyMap()
        val response = backend.openStream(
            method = "POST",
            path = "$base/turns",
            body = body,
            headers = headers,
            timeoutSeconds = if (audio == null) 90 else 60,
        )
        return consumeTurnResponse(response, beforeSpeech, onTurnCommitted, onTutorSpeechStarted)
            ?: throw SpeakingInterrupted("Empty speaking turn response.")
    }

    /** Attaches to an in-flight turn or replays the latest committed turn (`null` on 204). */
    suspend fun recoverLatestTurn(
        beforeSpeech: (suspend () -> Unit)?,
        onTurnCommitted: ((Int?, String) -> Unit)? = null,
        onTutorSpeechStarted: (String) -> Unit,
    ): SpeakingTurnResult? {
        check(sessionId != null) { "Speaking practice has not started." }
        val response = backend.openStream(
            method = "GET",
            path = "$base/turns/latest",
            timeoutSeconds = 90,
            passStatuses = setOf(204),
        )
        if (response.code == 204) {
            response.close()
            return null
        }
        return consumeTurnResponse(response, beforeSpeech, onTurnCommitted, onTutorSpeechStarted)
    }

    private suspend fun consumeTurnResponse(
        response: Response,
        beforeSpeech: (suspend () -> Unit)?,
        onTurnCommitted: ((Int?, String) -> Unit)?,
        onTutorSpeechStarted: (String) -> Unit,
    ): SpeakingTurnResult? = coroutineScope {
        audioFocus.request()
        val player = newTrack()
        track = player
        val pcmQueue = Channel<ByteArray>(Channel.UNLIMITED)
        var totalFrames = 0L
        val writer = launch(Dispatchers.IO) {
            for (pcm in pcmQueue) player.write(pcm, 0, pcm.size)
        }
        val received = mutableListOf<ByteArray>()
        var sawEvent = false
        var turnNumber: Int? = null
        var text = ""
        var complete = false
        var started = false
        var queuedBytes = 0
        var startupTimer: Job? = null

        fun startSpeech() {
            if (started || queuedBytes == 0) return
            started = true
            startupTimer?.cancel()
            player.play()
            onTutorSpeechStarted(text)
        }

        try {
            response.use {
                val source = response.body!!.source()
                while (true) {
                    val line = withContext(Dispatchers.IO) { source.readUtf8Line() } ?: break
                    if (line.isBlank()) continue
                    sawEvent = true
                    val event = backend.json.decodeFromString(SpeakingEvent.serializer(), line)
                    when (event.type) {
                        "turn" -> {
                            turnNumber = event.turnNumber
                            text = event.say.orEmpty()
                            complete = event.practiceComplete == true
                            onTurnCommitted?.invoke(turnNumber, text)
                        }
                        "audio" -> {
                            val pcm = Base64.decode(event.pcm ?: continue, Base64.DEFAULT)
                            if (pcm.size < 2) continue
                            val first = received.isEmpty()
                            if (first && beforeSpeech != null) beforeSpeech()
                            ensureActive()
                            received += pcm
                            totalFrames += pcm.size / 2
                            pcmQueue.trySend(pcm)
                            if (!started) {
                                queuedBytes += pcm.size
                                if (queuedBytes >= STARTUP_BYTES) {
                                    startSpeech()
                                } else if (first) {
                                    startupTimer = launch {
                                        delay(STARTUP_MS)
                                        startSpeech()
                                    }
                                }
                            }
                        }
                        "done" -> startSpeech()
                        "error" -> throw SpeakingInterrupted(event.detail ?: "The tutor audio was interrupted.")
                    }
                }
            }
            if (!sawEvent) return@coroutineScope null
            ensureActive()
            startSpeech()
            lastTutorAudio = received
            pcmQueue.close()
            writer.join()
            if (started) awaitDrain(player, totalFrames)
            SpeakingTurnResult(turnNumber = turnNumber, tutorText = text, practiceComplete = complete)
        } catch (e: Throwable) {
            if (received.isNotEmpty()) lastTutorAudio = received
            startupTimer?.cancel()
            pcmQueue.close()
            writer.cancel()
            throw e
        } finally {
            withContext(NonCancellable) {
                releaseTrack(player)
                audioFocus.abandon()
            }
        }
    }

    /** Plays the last tutor reply again from memory; returns when done. */
    suspend fun replayLastTutorSpeech() = coroutineScope {
        val audio = lastTutorAudio
        if (audio.isEmpty()) return@coroutineScope
        audioFocus.request()
        val player = newTrack()
        track = player
        try {
            player.play()
            withContext(Dispatchers.IO) { audio.forEach { player.write(it, 0, it.size) } }
            awaitDrain(player, audio.sumOf { it.size / 2L })
        } finally {
            withContext(NonCancellable) {
                releaseTrack(player)
                audioFocus.abandon()
            }
        }
    }

    suspend fun suggestReply(): String =
        backend.decode(SpeakingHint.serializer(), backend.send("POST", "$base/reply-hint", body = ByteArray(0).toRequestBody()).body).reply

    suspend fun translateTutorLine(): SpeakingTranslation = backend.get("$base/translation")

    suspend fun translateReplyHint(): SpeakingTranslation = backend.get("$base/reply-hint/translation")

    suspend fun stop(notifyServer: Boolean = true) {
        cancelRecording()
        track?.let { releaseTrack(it) }
        audioFocus.abandon()
        lastTutorAudio = emptyList()
        val lesson = lessonId
        val session = sessionId
        lessonId = null
        sessionId = null
        if (notifyServer && lesson != null && session != null) {
            // Best effort; the server also expires the session at its hard timeout.
            runCatching { backend.send("DELETE", "/me/lesson-sessions/$lesson/speaking/sessions/$session") }
        }
    }

    private fun newTrack(): AudioTrack {
        val minBuffer = AudioTrack.getMinBufferSize(PLAY_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        return AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(PLAY_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build(),
            )
            .setBufferSizeInBytes(maxOf(minBuffer * 4, PLAY_RATE * 2))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
    }

    private suspend fun awaitDrain(player: AudioTrack, totalFrames: Long) {
        var stalled = 0
        var last = -1L
        while (true) {
            val head = player.playbackHeadPosition.toLong() and 0xFFFFFFFFL
            if (head >= totalFrames) break
            if (head == last) stalled++ else stalled = 0
            if (stalled > 50) break // 1 s without progress: give up waiting
            last = head
            delay(20)
        }
    }

    private fun releaseTrack(player: AudioTrack) {
        runCatching { player.pause(); player.flush(); player.stop() }
        player.release()
        if (track === player) track = null
    }

    companion object {
        private const val RECORD_RATE = 16_000
        private const val PLAY_RATE = 24_000
        private const val STARTUP_MS = 250L
        private const val STARTUP_BYTES = (PLAY_RATE * STARTUP_MS / 1000 * 2).toInt()

        suspend fun planStatus(backend: BackendClient, lessonId: String): SpeakingPlanStatus =
            backend.get("/me/lesson-sessions/$lessonId/speaking/plan")

        suspend fun regeneratePlan(backend: BackendClient, lessonId: String) {
            backend.send("POST", "/me/lesson-sessions/$lessonId/speaking/plan/regenerate", body = ByteArray(0).toRequestBody())
        }

        private fun wav(pcm: ByteArray): ByteArray {
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
                put("RIFF".toByteArray())
                putInt(36 + pcm.size)
                put("WAVEfmt ".toByteArray())
                putInt(16)
                putShort(1) // PCM
                putShort(1) // mono
                putInt(RECORD_RATE)
                putInt(RECORD_RATE * 2)
                putShort(2)
                putShort(16)
                put("data".toByteArray())
                putInt(pcm.size)
            }.array()
            return header + pcm
        }
    }
}
