package com.wristlink.wristlink_flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GarminTetheredSendWorkerTest {
    @Test
    fun serializesWritesFromBothEnginesAndCompletesOnlyOnMain() {
        val harness = Harness()
        harness.submit("foreground") { done ->
            done(null)
            done(GarminTransportError("nativeFailure", "Late SDK callback."))
        }
        harness.submit("background") { done ->
            done(GarminTransportError.uncertainSend())
        }

        assertEquals(1, harness.work.size)
        harness.runWorker()
        assertTrue(harness.results.isEmpty())
        assertTrue(harness.work.isEmpty())
        harness.runMain()
        harness.runWorker()
        harness.runMain()
        assertEquals(listOf("foreground", "background"), harness.written)
        assertEquals(listOf("foreground" to null, "background" to "transportOutcomeUnknown"), harness.results)
        assertFalse(harness.sender.hasActiveWrite)
    }

    @Test
    fun timeoutBeforeStartPreventsAnyWriteEvenIfExecutorAlreadyHasTheTask() {
        val harness = Harness()
        harness.submit("one")
        harness.submit("two")
        harness.expire()
        harness.runWorker()
        harness.runMain()
        assertTrue(harness.written.isEmpty())
        assertEquals(listOf("one" to "transportTimeout", "two" to "transportTimeout"), harness.results)
    }

    @Test
    fun timeoutAfterStartIsUncertainAndLateCompletionDoesNotSettleTwice() {
        val harness = Harness()
        harness.submit("one") { done ->
            harness.expire()
            assertTrue(harness.sender.hasActiveWrite)
            done(null)
        }
        harness.runWorker()
        harness.runMain()
        assertEquals(listOf("one"), harness.written)
        assertEquals(listOf("one" to "transportOutcomeUnknown"), harness.results)
    }

    @Test
    fun revokedOrExpiredAdmissionCannotStartOnWorker() {
        val harness = Harness()
        val detached = harness.submit("detached")
        detached.revoke()
        harness.runWorker()
        harness.runMain()

        harness.submit("expired", admissionDeadline = 5)
        harness.now = 5
        harness.runWorker()
        harness.runMain()
        assertTrue(harness.written.isEmpty())
        assertEquals(listOf("detached" to "sdkUnavailable", "expired" to "sdkUnavailable"), harness.results)
    }

    @Test
    fun retiringSessionCancelsQueuedWritesAndTracksWriteUntilItReturns() {
        val harness = Harness()
        harness.submit("writing") { done ->
            harness.sender.cancelUnstarted()
            assertTrue(harness.sender.hasActiveWrite)
            done(null)
        }
        harness.submit("queued")
        harness.runWorker()
        harness.runMain()

        harness.submit("replacement")
        harness.runWorker()
        harness.runMain()
        assertEquals(listOf("writing", "replacement"), harness.written)
        assertEquals(
            listOf("queued" to "sdkUnavailable", "writing" to null, "replacement" to null),
            harness.results,
        )
    }

    @Test
    fun retiringSessionCancelsDispatchedWriteBeforeItStarts() {
        val harness = Harness()
        harness.submit("retired")
        harness.sender.cancelUnstarted()
        harness.runWorker()
        harness.runMain()
        assertTrue(harness.written.isEmpty())
        assertEquals(listOf("retired" to "sdkUnavailable"), harness.results)
    }

    @Test
    fun disconnectedEndpointCannotSendEvenAfterMainDispatch() {
        val harness = Harness()
        harness.submit("dispatched")
        harness.submit("queued")
        harness.endpointAvailable = false
        harness.runWorker()
        harness.runMain()
        assertTrue(harness.written.isEmpty())
        assertEquals(
            listOf("dispatched" to "deviceUnavailable", "queued" to "deviceUnavailable"),
            harness.results,
        )
    }

    private class Harness {
        var now = 0L
        var endpointAvailable = true
        val written = mutableListOf<String>()
        val results = mutableListOf<Pair<String, String?>>()
        val work = ArrayDeque<Runnable>()
        private val main = ArrayDeque<() -> Unit>()
        private val timers = mutableSetOf<() -> Unit>()
        val sender = GarminTetheredSendWorker(
            worker = { work.addLast(it) },
            postToMain = { main.addLast(it) },
            scheduleTimeout = { _, task ->
                timers.add(task)
                GarminSendTimeout { timers.remove(task) }
            },
            clock = { now },
            timeoutMillis = 30,
        )

        fun submit(
            label: String,
            admissionDeadline: Long = 100,
            send: ((GarminTransportError?) -> Unit) -> Unit = { it(null) },
        ): GarminSendAdmission {
            val admission = GarminSendAdmission(admissionDeadline) { now }
            sender.submit(
                admission = admission,
                endpointIsCurrent = { endpointAvailable },
                endpointCanWrite = { endpointAvailable },
                send = { done ->
                    written.add(label)
                    send(done)
                },
                completion = { results.add(label to it?.code) },
            )
            return admission
        }

        fun runWorker() = work.removeFirst().run()

        fun runMain() {
            while (main.isNotEmpty()) main.removeFirst().invoke()
        }

        fun expire() {
            now = 30
            timers.toList().forEach { it() }
        }
    }
}
