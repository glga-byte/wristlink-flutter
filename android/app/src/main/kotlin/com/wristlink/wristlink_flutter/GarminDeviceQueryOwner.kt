package com.wristlink.wristlink_flutter

internal enum class GarminDeviceQueryPublication { PUBLISHED, SUPERSEDED }

internal fun garminDeviceCallbackIsCurrent(
    registrationGeneration: Long?,
    callbackGeneration: Long,
    registeredDeviceId: Long,
    callbackDeviceId: Long,
): Boolean =
    registrationGeneration == callbackGeneration && registeredDeviceId == callbackDeviceId

internal fun garminAppCallbackIsCurrent(
    mode: GarminConnectionMode,
    registrationGeneration: Long?,
    callbackGeneration: Long,
    registeredDeviceId: Long,
    callbackDeviceId: Long,
    configuredAppId: String,
    callbackAppId: String,
): Boolean =
    garminDeviceCallbackIsCurrent(
        registrationGeneration,
        callbackGeneration,
        registeredDeviceId,
        callbackDeviceId,
    ) && when (mode) {
        GarminConnectionMode.WIRELESS ->
            GarminBridgeMapping.appIdsMatch(configuredAppId, callbackAppId)
        // The SDK ADB receiver dispatches app messages using an empty ID.
        // This alias is never the configured app handle used to send.
        GarminConnectionMode.TETHERED ->
            configuredAppId.isNotBlank() && callbackAppId.isEmpty()
    }

/** Keeps the last valid cache visible until the newest query publishes atomically. */
internal class GarminDeviceQueryOwner<Snapshot>(initialSnapshot: Snapshot) {
    private var nextGeneration = 0
    private var currentGeneration: Int? = null
    private var publishedSnapshot = initialSnapshot

    val snapshot: Snapshot
        @Synchronized get() = publishedSnapshot

    @Synchronized
    fun begin(): Int {
        nextGeneration += 1
        currentGeneration = nextGeneration
        return nextGeneration
    }

    @Synchronized
    fun isCurrent(generation: Int): Boolean = currentGeneration == generation

    @Synchronized
    fun publish(
        generation: Int,
        snapshot: Snapshot,
    ): GarminDeviceQueryPublication {
        if (currentGeneration != generation) {
            return GarminDeviceQueryPublication.SUPERSEDED
        }
        publishedSnapshot = snapshot
        currentGeneration = null
        return GarminDeviceQueryPublication.PUBLISHED
    }

    @Synchronized
    fun fail(generation: Int): Boolean {
        if (currentGeneration != generation) return false
        currentGeneration = null
        return true
    }

    @Synchronized
    fun updateSnapshot(transform: (Snapshot) -> Snapshot) {
        publishedSnapshot = transform(publishedSnapshot)
    }

    @Synchronized
    fun invalidate(replacement: Snapshot) {
        currentGeneration = null
        publishedSnapshot = replacement
    }
}
