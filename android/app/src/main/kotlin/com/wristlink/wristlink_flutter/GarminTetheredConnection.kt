package com.wristlink.wristlink_flutter

/** Reconciles ordered SDK status callbacks with samples taken during discovery and send. */
internal class GarminTetheredConnection {
    var connected = false
        private set
    private var awaitingSocketClose = false

    fun observe(sdkConnected: Boolean, callbackConnected: Boolean? = null): Boolean {
        when {
            !sdkConnected || callbackConnected == true -> awaitingSocketClose = false
            // SDK 2.4.0 reports NOT_CONNECTED before it clears its client.
            callbackConnected == false -> awaitingSocketClose = true
        }
        connected = sdkConnected && !awaitingSocketClose
        return connected
    }
}
