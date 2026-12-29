package com.wristlink.wristlink_flutter

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal enum class GarminConnectionMode(val wireValue: String) {
    WIRELESS("wireless"),
    TETHERED("tethered");

    companion object {
        fun fromWireValue(value: Any?): GarminConnectionMode? =
            entries.firstOrNull { it.wireValue == value }
    }
}

internal class GarminTransportModeException(val error: GarminTransportError) :
    RuntimeException(error.message)

internal class GarminTransportModePreference(
    val supportsTethered: Boolean,
    private val readPreference: () -> Any?,
    private val writePreference: (String) -> Boolean,
) {
    constructor(context: Context) : this(
        supportsTethered = BuildConfig.GARMIN_TETHERED_ENABLED,
        readPreference = { deviceSettings(context).all[GARMIN_TRANSPORT_MODE_KEY] },
        writePreference = { value ->
            val settings = deviceSettings(context)
            val previous = settings.all[GARMIN_TRANSPORT_MODE_KEY] as? String
            // A failed commit may already have changed SharedPreferences in memory.
            // Restore the previous selection before reporting the failure.
            var committed = false
            try {
                committed = settings.edit().putString(GARMIN_TRANSPORT_MODE_KEY, value).commit()
                committed
            } finally {
                if (!committed) {
                    settings.edit().putString(GARMIN_TRANSPORT_MODE_KEY, previous).apply()
                }
            }
        },
    )

    fun load(): GarminConnectionMode {
        if (!supportsTethered) return GarminConnectionMode.WIRELESS
        return withStorageError {
            GarminConnectionMode.fromWireValue(readPreference()) ?: GarminConnectionMode.WIRELESS
        }
    }

    fun persist(mode: GarminConnectionMode) {
        requireSupported()
        withStorageError {
            if (!writePreference(mode.wireValue)) throw storageFailure()
        }
    }

    fun requireSupported() {
        if (!supportsTethered) {
            throw GarminTransportModeException(
                GarminTransportError(
                    "unsupportedPlatform",
                    "Connect IQ Simulator mode is unavailable in this Android flavor.",
                ),
            )
        }
    }

    private inline fun <T> withStorageError(operation: () -> T): T {
        return try {
            operation()
        } catch (_: RuntimeException) {
            throw storageFailure()
        }
    }

    private fun storageFailure() = GarminTransportModeException(
        GarminTransportError("storageFailure", "Could not access the Garmin connection mode setting."),
    )
}

/** Flavor authorization is enforced before any mode-channel operation reaches the session owner. */
internal class GarminTransportModeMethodHandler(
    private val preference: GarminTransportModePreference,
    private val handleSupportedCall: (MethodCall, MethodChannel.Result) -> Unit,
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            preference.requireSupported()
            handleSupportedCall(call, result)
        } catch (failure: GarminTransportModeException) {
            result.error(failure.error.code, failure.error.message, null)
        }
    }
}
