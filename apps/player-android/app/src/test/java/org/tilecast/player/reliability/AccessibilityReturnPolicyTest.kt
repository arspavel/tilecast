package org.tilecast.player.reliability

import org.junit.Assert.*
import org.junit.Test
import java.time.*

class AccessibilityReturnPolicyTest {
    @Test fun excludesSettingsAndInstaller(){val policy=AccessibilityReturnPolicy(Duration.ofSeconds(5),2,Duration.ofMinutes(10));val now=Instant.now();assertFalse(policy.shouldReturn("com.android.settings",now.minusSeconds(20),now,false));assertFalse(policy.shouldReturn("com.google.android.packageinstaller",now.minusSeconds(20),now,false))}
    @Test fun honorsDelayPauseAndLoopLimit(){val policy=AccessibilityReturnPolicy(Duration.ofSeconds(5),2,Duration.ofMinutes(10));val now=Instant.now();assertFalse(policy.shouldReturn("example.app",now,now,false));assertFalse(policy.shouldReturn("example.app",now.minusSeconds(10),now,true));assertTrue(policy.shouldReturn("example.app",now.minusSeconds(10),now,false));policy.recordAttempt(now);policy.recordAttempt(now);assertFalse(policy.shouldReturn("example.app",now.minusSeconds(10),now,false))}

    @Test fun resumesAtTheEndOfTheAttemptWindow() {
        val policy = AccessibilityReturnPolicy(Duration.ofSeconds(5), 2, Duration.ofMinutes(10))
        val firstAttempt = Instant.parse("2026-01-01T10:00:00Z")
        policy.recordAttempt(firstAttempt)
        policy.recordAttempt(firstAttempt.plusSeconds(15))

        val retryAt = firstAttempt.plusSeconds(600)
        assertEquals(retryAt, policy.retryAt(firstAttempt.plusSeconds(30)))
        assertFalse(policy.shouldReturn("example.app", firstAttempt, retryAt.minusMillis(1), false))
        assertTrue(policy.shouldReturn("example.app", firstAttempt, retryAt, false))
    }

    @Test fun confirmedReturnRestoresTheBudgetForTheNextExit() {
        val policy = AccessibilityReturnPolicy(Duration.ofSeconds(5), 1, Duration.ofMinutes(10))
        val attempt = Instant.parse("2026-01-01T10:00:00Z")
        policy.recordAttempt(attempt)
        policy.confirmForeground()

        val nextExit = attempt.plusSeconds(10)
        assertTrue(policy.shouldReturn("example.app", nextExit, nextExit.plusSeconds(5), false))
    }
}
