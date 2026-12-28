package com.wristlink.wristlink_flutter

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class GarminTransportModePreferenceTest {
    @Test
    fun nativeCapabilityMatchesTheFlavor() {
        assertEquals(BuildConfig.FLAVOR == "dev", BuildConfig.GARMIN_TETHERED_ENABLED)
    }

    @Test
    fun absentAndInvalidPreferencesChooseWireless() {
        listOf(null, "invalid", "TETHERED", "", 1).forEach { value ->
            assertEquals(GarminConnectionMode.WIRELESS, Store(value).preference().load())
        }
    }

    @Test
    fun devSelectionsAreDurableAcrossPreferenceInstances() {
        val store = Store()
        val preference = store.preference()

        preference.persist(GarminConnectionMode.TETHERED)
        assertEquals("tethered", store.value)
        assertEquals(GarminConnectionMode.TETHERED, store.preference().load())

        store.preference().persist(GarminConnectionMode.WIRELESS)
        assertEquals("wireless", store.value)
        assertEquals(GarminConnectionMode.WIRELESS, store.preference().load())
    }

    @Test
    fun productionIgnoresSavedTetheredModeWithoutReadingOrWriting() {
        val store = Store("tethered")
        val preference = store.preference(supportsTethered = false)

        assertEquals(GarminConnectionMode.WIRELESS, preference.load())
        val failure = assertThrows(GarminTransportModeException::class.java) {
            preference.persist(GarminConnectionMode.TETHERED)
        }

        assertEquals("unsupportedPlatform", failure.error.code)
        assertEquals(0, store.reads)
        assertEquals(0, store.writes)
        assertEquals("tethered", store.value)
    }

    @Test
    fun failedPreferenceCommitReportsStorageFailureAndKeepsPreviousSelection() {
        val store = Store("wireless")
        store.canCommit = false
        val preference = store.preference()

        val failure = assertThrows(GarminTransportModeException::class.java) {
            preference.persist(GarminConnectionMode.TETHERED)
        }

        assertEquals("storageFailure", failure.error.code)
        assertEquals(GarminConnectionMode.WIRELESS, preference.load())
        assertEquals(1, store.writes)
    }

    @Test
    fun preferenceReadAndWriteExceptionsMapToStorageFailure() {
        val preference = GarminTransportModePreference(
            supportsTethered = true,
            readPreference = { throw IllegalStateException("read failed") },
            writePreference = { throw IllegalStateException("write failed") },
        )
        val readFailure = assertThrows(GarminTransportModeException::class.java) {
            preference.load()
        }
        val writeFailure = assertThrows(GarminTransportModeException::class.java) {
            preference.persist(GarminConnectionMode.TETHERED)
        }

        assertEquals("storageFailure", readFailure.error.code)
        assertEquals("storageFailure", writeFailure.error.code)
    }

    @Test
    fun directProductionModeChannelRequestCannotReachSessionOwner() {
        val store = Store("tethered")
        var handled = false
        val handler = GarminTransportModeMethodHandler(
            store.preference(supportsTethered = false),
        ) { _, _ -> handled = true }
        val result = Result()

        handler.onMethodCall(
            MethodCall("setMode", mapOf("transportMode" to "tethered")),
            result,
        )

        assertEquals("unsupportedPlatform", result.errorCode)
        assertFalse(handled)
        assertEquals(0, store.writes)
    }

    @Test
    fun devModeChannelDelegatesAndReportsTypedPreferenceErrors() {
        val store = Store()
        val preference = store.preference()
        val handler = GarminTransportModeMethodHandler(preference) { call, result ->
            val mode = GarminConnectionMode.fromWireValue(call.argument<String>("transportMode"))
                ?: error("Invalid test mode")
            preference.persist(mode)
            result.success(mode.wireValue)
        }

        val success = Result()
        val request = MethodCall("setMode", mapOf("transportMode" to "tethered"))
        handler.onMethodCall(request, success)
        assertTrue(success.succeeded)
        assertEquals("tethered", success.value)
        assertNull(success.errorCode)

        store.canCommit = false
        val failure = Result()
        handler.onMethodCall(
            MethodCall("setMode", mapOf("transportMode" to "wireless")),
            failure,
        )
        assertFalse(failure.succeeded)
        assertEquals("storageFailure", failure.errorCode)
        assertEquals(GarminConnectionMode.TETHERED, preference.load())
    }

    private class Store(var value: Any? = null) {
        var reads = 0
        var writes = 0
        var canCommit = true

        fun preference(supportsTethered: Boolean = true) = GarminTransportModePreference(
            supportsTethered = supportsTethered,
            readPreference = {
                reads += 1
                value
            },
            writePreference = { newValue ->
                writes += 1
                if (canCommit) value = newValue
                canCommit
            },
        )
    }

    private class Result : MethodChannel.Result {
        var succeeded = false
        var value: Any? = null
        var errorCode: String? = null

        override fun success(result: Any?) {
            succeeded = true
            value = result
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            this.errorCode = errorCode
        }

        override fun notImplemented() {
            error("Mode channel should handle this method")
        }
    }
}
