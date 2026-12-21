package org.tilecast.player.reliability

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import org.tilecast.player.MainActivity
import java.time.Instant
import java.util.UUID

data class BootRecoveryStatus(
    val attemptCount: Int,
    val lastAttemptAt: Instant?,
    val result: String,
    val launchVerified: Boolean,
)

object BootRecovery {
    private const val ACTION_RETRY = "org.tilecast.player.BOOT_RECOVERY_RETRY"
    private const val EXTRA_BOOT_TOKEN = "org.tilecast.player.extra.BOOT_TOKEN"
    private const val RECOVERY_WINDOW_MILLIS = 20 * 60 * 1000L
    private val delays = longArrayOf(15_000, 60_000, 180_000)

    private fun preferences(context: Context) =
        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            context.createDeviceProtectedStorageContext()
        } else {
            context
        }).getSharedPreferences("tilecast-boot-recovery", Context.MODE_PRIVATE)

    fun configure(context: Context, enabled: Boolean) {
        preferences(context).edit().putBoolean("launch-enabled", enabled).apply()
    }

    fun receive(context: Context, action: String?) {
        val store = preferences(context)
        if (!store.getBoolean("launch-enabled", true)) return
        if (action == Intent.ACTION_BOOT_COMPLETED) {
            store.edit()
                .putInt("attempt-count", 0)
                .putBoolean("launch-verified", false)
                .putString("result", "boot_received")
                .putString("boot-token", UUID.randomUUID().toString())
                .putLong("recovery-start", SystemClock.elapsedRealtime())
                .putBoolean("pending", true)
                .apply()
        } else if (action != ACTION_RETRY || !store.getBoolean("pending", false)) {
            return
        }
        val attempt = store.getInt("attempt-count", 0) + 1
        val intent = recoveryIntent(context) ?: return
        val requested = runCatching { context.startActivity(intent) }.isSuccess
        store.edit()
            .putInt("attempt-count", attempt)
            .putLong("last-attempt-at", System.currentTimeMillis())
            .putString("result", if (requested) "launch_requested" else "foreground_launch_blocked")
            .apply()
        if (attempt <= delays.size) {
            schedule(context, attempt, delays[attempt - 1])
        } else {
            store.edit().putString("result", "retry_limit_reached").apply()
        }
    }

    fun recoveryIntent(context: Context): Intent? {
        val store = preferences(context)
        val token = pendingToken(context) ?: return null
        return Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra(EXTRA_BOOT_TOKEN, token)
    }

    private fun pendingToken(context: Context): String? {
        val store = preferences(context)
        if (!store.getBoolean("launch-enabled", true) || !store.getBoolean("pending", false)) return null
        val started = store.getLong("recovery-start", -1)
        if (started < 0 || SystemClock.elapsedRealtime() - started !in 0..RECOVERY_WINDOW_MILLIS) return null
        return store.getString("boot-token", null)
    }

    private fun schedule(context: Context, attempt: Int, delay: Long) {
        val alarm = context.getSystemService(AlarmManager::class.java)
        val retryIntent =
            Intent()
                .setClass(context, BootReceiver::class.java)
                .setPackage(context.packageName)
                .setAction(ACTION_RETRY)
        val pending =
            PendingIntent.getBroadcast(
                context,
                2100 + attempt,
                retryIntent,
                PendingIntent.FLAG_IMMUTABLE,
            )
        alarm.setWindow(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + delay, 5_000, pending)
    }

    fun markForegroundHealthy(context: Context, intent: Intent) {
        val token = intent.getStringExtra(EXTRA_BOOT_TOKEN) ?: return
        if (token != pendingToken(context)) return
        val store = preferences(context)
        val verifiedAt = System.currentTimeMillis()
        store.edit()
            .putBoolean("launch-verified", true)
            .putBoolean("pending", false)
            .remove("boot-token")
            .putString("result", "healthy_foreground")
            .apply()
        context.getSharedPreferences("tilecast-reliability", Context.MODE_PRIVATE)
            .edit().putLong("last-cold-boot", verifiedAt).apply()
    }

    fun status(context: Context): BootRecoveryStatus {
        val preferences = preferences(context)
        return BootRecoveryStatus(
            preferences.getInt("attempt-count", 0),
            preferences.getLong("last-attempt-at", 0).takeIf { it > 0 }?.let(Instant::ofEpochMilli),
            preferences.getString("result", "not_tested") ?: "not_tested",
            preferences.getBoolean("launch-verified", false),
        )
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = BootRecovery.receive(context, intent.action)
}
