package com.wristlink.wristlink_flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer

class GarminEngineBindingTest {
    @Test
    fun foregroundAndHeadlessEnginesRegisterTheSameChannelsOnceAndShareSession() {
        val harness = Harness()
        val foreground = Messenger()
        val headless = Messenger()
        val first = GarminEngineBinding(foreground)
        val second = GarminEngineBinding(headless)

        harness.register(first)
        harness.register(second)
        harness.register(first)

        val expectedChannels = setOf(
            "wristlink/garmin_transport_mode",
            "wristlink/garmin_transport_mode_events",
            "wristlink/garmin_devices",
            "wristlink/garmin_device_events",
            "wristlink/garmin_send",
            "wristlink/garmin_acknowledgements",
        )
        assertEquals(expectedChannels, foreground.handlers.keys)
        assertEquals(expectedChannels, headless.handlers.keys)
        assertEquals(6, foreground.registrations)
        assertEquals(6, headless.registrations)
        val state = foreground.invoke("wristlink/garmin_transport_mode", "getState")
        assertEquals(state, headless.invoke("wristlink/garmin_transport_mode", "getState"))

        val session = harness.owner.state.session
        val token = harness.owner.acquire(first, session, "12345", "message", 100)!!
        val request = GarminSendArguments(
            deviceId = "12345",
            message = mapOf("unvalidated" to true),
            mode = session.mode,
            sessionGeneration = session.generation,
            admissionToken = token,
            messageId = "message",
        )
        assertEquals("sdkUnavailable", harness.validator(second).validate(request)?.code)
        assertEquals("sdkUnavailable", harness.validator(first).validate(request.copy(messageId = "other"))?.code)
        assertEquals("sdkUnavailable", harness.validator(first).validate(request.copy(deviceId = "999"))?.code)
        assertNull(harness.validator(first).validate(request))
        assertEquals("sdkUnavailable", harness.validator(first).validate(request)?.code)

        // The worker has an independent channel binding. Detaching the
        // foreground must neither remove its handlers nor let it reuse a token.
        first.unregister()
        harness.owner.detach(first)
        assertTrue(foreground.handlers.isEmpty())
        assertEquals(expectedChannels, headless.handlers.keys)
        assertFalse(harness.owner.release(second, session, token))
        assertEquals("sdkUnavailable", harness.validator(first).validate(request)?.code)
        val workerToken = harness.owner.acquire(second, session, "12345", "worker-message", 100)!!
        assertNull(harness.validator(second).validate(request.copy(
            admissionToken = workerToken,
            messageId = "worker-message",
        )))
    }

    @Test
    fun acknowledgementStreamDeliversRawMapsToBothEnginesAndLateResultIsIgnored() {
        val harness = Harness()
        val foreground = Messenger()
        val headless = Messenger()
        val first = GarminEngineBinding(foreground)
        val second = GarminEngineBinding(headless)
        harness.register(first)
        harness.register(second)
        foreground.invoke("wristlink/garmin_acknowledgements", "listen")
        headless.invoke("wristlink/garmin_acknowledgements", "listen")

        val raw = mapOf<Any, Any>("id" to "unchecked", 7 to "malformed-key")
        GarminTransportMapping.deliverRawMessageMaps(listOf("ignored", raw, raw)) { message ->
            harness.acknowledgements.values.forEach { it.success(message) }
        }
        assertEquals(listOf(raw, raw), foreground.events)
        assertEquals(listOf(raw, raw), headless.events)

        var completions = 0
        val pending = first.result(object : MethodChannel.Result {
            override fun success(result: Any?) { completions += 1 }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { completions += 1 }
            override fun notImplemented() { completions += 1 }
        })
        first.unregister()
        harness.owner.detach(first)
        pending.success(null)
        pending.error("late", null, null)
        assertEquals(0, completions)
    }

    private class Harness {
        val acknowledgements = mutableMapOf<GarminEngineBinding, EventChannel.EventSink>()
        val owner = GarminTransportSessionOwner<GarminEngineBinding>(
            preference = GarminTransportModePreference(
                supportsTethered = true,
                readPreference = { "tethered" },
                writePreference = { true },
            ),
            clock = { 0L },
            scheduleExpiry = { _, _ -> GarminSendTimeout {} },
            sdkReady = { true },
            publishState = {},
            closeReadiness = {},
            replaceSdk = { _, complete -> complete(null) },
        )

        fun register(engine: GarminEngineBinding) {
            val method = MethodChannel.MethodCallHandler { _, result ->
                result.success(owner.load().payload())
            }
            val emptyStream = object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) = Unit
                override fun onCancel(arguments: Any?) = Unit
            }
            val acknowledgementStream = object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    if (events != null) acknowledgements[engine] = events
                }
                override fun onCancel(arguments: Any?) { acknowledgements.remove(engine) }
            }
            engine.register(method, emptyStream, method, emptyStream, method, acknowledgementStream)
        }

        fun validator(engine: GarminEngineBinding) = GarminSendTransportValidator(
            supportsTethered = true,
            activeSession = { owner.state.session },
            beginAdmission = { session, token, id, message ->
                owner.beginSend(engine, session, token, id, message) != null
            },
        )
    }

    private class Messenger : BinaryMessenger {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val events = mutableListOf<Any?>()
        var registrations = 0
        private val codec = StandardMethodCodec.INSTANCE

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) {
                handlers.remove(channel)
            } else {
                registrations += 1
                handlers[channel] = handler
            }
        }

        override fun send(channel: String, message: ByteBuffer?) {
            if (message != null) {
                message.flip()
                events.add(codec.decodeEnvelope(message))
            }
        }

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            send(channel, message)
            callback?.reply(null)
        }

        fun invoke(channel: String, method: String): Any? {
            val request = codec.encodeMethodCall(MethodCall(method, null))
            request.flip()
            var response: Any? = null
            handlers.getValue(channel).onMessage(request) { reply ->
                if (reply != null) {
                    reply.flip()
                    response = codec.decodeEnvelope(reply)
                }
            }
            return response
        }
    }
}
