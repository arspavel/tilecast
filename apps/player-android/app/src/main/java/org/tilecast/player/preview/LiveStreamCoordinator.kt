package org.tilecast.player.preview

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.tilecast.player.data.ConfigurationRepository
import org.tilecast.player.data.PlayerDatabase
import org.tilecast.player.network.LiveStreamSession
import org.tilecast.player.network.TilecastApi
import org.tilecast.player.network.encodeLiveStreamFrame as encodeTclsFrame
import org.tilecast.player.security.KeystoreCredentialStore
import java.io.ByteArrayOutputStream
import java.time.Instant
import kotlin.math.roundToInt

private const val ACTIVE_RECONCILE_MILLIS = 5_000L
private const val IDLE_RECONCILE_MILLIS = 15_000L
private const val MIN_FRAME_INTERVAL_MILLIS = 125
private const val MIN_CAPTURE_PAUSE_MILLIS = 25L
private const val LOCAL_MAX_WIDTH = 640
private const val LOCAL_MAX_HEIGHT = 360
private const val LOCAL_MAX_FRAME_BYTES = 100 * 1024
/** Status cards change slowly; one a second is plenty and keeps traffic low. */
private const val STATUS_CARD_INTERVAL_MILLIS = 1_000L

/**
 * A separate, storage-free live video-like channel for Studio. Frames leave
 * only through the authenticated player socket and exist only while Studio
 * renews the short session lease.
 */
internal class LiveStreamCoordinator(
    activity: Activity,
    private val blockReason: () -> String?,
    private val sendFrame: (String, Long, Int, Int, ByteArray) -> Boolean,
    private val api: TilecastApi = TilecastApi(),
    private val captureSource: PlayerWindowCapture = PlayerWindowCapture(activity),
    /** Service overlay lines, drawn on a status card when no picture can be taken. */
    private val statusLines: () -> List<String> = { emptyList() },
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val configuration = ConfigurationRepository(PlayerDatabase.get(activity).configuration())
    private val credentials = KeystoreCredentialStore(activity)
    private val wake = Channel<Unit>(Channel.CONFLATED)
    private var pollingJob: Job? = null
    private var captureJob: Job? = null
    private var session: LiveStreamSession? = null
    private var endpoint: Pair<String, String>? = null
    private var lastCardAt = 0L

    fun start() {
        if (pollingJob?.isActive == true) return
        pollingJob = scope.launch { reconcileSessions() }
    }

    fun sessionChanged() {
        wake.trySend(Unit)
    }

    fun stop() {
        pollingJob?.cancel()
        pollingJob = null
        captureJob?.cancel()
        captureJob = null
        session = null
    }

    fun close() {
        stop()
        scope.cancel()
    }

    private suspend fun reconcileSessions() {
        while (scope.isActive) {
            val saved = runCatching { configuration.getOrCreate() }.getOrNull()
            val serverUrl = saved?.serverUrl
            val credential = credentials.read()
            endpoint = if (serverUrl != null && credential != null) serverUrl to credential else null
            val current = if (serverUrl != null && credential != null) {
                runCatching { api.liveStreamSession(serverUrl, credential) }.getOrNull()
            } else {
                null
            }
            applySession(current?.takeIf { it.isSessionActive() })
            val delayMillis = if (session != null) ACTIVE_RECONCILE_MILLIS else IDLE_RECONCILE_MILLIS
            withTimeoutOrNull(delayMillis) { wake.receive() }
        }
    }

    private fun applySession(next: LiveStreamSession?) {
        if (session?.id == next?.id) {
            session = next
            return
        }
        captureJob?.cancel()
        captureJob = null
        session = next
        if (next != null) {
            captureJob = scope.launch { captureFrames(next.id ?: return@launch) }
        }
    }

    private suspend fun captureFrames(sessionId: String) {
        while (scope.isActive) {
            val current = session
            if (current?.id != sessionId || !current.isSessionActive()) return
            val interval = current.frameIntervalMillis.coerceAtLeast(MIN_FRAME_INTERVAL_MILLIS)
            val startedAt = SystemClock.elapsedRealtime()
            val maxWidth = current.maxWidth.coerceIn(1, LOCAL_MAX_WIDTH)
            val maxHeight = current.maxHeight.coerceIn(1, LOCAL_MAX_HEIGHT)
            val maxBytes = current.maxFrameBytes.coerceIn(1, LOCAL_MAX_FRAME_BYTES)
            val blocked = blockReason()
            var sent = false
            var failure: String? = null
            if (blocked == null) {
                when (val captured = captureSource.capture(maxWidth, maxHeight)) {
                    is WindowCapture.Failure -> failure = captured.status
                    is WindowCapture.Success -> {
                        try {
                            val encoded = withContext(Dispatchers.Default) {
                                encodeLiveStreamFrame(captured.bitmap, maxBytes)
                            }
                            if (encoded != null && blockReason() == null && session?.id == sessionId) {
                                deliver(sessionId, encoded)
                                sent = true
                            }
                        } finally {
                            captured.bitmap.recycle()
                        }
                    }
                }
            }
            // Studio must always see something: when the window cannot be
            // captured (protected video, a service screen), send a card that
            // says what the screen is doing instead of nothing.
            val now = SystemClock.elapsedRealtime()
            if (!sent && session?.id == sessionId && now - lastCardAt >= STATUS_CARD_INTERVAL_MILLIS) {
                lastCardAt = now
                val title = when {
                    blocked != null -> "Изображение скрыто: открыт служебный экран плеера"
                    failure == "blank_video_frame" -> "Воспроизводится видео"
                    else -> "Снимок экрана недоступен"
                }
                val lines = if (blocked != null) emptyList() else runCatching { statusLines() }.getOrDefault(emptyList())
                val encoded = withContext(Dispatchers.Default) {
                    val card = renderStatusCard(maxWidth, maxHeight, title, lines)
                    try {
                        encodeLiveStreamFrame(card, maxBytes)
                    } finally {
                        card.recycle()
                    }
                }
                if (encoded != null && session?.id == sessionId) deliver(sessionId, encoded)
            }
            val elapsed = SystemClock.elapsedRealtime() - startedAt
            delay((interval - elapsed).coerceAtLeast(MIN_CAPTURE_PAUSE_MILLIS))
        }
    }

    /** Socket first; over HTTP when the socket is down or reconnecting. */
    private suspend fun deliver(sessionId: String, encoded: EncodedPreview) {
        val capturedAt = System.currentTimeMillis()
        if (sendFrame(sessionId, capturedAt, encoded.width, encoded.height, encoded.bytes)) return
        val (serverUrl, credential) = endpoint ?: return
        runCatching {
            val frame = encodeTclsFrame(sessionId, capturedAt, encoded.width, encoded.height, encoded.bytes).toByteArray()
            api.uploadLiveStreamFrame(serverUrl, credential, frame)
        }
    }

    private fun LiveStreamSession.isSessionActive(): Boolean {
        if (!active || id.isNullOrBlank()) return false
        val expiry = expiresAt?.let { runCatching { Instant.parse(it) }.getOrNull() } ?: return false
        return expiry.isAfter(Instant.now())
    }
}

internal fun encodeLiveStreamFrame(source: Bitmap, maxBytes: Int): EncodedPreview? {
    var current = source
    var ownsCurrent = false
    try {
        repeat(4) {
            for (quality in intArrayOf(50, 42, 34, 28)) {
                val output = ByteArrayOutputStream()
                if (current.compress(Bitmap.CompressFormat.JPEG, quality, output)) {
                    val bytes = output.toByteArray()
                    if (bytes.size <= maxBytes) {
                        return EncodedPreview(bytes, current.width, current.height)
                    }
                }
            }
            if (current.width <= 240 || current.height <= 135) return null
            val next = Bitmap.createScaledBitmap(
                current,
                (current.width * 0.8).roundToInt().coerceAtLeast(1),
                (current.height * 0.8).roundToInt().coerceAtLeast(1),
                true,
            )
            if (ownsCurrent) current.recycle()
            current = next
            ownsCurrent = true
        }
        return null
    } finally {
        if (ownsCurrent) current.recycle()
    }
}

/** A plain card naming what the screen shows, in the webOS player's style. */
internal fun renderStatusCard(width: Int, height: Int, title: String, lines: List<String>): Bitmap {
    val bitmap = Bitmap.createBitmap(width.coerceAtLeast(2), height.coerceAtLeast(2), Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    canvas.drawColor(0xFF0E141B.toInt())
    val unit = bitmap.height / 20f
    val left = unit * 1.5f
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    paint.color = 0xFF5EEAD4.toInt()
    paint.textSize = unit * 0.9f
    paint.isFakeBoldText = true
    canvas.drawText("LSR SIGNAGE", left, unit * 2.2f, paint)
    paint.color = 0xFFF8FAFC.toInt()
    paint.textSize = unit * 1.5f
    canvas.drawText(title.take(60), left, unit * 5.2f, paint)
    paint.color = 0xFFCBD5E1.toInt()
    paint.textSize = unit * 0.95f
    paint.isFakeBoldText = false
    lines.take(8).forEachIndexed { index, line ->
        canvas.drawText(line.take(95), left, unit * (8f + index * 1.6f), paint)
    }
    return bitmap
}
