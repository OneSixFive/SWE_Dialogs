package se.jaha.android.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat
import se.jaha.android.MainActivity
import se.jaha.android.R

/**
 * Lightweight `mediaPlayback` ForegroundService keeping lesson dialogue playback
 * and Speaking tutor replies alive across Android 14-16 cached-app freezing.
 *
 * Always started while the app is visible (Android 12+ blocks FGS starts from the background).
 */
class MediaPlaybackService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_TOGGLE_PLAYBACK -> {
                onToggleLessonPlayback?.invoke()
                return START_NOT_STICKY
            }
            ACTION_STOP -> {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }

        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Jaha"
        val subtitle = intent?.getStringExtra(EXTRA_SUBTITLE) ?: "Jaha"
        val isPlaying = intent?.getBooleanExtra(EXTRA_IS_PLAYING, true) ?: true
        val showToggle = intent?.getBooleanExtra(EXTRA_SHOW_TOGGLE, false) ?: false

        ensureChannel()
        val notification = buildNotification(title, subtitle, isPlaying, showToggle)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun ensureChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Ljuduppspelning",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            description = "Håller lektionsljud och talövning igång i bakgrunden."
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        title: String,
        subtitle: String,
        isPlaying: Boolean,
        showToggle: Boolean,
    ): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(subtitle)
            .setContentIntent(openIntent)
            .setOngoing(isPlaying)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)

        if (showToggle) {
            val toggleIntent = PendingIntent.getService(
                this,
                1,
                Intent(this, MediaPlaybackService::class.java).setAction(ACTION_TOGGLE_PLAYBACK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val label = if (isPlaying) "Pausa" else "Spela"
            val icon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
            builder.addAction(Notification.Action.Builder(icon, label, toggleIntent).build())
        }
        return builder.build()
    }

    companion object {
        private const val CHANNEL_ID = "jaha_playback"
        private const val NOTIFICATION_ID = 4101
        private const val ACTION_TOGGLE_PLAYBACK = "se.jaha.android.action.TOGGLE_PLAYBACK"
        private const val ACTION_STOP = "se.jaha.android.action.STOP_PLAYBACK"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_SUBTITLE = "subtitle"
        private const val EXTRA_IS_PLAYING = "is_playing"
        private const val EXTRA_SHOW_TOGGLE = "show_toggle"

        @Volatile
        var onToggleLessonPlayback: (() -> Unit)? = null

        @Volatile
        private var speakingActive: Boolean = false

        @Volatile
        private var lessonPauseCallback: (() -> Unit)? = null

        fun lessonDialogueTitle(lessonNumber: Int?): String =
            lessonNumber?.let { "Lektion $it · Dialog" } ?: "Dialog"

        fun speakingTitle(lessonNumber: Int?): String =
            lessonNumber?.let { "Lektion $it · Talövning" } ?: "Talövning"

        fun registerLessonPauseCallback(callback: (() -> Unit)?) {
            lessonPauseCallback = callback
        }

        fun acquireSpeaking(context: Context, lessonNumber: Int?) {
            speakingActive = true
            lessonPauseCallback?.invoke()
            startOrUpdate(
                context = context,
                title = speakingTitle(lessonNumber),
                subtitle = "Jaha",
                isPlaying = true,
                showToggle = false,
            )
        }

        fun releaseSpeaking(context: Context) {
            speakingActive = false
            stop(context)
        }

        fun isSpeakingActive(): Boolean = speakingActive

        fun startOrUpdate(
            context: Context,
            title: String,
            subtitle: String = "Jaha",
            isPlaying: Boolean = true,
            showToggle: Boolean = false,
        ) {
            val intent = Intent(context, MediaPlaybackService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SUBTITLE, subtitle)
                putExtra(EXTRA_IS_PLAYING, isPlaying)
                putExtra(EXTRA_SHOW_TOGGLE, showToggle)
            }
            // Catch BackgroundServiceStartNotAllowedException defensively if the app transitioned mid-call.
            runCatching { ContextCompat.startForegroundService(context.applicationContext, intent) }
        }

        fun stop(context: Context) {
            runCatching { context.applicationContext.stopService(Intent(context.applicationContext, MediaPlaybackService::class.java)) }
        }
    }
}

/** Coordinates Android `AudioFocusRequest` for lesson dialogue and Speaking playback. */
class AudioFocusHelper(
    context: Context,
    private val focusGain: Int = AudioManager.AUDIOFOCUS_GAIN,
    private val onLoss: () -> Unit,
) {
    private val audioManager = context.applicationContext.getSystemService(AudioManager::class.java)
    private var request: AudioFocusRequest? = null

    fun request(): Boolean {
        val manager = audioManager ?: return true
        val existing = request
        if (existing != null) {
            return manager.requestAudioFocus(existing) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val built = AudioFocusRequest.Builder(focusGain)
            .setAudioAttributes(attrs)
            .setOnAudioFocusChangeListener { change ->
                if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    onLoss()
                }
            }
            .build()
        request = built
        return manager.requestAudioFocus(built) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    fun abandon() {
        val manager = audioManager ?: return
        request?.let { manager.abandonAudioFocusRequest(it) }
        request = null
    }
}
