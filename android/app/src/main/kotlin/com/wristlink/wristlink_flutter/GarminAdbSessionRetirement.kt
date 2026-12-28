package com.wristlink.wristlink_flutter

import java.io.Closeable

/**
 * SDK 2.4.0 does not stop its ADB listener when ConnectIQ switches strategies.
 * The SDK disconnect operation also assumes a client exists after leaving its
 * accept loop. Wake an idle listener before disconnecting, then let its
 * thread and queued callbacks finish before shutting down the ConnectIQ SDK.
 */
internal class GarminAdbSessionRetirement(
    private val isActive: () -> Boolean,
    private val isConnected: () -> Boolean,
    private val disconnect: () -> Unit,
    private val wakeIdleListener: ((Closeable?) -> Unit) -> Unit,
    private val schedule: (Long, () -> Unit) -> Unit,
    private val clock: () -> Long,
    private val isWriting: () -> Boolean = { false },
) {
    fun stop(complete: (GarminTransportError?) -> Unit) {
        val deadline = clock() + RETIREMENT_TIMEOUT_MS
        var wakeSocket: Closeable? = null
        var wakeInProgress = false
        var disconnectRequested = false
        val completion = BridgeCompletion()

        fun finish(error: GarminTransportError?) {
            completion.run {
                runCatching { wakeSocket?.close() }
                // Continue on the next main-thread turn so SDK status
                // callbacks posted by the stopped ADB thread can run first.
                schedule(0) { complete(error) }
            }
        }

        fun poll() {
            if (completion.isCompleted) return
            try {
                val listenerActive = isActive()
                if (!listenerActive && !isWriting()) {
                    finish(null)
                    return
                }
                if (clock() >= deadline) {
                    finish(GarminTransportError("timeout", "Garmin simulator transport did not shut down."))
                    return
                }
                if (listenerActive && !disconnectRequested && isConnected()) {
                    disconnectRequested = true
                    disconnect()
                } else if (listenerActive && !disconnectRequested && !isWriting() &&
                    !wakeInProgress && wakeSocket == null
                ) {
                    // The SDK write uses the singleton client. Do not put a
                    // wakeup socket in its path while the write can still run.
                    wakeInProgress = true
                    wakeIdleListener { socket ->
                        if (completion.isCompleted) {
                            runCatching { socket?.close() }
                        } else {
                            wakeInProgress = false
                            wakeSocket = socket
                        }
                    }
                }
                schedule(POLL_INTERVAL_MS, ::poll)
            } catch (_: RuntimeException) {
                finish(GarminTransportError("sdkUnavailable", "Garmin simulator transport could not be retired."))
            }
        }
        poll()
    }

    private companion object {
        const val RETIREMENT_TIMEOUT_MS = 7000L
        const val POLL_INTERVAL_MS = 50L
    }
}
