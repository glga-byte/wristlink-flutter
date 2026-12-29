package com.wristlink.wristlink_flutter

import com.garmin.android.connectiq.IQApp
import java.util.Locale

internal object GarminBridgeMapping {
    const val UNKNOWN_COMPANION_STATE = "unknown"
    const val NATIVE_DISCOVERY_FAILURE_MESSAGE = "Garmin device discovery failed."
    private const val UNKNOWN_DEVICE_NAME = "Garmin device"

    fun mapReachability(status: String?): String {
        return when (normalizeNativeStatus(status)) {
            "not_connected", "not_paired" -> "offline"
            "connected" -> "reachable"
            "", "unknown" -> "unknown"
            else -> "nearby"
        }
    }

    fun mapCompanionStatus(status: String?): String {
        return when (normalizeNativeStatus(status)) {
            "not_installed", "not_supported" -> "missing"
            "installed" -> "installed"
            else -> UNKNOWN_COMPANION_STATE
        }
    }

    fun companionStateForMode(mode: GarminConnectionMode, nativeStatus: String?): String =
        if (mode == GarminConnectionMode.TETHERED) UNKNOWN_COMPANION_STATE
        else mapCompanionStatus(nativeStatus)

    fun appIdsMatch(configuredId: String, actualId: String?): Boolean {
        val configured = normalizeAppId(configuredId)
        return configured.isNotEmpty() && configured == normalizeAppId(actualId.orEmpty())
    }

    fun usableAppHandle(
        mode: GarminConnectionMode,
        configuredId: String,
        actualId: String?,
        nativeStatus: String?,
        connected: Boolean,
    ): Boolean {
        if (!appIdsMatch(configuredId, actualId)) return false
        val state = mapCompanionStatus(nativeStatus)
        return when (mode) {
            GarminConnectionMode.WIRELESS -> state == "installed"
            GarminConnectionMode.TETHERED -> connected && state != "missing"
        }
    }

    fun tetheredEndpointReady(
        nativeStatus: String?,
        hasAppHandle: Boolean,
        hasAcknowledgementRegistration: Boolean,
    ): Boolean =
        mapReachability(nativeStatus) == "reachable" && hasAppHandle && hasAcknowledgementRegistration

    // ADB messages carry an empty application ID in Mobile SDK 2.4.0.
    // The receiver registration alias is separate from the configured app handle.
    fun acknowledgementRegistrationApp(mode: GarminConnectionMode, configuredApp: IQApp): IQApp =
        if (mode == GarminConnectionMode.TETHERED) IQApp("") else configuredApp

    // IQApp strips whitespace/hyphens and uppercases its UUID.
    private fun normalizeAppId(value: String): String =
        value.replace(Regex("[\\s\\-]"), "").uppercase(Locale.ROOT)

    fun completeCompanionStates(
        deviceIds: Iterable<Long>,
        resolvedStates: Map<Long, String>,
    ): Map<Long, String> {
        return deviceIds.associateWith { deviceId ->
            resolvedStates[deviceId] ?: UNKNOWN_COMPANION_STATE
        }
    }

    fun devicePayload(
        id: String,
        name: String?,
        modelName: String?,
        family: String?,
        unitId: String?,
        nativeStatus: String?,
        companionInstallState: String,
    ): Map<String, Any?> {
        return mapOf(
            "id" to id,
            "name" to name?.takeUnless { it.isBlank() }.orDefaultDeviceName(),
            "modelName" to modelName?.takeUnless { it.isBlank() },
            "family" to family?.takeUnless { it.isBlank() },
            "unitId" to unitId?.takeUnless { it.isBlank() },
            "reachability" to mapReachability(nativeStatus),
            "companionInstallState" to companionInstallState,
        )
    }

    private fun normalizeNativeStatus(status: String?): String {
        return status
            ?.trim()
            ?.lowercase()
            ?.substringAfterLast('.')
            .orEmpty()
    }

    private fun String?.orDefaultDeviceName(): String {
        return this ?: UNKNOWN_DEVICE_NAME
    }
}
