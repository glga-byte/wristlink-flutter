package com.wristlink.wristlink_flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GarminDeviceQueryOwnerTest {
    @Test
    fun overlappingQueriesKeepPreviousCacheVisibleUntilNewestAtomicPublish() {
        val previous = mapOf(1L to "previous-app")
        val owner = GarminDeviceQueryOwner(previous)
        val first = owner.begin()
        val second = owner.begin()

        assertEquals(previous, owner.snapshot)
        assertEquals(
            GarminDeviceQueryPublication.SUPERSEDED,
            owner.publish(first, mapOf(1L to "stale-app")),
        )
        assertEquals(previous, owner.snapshot)
        assertEquals(
            GarminDeviceQueryPublication.PUBLISHED,
            owner.publish(second, mapOf(2L to "newest-app")),
        )
        assertEquals(mapOf(2L to "newest-app"), owner.snapshot)
    }

    @Test
    fun failedQueryLeavesLastValidSendLookupSnapshotIntact() {
        val previous = mapOf(1L to "sendable-app")
        val owner = GarminDeviceQueryOwner(previous)
        val generation = owner.begin()

        assertTrue(owner.fail(generation))
        assertEquals("sendable-app", owner.snapshot[1L])
        assertFalse(owner.fail(generation))
    }

    @Test
    fun invalidatedQueryCannotPublishAStaleResult() {
        val owner = GarminDeviceQueryOwner(mapOf(1L to "previous-app"))
        val generation = owner.begin()

        owner.invalidate(emptyMap())

        assertEquals(
            GarminDeviceQueryPublication.SUPERSEDED,
            owner.publish(generation, mapOf(1L to "late-app")),
        )
        assertTrue(owner.snapshot.isEmpty())
    }

    @Test
    fun authoritativeEmptyQueryAtomicallyClearsPreviousSendLookup() {
        val owner = GarminDeviceQueryOwner(mapOf(1L to "sendable-app"))
        val generation = owner.begin()

        assertEquals(
            GarminDeviceQueryPublication.PUBLISHED,
            owner.publish(generation, emptyMap()),
        )
        assertTrue(owner.snapshot.isEmpty())
    }

    @Test
    fun deviceCallbacksUseCurrentRegistrationAndStableSdkIdentity() {
        val discovered = com.garmin.android.connectiq.IQDevice(12345L, "Simulator")
        val callback = com.garmin.android.connectiq.IQDevice(12345L, "Simulator")
        assertTrue(discovered !== callback)
        assertTrue(garminDeviceCallbackIsCurrent(3, 3, discovered.deviceIdentifier, callback.deviceIdentifier))
        assertFalse(garminDeviceCallbackIsCurrent(null, 3, 12345L, 12345L))
        assertFalse(garminDeviceCallbackIsCurrent(4, 3, 12345L, 12345L))
        assertFalse(garminDeviceCallbackIsCurrent(3, 3, 12345L, 54321L))
    }

    @Test
    fun wirelessAppCallbacksRequireCurrentRegistrationAndMatchingConfiguredAppId() {
        val configured = "6F0A9BF688EB4E6F90012ECAEE68B11D"
        val callback = com.garmin.android.connectiq.IQApp("6f0a9bf6-88eb-4e6f-9001-2ecaee68b11d", 1)
        val mode = GarminConnectionMode.WIRELESS
        assertTrue(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 6, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, null, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 54321L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 12345L, configured, "other"))
        assertFalse(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 12345L, configured, ""))
    }

    @Test
    fun tetheredCallbackAliasIsValidOnlyForCurrentSimulatorRegistration() {
        val configured = "6F0A9BF688EB4E6F90012ECAEE68B11D"
        val callback = com.garmin.android.connectiq.IQApp("", "Simulator App", 1)
        val mode = GarminConnectionMode.TETHERED
        assertTrue(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 6, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, null, 5, 12345L, 12345L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 54321L, configured, callback.applicationId))
        assertFalse(garminAppCallbackIsCurrent(mode, 5, 5, 12345L, 12345L, "", callback.applicationId))
    }
}
