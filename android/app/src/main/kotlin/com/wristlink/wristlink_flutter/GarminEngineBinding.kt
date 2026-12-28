package com.wristlink.wristlink_flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** One engine's channels and result lifetime; all engines share the SDK session owner. */
internal class GarminEngineBinding(private val messenger: BinaryMessenger) {
    var attached = true
        private set
    private var registered = false

    fun register(
        modeCalls: MethodChannel.MethodCallHandler,
        modeEvents: EventChannel.StreamHandler,
        deviceCalls: MethodChannel.MethodCallHandler,
        deviceEvents: EventChannel.StreamHandler,
        sendCalls: MethodChannel.MethodCallHandler,
        acknowledgementEvents: EventChannel.StreamHandler,
    ) {
        if (registered || !attached) return
        registered = true
        MethodChannel(messenger, MODE_CHANNEL).setMethodCallHandler(modeCalls)
        EventChannel(messenger, MODE_EVENTS_CHANNEL).setStreamHandler(modeEvents)
        MethodChannel(messenger, DEVICE_CHANNEL).setMethodCallHandler(deviceCalls)
        EventChannel(messenger, DEVICE_EVENTS_CHANNEL).setStreamHandler(deviceEvents)
        MethodChannel(messenger, SEND_CHANNEL).setMethodCallHandler(sendCalls)
        EventChannel(messenger, ACKNOWLEDGEMENTS_CHANNEL).setStreamHandler(acknowledgementEvents)
    }

    fun unregister() {
        if (!attached) return
        attached = false
        if (!registered) return
        MethodChannel(messenger, MODE_CHANNEL).setMethodCallHandler(null)
        EventChannel(messenger, MODE_EVENTS_CHANNEL).setStreamHandler(null)
        MethodChannel(messenger, DEVICE_CHANNEL).setMethodCallHandler(null)
        EventChannel(messenger, DEVICE_EVENTS_CHANNEL).setStreamHandler(null)
        MethodChannel(messenger, SEND_CHANNEL).setMethodCallHandler(null)
        EventChannel(messenger, ACKNOWLEDGEMENTS_CHANNEL).setStreamHandler(null)
    }

    fun result(delegate: MethodChannel.Result): MethodChannel.Result = object : MethodChannel.Result {
        private val completion = BridgeCompletion()

        override fun success(result: Any?) {
            completion.run { if (attached) delegate.success(result) }
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            completion.run { if (attached) delegate.error(errorCode, errorMessage, errorDetails) }
        }

        override fun notImplemented() {
            completion.run { if (attached) delegate.notImplemented() }
        }
    }

    private companion object {
        const val MODE_CHANNEL = "wristlink/garmin_transport_mode"
        const val MODE_EVENTS_CHANNEL = "wristlink/garmin_transport_mode_events"
        const val DEVICE_CHANNEL = "wristlink/garmin_devices"
        const val DEVICE_EVENTS_CHANNEL = "wristlink/garmin_device_events"
        const val SEND_CHANNEL = "wristlink/garmin_send"
        const val ACKNOWLEDGEMENTS_CHANNEL = "wristlink/garmin_acknowledgements"
    }
}
