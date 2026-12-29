package com.wristlink.wristlink_flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class GarminTransportSessionOwnerTest {
    @Test
    fun persistedModeLoadsBeforeAdmissionAndStartsWithFreshSession() {
        val harness = Harness("tethered")
        val session = harness.owner.load().session
        assertEquals(GarminConnectionMode.TETHERED, session.mode)
        assertNotNull(harness.acquire(harness.foreground, session))
        assertNull(harness.acquire(harness.foreground, session.copy(mode = GarminConnectionMode.WIRELESS)))
    }

    @Test
    fun closesAdmissionAndWaitsForBothEnginesBeforePersistingAndReplacing() {
        val harness = Harness()
        val owner = harness.owner
        val retired = owner.load().session
        val foreground = harness.acquire(harness.foreground, retired)!!
        val background = harness.acquire(harness.background, retired, "message-2")!!
        val responses = mutableListOf<GarminTransportState>()

        owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED, responses::add)

        assertTrue(owner.state.isTransitioning)
        assertEquals(retired, owner.state.session)
        assertEquals(1, harness.readinessClosures)
        assertNull(harness.preferenceValue)
        assertTrue(harness.replacements.isEmpty())
        assertNull(harness.acquire(harness.background, retired, "message-3"))
        assertTrue(owner.ownsAdmission(harness.foreground, retired, foreground, DEVICE_ID, "message-1"))
        assertFalse(owner.release(harness.background, retired, foreground))
        assertTrue(owner.release(harness.foreground, retired, foreground))
        assertTrue(harness.replacements.isEmpty())
        assertTrue(owner.release(harness.background, retired, background))

        val replacement = harness.replacements.single()
        assertEquals(retired, replacement.retired)
        assertEquals(GarminConnectionMode.TETHERED, replacement.selected.mode)
        assertEquals(retired.generation + 1, replacement.selected.generation)
        assertEquals("tethered", harness.preferenceValue)
        assertFalse(owner.isCurrent(retired))
        assertTrue(owner.state.isTransitioning)
        assertNull(harness.acquire(harness.foreground, replacement.selected))
        assertTrue(responses.isEmpty())

        harness.completeReplacement()
        assertFalse(owner.state.isTransitioning)
        assertEquals(owner.state, responses.single())
        val tetheredToken = harness.acquire(harness.foreground, replacement.selected)!!
        assertFalse(owner.release(harness.foreground, retired, foreground))
        assertTrue(owner.ownsAdmission(harness.foreground, replacement.selected, tetheredToken, DEVICE_ID, "message-1"))
        assertTrue(owner.release(harness.foreground, replacement.selected, tetheredToken))

        owner.changeMode(harness.background, GarminConnectionMode.WIRELESS) {}
        val wireless = harness.replacements.last()
        assertEquals(replacement.selected, wireless.retired)
        assertEquals("wireless", harness.preferenceValue)
        harness.completeReplacement()
        assertEquals(GarminConnectionMode.WIRELESS, owner.state.session.mode)
        assertNotEquals(retired, owner.state.session)
    }

    @Test
    fun anotherEngineCannotStartConcurrentTransitionOrRetireCurrentAdmission() {
        val harness = Harness()
        val session = harness.owner.load().session
        val token = harness.acquire(harness.foreground, session)!!
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}

        val failure = assertThrows(GarminTransportModeException::class.java) {
            harness.owner.changeMode(harness.background, GarminConnectionMode.WIRELESS) {}
        }
        assertEquals("transitionInProgress", failure.error.code)
        assertFalse(harness.owner.updateDeadline(harness.background, session, token, 1000))
        assertTrue(harness.owner.ownsAdmission(harness.foreground, session, token, DEVICE_ID, "message-1"))
        assertTrue(harness.replacements.isEmpty())
    }

    @Test
    fun detachedEngineCannotUseOrReleaseAdmissionButExpiryUnblocksTransition() {
        val harness = Harness()
        val session = harness.owner.load().session
        val token = harness.acquire(harness.background, session, deadline = 100)!!
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}
        harness.owner.detach(harness.background)

        assertFalse(harness.owner.ownsAdmission(harness.background, session, token, DEVICE_ID, "message-1"))
        assertFalse(harness.owner.release(harness.background, session, token))
        assertFalse(harness.owner.updateDeadline(harness.background, session, token, 200))
        harness.advance(99)
        assertTrue(harness.replacements.isEmpty())
        harness.advance(100)
        assertEquals(1, harness.replacements.size)
        harness.completeReplacement()
        assertFalse(harness.owner.state.isTransitioning)
    }

    @Test
    fun deadlineUpdatePreservesAdmissionAndObsoleteExpiryDoesNotRetireSession() {
        val harness = Harness()
        val session = harness.owner.load().session
        val token = harness.acquire(harness.foreground, session, deadline = 100)!!
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}
        val obsoleteTimer = harness.expiries.first()
        assertTrue(harness.owner.updateDeadline(harness.foreground, session, token, 200))
        harness.advance(100)
        obsoleteTimer.callback()
        assertTrue(harness.replacements.isEmpty())
        harness.advance(200)
        assertEquals(1, harness.replacements.size)
        assertFalse(harness.owner.release(harness.foreground, session, token))
    }

    @Test
    fun failedPreferenceWriteRetainsOldSessionAndReopensAdmission() {
        val harness = Harness("wireless")
        val session = harness.owner.load().session
        harness.commitSucceeds = false
        val responses = mutableListOf<GarminTransportState>()

        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED, responses::add)

        assertEquals("wireless", harness.preferenceValue)
        assertEquals(session, harness.owner.state.session)
        assertFalse(harness.owner.state.isTransitioning)
        assertEquals("storageFailure", responses.single().error?.code)
        assertTrue(harness.replacements.isEmpty())
        assertNotNull(harness.acquire(harness.foreground, session))
    }

    @Test
    fun failedInitializationKeepsSelectedPreferenceAndAllowsRecovery() {
        val harness = Harness()
        val initial = harness.owner.load().session
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}
        harness.ready = false
        val lateCallback = harness.replacementCompletions.single()
        val sdkError = GarminTransportError("sdkUnavailable", "Initialization failed")
        harness.completeReplacement(sdkError)

        val failedSession = harness.owner.state.session
        assertEquals("tethered", harness.preferenceValue)
        assertEquals(sdkError, harness.owner.state.error)
        assertFalse(harness.owner.state.isTransitioning)
        assertNull(harness.acquire(harness.foreground, failedSession))
        harness.owner.recordSdkOutcome(initial, null)
        assertEquals(sdkError, harness.owner.state.error)

        harness.owner.recoverSdk(harness.background) {}
        val replacement = harness.replacements.last()
        assertEquals(failedSession.mode, replacement.selected.mode)
        assertNotEquals(failedSession, replacement.selected)
        lateCallback(null)
        assertTrue(harness.owner.state.isTransitioning)
        harness.ready = true
        harness.completeReplacement()
        assertFalse(harness.owner.state.isTransitioning)
        assertNull(harness.owner.state.error)
        assertNotNull(harness.acquire(harness.background, replacement.selected))
    }

    @Test
    fun transitionCompletesAcrossEngineDetachmentWithoutReplyingToOldEngine() {
        val harness = Harness()
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {
            error("Detached Flutter engine must not receive a result")
        }
        harness.owner.detach(harness.foreground)
        harness.completeReplacement()

        assertEquals(GarminConnectionMode.TETHERED, harness.owner.state.session.mode)
        assertFalse(harness.owner.state.isTransitioning)
    }

    @Test
    fun expiredAndRetiredAdmissionsCannotStartAnotherSdkSend() {
        val harness = Harness()
        val session = harness.owner.load().session
        val token = harness.acquire(harness.foreground, session, deadline = 100)!!
        harness.advance(100)
        assertNull(harness.owner.beginSend(harness.foreground, session, token, DEVICE_ID, "message-1"))
        val activeToken = harness.acquire(harness.foreground, session, deadline = 200)!!
        val admission = harness.owner.beginSend(harness.foreground, session, activeToken, DEVICE_ID, "message-1")!!
        assertTrue(admission.isValid())
        assertNull(harness.owner.beginSend(harness.foreground, session, activeToken, DEVICE_ID, "message-1"))
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}
        assertTrue(harness.owner.release(harness.foreground, session, activeToken))
        harness.completeReplacement()
        assertFalse(admission.isValid())
        assertNull(harness.owner.beginSend(harness.foreground, session, activeToken, DEVICE_ID, "message-1"))
    }

    @Test
    fun thrownSdkReplacementFailureEndsTransitionWithSelectedModeAndError() {
        val harness = Harness()
        harness.throwReplacement = true
        harness.owner.changeMode(harness.foreground, GarminConnectionMode.TETHERED) {}
        assertEquals("tethered", harness.preferenceValue)
        assertEquals(GarminConnectionMode.TETHERED, harness.owner.state.session.mode)
        assertEquals("sdkUnavailable", harness.owner.state.error?.code)
        assertFalse(harness.owner.state.isTransitioning)
    }

    private class Harness(initialValue: String? = null) {
        val foreground = Any()
        val background = Any()
        var preferenceValue: String? = initialValue
        var commitSucceeds = true
        var throwReplacement = false
        var ready = true
        var now = 0L
        var readinessClosures = 0
        val states = mutableListOf<GarminTransportState>()
        val replacements = mutableListOf<GarminTransportReplacement>()
        val replacementCompletions = mutableListOf<(GarminTransportError?) -> Unit>()
        val expiries = mutableListOf<Expiry>()
        val owner = GarminTransportSessionOwner<Any>(
            preference = GarminTransportModePreference(
                supportsTethered = true,
                readPreference = { preferenceValue },
                writePreference = {
                    if (commitSucceeds) preferenceValue = it
                    commitSucceeds
                },
            ),
            clock = { now },
            scheduleExpiry = { delay, callback ->
                val expiry = Expiry(now + delay, callback)
                expiries.add(expiry)
                GarminSendTimeout { expiry.cancelled = true }
            },
            sdkReady = { ready },
            publishState = states::add,
            closeReadiness = { readinessClosures += 1 },
            replaceSdk = { replacement, complete ->
                if (throwReplacement) throw IllegalStateException("replacement failed")
                replacements.add(replacement)
                replacementCompletions.add(complete)
            },
        )

        fun acquire(
            engine: Any,
            session: GarminTransportSession,
            messageId: String = "message-1",
            deadline: Long = 100,
        ) = owner.acquire(engine, session, DEVICE_ID, messageId, deadline)

        fun advance(time: Long) {
            now = time
            expiries.filter { !it.cancelled && it.deadline <= now }.forEach {
                it.callback()
            }
        }

        fun completeReplacement(error: GarminTransportError? = null) {
            replacementCompletions.last()(error)
        }
    }

    private data class Expiry(val deadline: Long, val callback: () -> Unit, var cancelled: Boolean = false)

    private companion object {
        const val DEVICE_ID = "12345"
    }
}
