package com.wristlink.wristlink_flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GarminTetheredConnectionTest {
    @Test
    fun disconnectCallbackOverridesStaleConnectedSampleUntilNewClient() {
        val connection = GarminTetheredConnection()
        assertTrue(connection.observe(sdkConnected = true, callbackConnected = true))
        assertFalse(connection.observe(sdkConnected = true, callbackConnected = false))
        assertFalse(connection.observe(sdkConnected = true))
        assertTrue(connection.observe(sdkConnected = true, callbackConnected = true))
    }

    @Test
    fun refreshCanObserveNewSocketAfterOfflineSampleWithoutWaitingForCallback() {
        val connection = GarminTetheredConnection()
        assertTrue(connection.observe(sdkConnected = true))
        assertFalse(connection.observe(sdkConnected = true, callbackConnected = false))
        assertFalse(connection.observe(sdkConnected = false))
        assertTrue(connection.observe(sdkConnected = true))
    }

    @Test
    fun closedSocketInvalidatesTheAppQueryEvenWithAnOlderConnectedCallback() {
        val connection = GarminTetheredConnection()
        val queries = GarminDeviceQueryOwner("app registered")
        assertTrue(connection.observe(sdkConnected = true))
        val oldQuery = queries.begin()
        assertFalse(connection.observe(sdkConnected = false, callbackConnected = true))
        queries.invalidate("offline")
        assertEquals(
            GarminDeviceQueryPublication.SUPERSEDED,
            queries.publish(oldQuery, "stale app"),
        )
        assertEquals("offline", queries.snapshot)
    }
}
