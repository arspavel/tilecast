package org.tilecast.player.reliability

import java.time.Duration
import java.time.Instant

object AccessibilityPackages {
    val defaults=setOf("org.tilecast.player","com.android.settings","com.android.systemui","com.android.packageinstaller","com.google.android.packageinstaller","com.android.permissioncontroller","com.google.android.permissioncontroller","com.android.captiveportallogin","com.google.android.tv.setupwizard")
}
class AccessibilityReturnPolicy(
    private val delay: Duration,
    private val maximumReturns: Int,
    private val window: Duration,
    extraExcluded: Set<String> = emptySet(),
) {
    private val attempts = ArrayDeque<Instant>()
    private val excluded = AccessibilityPackages.defaults + extraExcluded

    fun shouldReturn(packageName: String, exitedAt: Instant, now: Instant, paused: Boolean): Boolean =
        !paused && packageName !in excluded &&
            !now.isBefore(exitedAt.plus(delay)) && retryAt(now) == now

    fun retryAt(now: Instant): Instant {
        val activeAttempts = attemptsInWindow(now)
        if (activeAttempts < maximumReturns) return now
        return attempts[activeAttempts - maximumReturns].plus(window)
    }

    fun recordAttempt(now: Instant) {
        attempts.addLast(now)
    }

    fun confirmForeground() {
        attempts.clear()
    }

    fun attemptsInWindow(now: Instant): Int {
        val cutoff = now.minus(window)
        while (attempts.firstOrNull()?.isAfter(cutoff) == false) attempts.removeFirst()
        return attempts.size
    }
}
