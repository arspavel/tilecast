package org.tilecast.player.reliability

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.os.PowerManager
import androidx.core.content.ContextCompat
import android.graphics.Bitmap
import android.os.Build
import android.view.Display
import androidx.annotation.RequiresApi
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import org.tilecast.player.MainActivity
import java.time.Duration
import java.time.Instant

class TilecastAccessibilityService:AccessibilityService(){
    companion object {
        @Volatile private var active:TilecastAccessibilityService?=null

        fun confirmPlayerForeground() {
            active?.let { service ->
                service.foregroundPackage = service.packageName
                service.cancelReturns()
                service.policy?.confirmForeground()
            }
        }

        fun requestLock():Boolean=
            active?.performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)?:false

        @RequiresApi(Build.VERSION_CODES.R)
        suspend fun captureDisplay(maxWidth:Int,maxHeight:Int):Bitmap?=
            active?.captureDisplayInternal(maxWidth,maxHeight)
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private suspend fun captureDisplayInternal(
        maxWidth:Int,
        maxHeight:Int,
    ):Bitmap?=suspendCancellableCoroutine { continuation ->
        takeScreenshot(
            Display.DEFAULT_DISPLAY,
            mainExecutor,
            object:TakeScreenshotCallback {
                override fun onSuccess(result:ScreenshotResult) {
                    val buffer=result.hardwareBuffer
                    val source=runCatching {
                        Bitmap.wrapHardwareBuffer(buffer,result.colorSpace)
                            ?.copy(Bitmap.Config.ARGB_8888,false)
                    }.getOrNull()
                    buffer.close()

                    if(source==null){
                        if(continuation.isActive)continuation.resume(null)
                        return
                    }

                    val scale=minOf(
                        1f,
                        maxWidth.toFloat()/source.width,
                        maxHeight.toFloat()/source.height,
                    )
                    val width=(source.width*scale).toInt().coerceAtLeast(1)
                    val height=(source.height*scale).toInt().coerceAtLeast(1)
                    val output=if(
                        width==source.width&&height==source.height
                    ) source else Bitmap.createScaledBitmap(
                        source,
                        width,
                        height,
                        true,
                    ).also { source.recycle() }

                    if(continuation.isActive)continuation.resume(output)
                    else output.recycle()
                }

                override fun onFailure(errorCode:Int){
                    if(continuation.isActive)continuation.resume(null)
                }
            },
        )
    }
    private val handler = Handler(Looper.getMainLooper())
    private val store by lazy { getSharedPreferences("tilecast-reliability", Context.MODE_PRIVATE) }
    private var foregroundPackage: String? = null
    private var exitedAt = Instant.EPOCH
    private var policy: AccessibilityReturnPolicy? = null
    private var policySignature = ""
    private var watchingPower = false
    private val returnToPlayer = Runnable { returnIfAllowed() }
    private val recoverProcess = Runnable {
        val foreground = foregroundPackage
        if (canReturn() && !autoReturnPaused() &&
            (foreground == null || !isExcluded(foreground))
        ) {
            store.edit().putString("accessibility-return-state", "process_relaunch_requested").apply()
            launchPlayer()
        }
    }
    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                cancelReturns()
            } else {
                scheduleReturn()
            }
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val observedPackage = event.packageName?.toString() ?: return
        if (store.getBoolean("request-lock", false)) {
            store.edit().putBoolean("request-lock", false).apply()
            cancelReturns()
            performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
            return
        }
        // Repeated window events from the same package must not postpone recovery.
        if (observedPackage == foregroundPackage) return
        foregroundPackage = observedPackage
        cancelReturns()
        if (!store.getBoolean("accessibility-enabled-by-policy", false) || observedPackage == packageName) return
        val now = System.currentTimeMillis()
        store.edit().apply {
            putLong("last-foreground-exit", now)
            if (store.getBoolean("report-foreground-package", false)) putString("last-foreground-package", observedPackage)
        }.apply()
        scheduleReturn()
    }

    private fun scheduleReturn() {
        handler.removeCallbacks(returnToPlayer)
        val foreground = foregroundPackage ?: return
        if (isExcluded(foreground)) return
        exitedAt = Instant.now()
        handler.postDelayed(returnToPlayer, returnDelayMillis())
    }

    private fun returnIfAllowed() {
        val foreground = foregroundPackage ?: return
        if (!canReturn() || isExcluded(foreground) || !autoReturnEnabled()) return
        val pausedUntil = returnPausedUntilMillis()
        val nowMillis = System.currentTimeMillis()
        if (pausedUntil > nowMillis) {
            if (pausedUntil != Long.MAX_VALUE) handler.postDelayed(returnToPlayer, pausedUntil - nowMillis)
            return
        }
        val delayMillis = returnDelayMillis()
        val maximum = store.getInt("maximum-returns", 3).coerceIn(1, 20)
        val window = store.getInt("return-window", 10).coerceIn(1, 120)
        val extra = store.getStringSet("allowed-packages", emptySet()).orEmpty()
        val signature = "$delayMillis|$maximum|$window|${extra.sorted()}"
        if (signature != policySignature) {
            policy = AccessibilityReturnPolicy(Duration.ofMillis(delayMillis), maximum, Duration.ofMinutes(window.toLong()), extra)
            policySignature = signature
        }
        val currentPolicy = checkNotNull(policy)
        val now = Instant.now()
        val remaining = Duration.between(now, exitedAt.plusMillis(delayMillis)).toMillis()
        if (remaining > 0) {
            handler.postDelayed(returnToPlayer, remaining)
            return
        }
        if (!currentPolicy.shouldReturn(foreground, exitedAt, now, false)) {
            store.edit().putString("accessibility-return-state", "loop_prevented").apply()
            scheduleRetry(currentPolicy, now, delayMillis)
            return
        }
        currentPolicy.recordAttempt(now)
        store.edit()
            .putInt("accessibility-return-attempts", currentPolicy.attemptsInWindow(now))
            .putString("accessibility-return-state", "return_requested").apply()
        launchPlayer()
        // A blocked launch may not produce a new window event. Retry with a
        // bounded delay, but cancel as soon as the foreground package changes.
        scheduleRetry(currentPolicy, now, delayMillis)
    }

    private fun scheduleRetry(policy: AccessibilityReturnPolicy, now: Instant, delayMillis: Long) {
        val untilBudgetResets = Duration.between(now, policy.retryAt(now)).toMillis()
        handler.postDelayed(returnToPlayer, maxOf(delayMillis, 15_000L, untilBudgetResets))
    }

    private fun returnDelayMillis() = store.getInt("return-delay", 10).coerceIn(3, 300) * 1000L

    private fun isExcluded(pkg: String) =
        pkg in AccessibilityPackages.defaults || pkg in store.getStringSet("allowed-packages", emptySet()).orEmpty()

    private fun autoReturnEnabled() =
        store.getBoolean("accessibility-enabled-by-policy", false) &&
            !(store.getBoolean("pause-accessibility-during-updates", true) && store.getBoolean("update-active", false))

    private fun returnPausedUntilMillis(): Long {
        val outsideHoursUntil = if (store.getBoolean("inside-active-hours", true)) 0L
            else store.getLong("active-hours-transition", Long.MAX_VALUE)
        val maintenanceUntil = if (store.getBoolean("pause-accessibility-during-admin", true))
            store.getLong("maintenance-until", 0) else 0L
        return maxOf(outsideHoursUntil, maintenanceUntil)
    }

    private fun autoReturnPaused() =
        !autoReturnEnabled() || returnPausedUntilMillis() > System.currentTimeMillis()

    private fun canReturn() =
        getSystemService(PowerManager::class.java).isInteractive &&
            !getSystemService(KeyguardManager::class.java).isKeyguardLocked

    private fun launchPlayer() {
        val intent = BootRecovery.recoveryIntent(this) ?: Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        runCatching { startActivity(intent) }
    }

    private fun cancelReturns() {
        handler.removeCallbacks(returnToPlayer)
        handler.removeCallbacks(recoverProcess)
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        active = this
        if (!watchingPower) {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
            }
            ContextCompat.registerReceiver(this, powerReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
            watchingPower = true
        }
        val attempts = store.getInt("update-relaunch-attempts", 0)
        if (store.getBoolean("update-relaunch-requested", false) && attempts < 3) {
            store.edit().putInt("update-relaunch-attempts", attempts + 1).apply()
            handler.postDelayed({
                if (store.getBoolean("update-relaunch-requested", false) && canReturn()) launchPlayer()
            }, 1500)
        } else if (store.getBoolean("foreground", false) && !autoReturnPaused()) {
            handler.postDelayed(recoverProcess, 1500)
        }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (watchingPower) unregisterReceiver(powerReceiver)
        if (active === this) active = null
        super.onDestroy()
    }

    override fun onInterrupt() {
        cancelReturns()
    }
}
