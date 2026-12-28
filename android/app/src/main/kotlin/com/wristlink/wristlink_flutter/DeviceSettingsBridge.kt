package com.wristlink.wristlink_flutter

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal const val GARMIN_TRANSPORT_MODE_KEY = "garmin_transport_mode"

internal fun deviceSettings(context: Context) =
    context.getSharedPreferences("wristlink_device_settings", Context.MODE_PRIVATE)

internal class DeviceSettingsBridge(private val context: Context) {
    fun register(binaryMessenger: BinaryMessenger) {
        MethodChannel(binaryMessenger, DEVICE_SETTINGS_CHANNEL).setMethodCallHandler { call, result ->
            val key = call.argument<String>("key")
            when (call.method) {
                "readString" -> result.success(deviceSettings(context).getString(key, null))
                "writeString" -> {
                    if (key == GARMIN_TRANSPORT_MODE_KEY) {
                        result.error(
                            "unsupportedOperation",
                            "Garmin transport mode must be changed through the Garmin bridge.",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    val value = call.argument<String>("value").orEmpty()
                    deviceSettings(context).edit().putString(key, value).apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun unregister(binaryMessenger: BinaryMessenger) {
        MethodChannel(binaryMessenger, DEVICE_SETTINGS_CHANNEL).setMethodCallHandler(null)
    }

    private companion object {
        const val DEVICE_SETTINGS_CHANNEL = "wristlink/device_settings"
    }
}
