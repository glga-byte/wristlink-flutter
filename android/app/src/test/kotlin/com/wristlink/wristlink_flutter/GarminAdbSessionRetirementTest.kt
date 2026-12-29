package com.wristlink.wristlink_flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.Closeable

class GarminAdbSessionRetirementTest {
    @Test
    fun connectedListenerDisconnectsWithoutWakeupAndWaitsForSdkThread() {
        val harness = Harness(connected = true)
        harness.stop()
        assertEquals(1, harness.disconnects)
        assertEquals(0, harness.wakeups)
        harness.advance(100)
        assertTrue(harness.results.isEmpty())
        harness.active = false
        harness.advance(200)
        assertEquals(listOf<GarminTransportError?>(null), harness.results)
    }

    @Test
    fun idleListenerOnlyDisconnectsAfterWakeSocketAccepted() {
        val harness = Harness()
        harness.stop()
        assertEquals(1, harness.wakeups)
        assertEquals(0, harness.disconnects)

        harness.finishWake()
        harness.advance(100)
        assertEquals(0, harness.disconnects)
        assertFalse(harness.wakeClosed)
        harness.connected = true
        harness.advance(200)
        assertEquals(1, harness.disconnects)
        assertFalse(harness.wakeClosed)
        harness.active = false
        harness.advance(300)
        assertTrue(harness.wakeClosed)
        assertNull(harness.results.single())
    }

    @Test
    fun activeListenerThatCannotStopTimesOutAndLateWakeCloses() {
        val harness = Harness()
        harness.stop()
        harness.advance(7000)
        assertEquals("timeout", harness.results.single()?.code)
        assertEquals(0, harness.disconnects)
        harness.finishWake()
        assertTrue(harness.wakeClosed)
        harness.advance(7500)
        assertEquals(1, harness.results.size)
    }

    @Test
    fun alreadyInactiveListenerCompletesWithoutOpeningSocket() {
        val harness = Harness()
        harness.active = false
        harness.stop()
        harness.advance(0)
        assertEquals(0, harness.wakeups)
        assertEquals(0, harness.disconnects)
        assertNull(harness.results.single())
    }

    @Test
    fun sdkDisconnectFailureDoesNotContinueWithReplacement() {
        val harness = Harness(connected = true)
        harness.failDisconnect = true
        harness.stop()
        harness.advance(0)

        assertEquals("sdkUnavailable", harness.results.single()?.code)
        assertTrue(harness.active)
        assertEquals(0, harness.wakeups)
    }

    @Test
    fun stoppedListenerWaitsForWriteBeforeContinuingWithReplacement() {
        val harness = Harness(connected = true)
        harness.writing = true
        harness.stop()
        harness.active = false
        harness.advance(100)
        assertEquals(1, harness.disconnects)
        assertTrue(harness.results.isEmpty())
        harness.writing = false
        harness.advance(200)
        assertNull(harness.results.single())
    }

    @Test
    fun writeThatDoesNotReturnPreventsReplacement() {
        val harness = Harness(active = false)
        harness.writing = true
        harness.stop()
        harness.advance(7000)
        assertEquals("timeout", harness.results.single()?.code)
        assertEquals(0, harness.wakeups)
    }

    @Test
    fun idleListenerWakeupCannotBecomeTheClientOfAnOutstandingWrite() {
        val harness = Harness()
        harness.writing = true
        harness.stop()
        harness.advance(100)
        assertEquals(0, harness.wakeups)
        harness.writing = false
        harness.advance(200)
        assertEquals(1, harness.wakeups)
    }

    private class Harness(
        var connected: Boolean = false,
        var active: Boolean = true,
    ) {
        var now = 0L
        var wakeups = 0
        var disconnects = 0
        var wakeClosed = false
        var failDisconnect = false
        var writing = false
        val results = mutableListOf<GarminTransportError?>()
        val scheduled = mutableListOf<Pair<Long, () -> Unit>>()
        var finishWake: (Closeable?) -> Unit = {}

        val retirement = GarminAdbSessionRetirement(
            isActive = { active },
            isConnected = { connected },
            disconnect = {
                disconnects += 1
                if (failDisconnect) throw IllegalStateException("disconnect failed")
            },
            wakeIdleListener = {
                wakeups += 1
                finishWake = it
            },
            schedule = { delay, task -> scheduled.add(now + delay to task) },
            clock = { now },
            isWriting = { writing },
        )

        fun stop() = retirement.stop(results::add)

        fun finishWake() = finishWake(Closeable { wakeClosed = true })

        fun advance(time: Long) {
            now = time
            while (true) {
                val task = scheduled.firstOrNull { it.first <= now } ?: return
                scheduled.remove(task)
                task.second()
            }
        }
    }
}
