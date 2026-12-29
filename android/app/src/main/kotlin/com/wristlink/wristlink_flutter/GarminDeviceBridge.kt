package com.wristlink.wristlink_flutter

import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.garmin.android.connectiq.ConnectIQ
import com.garmin.android.connectiq.IQApp
import com.garmin.android.connectiq.IQDevice
import com.garmin.android.connectiq.adb.AdbConnection
import com.garmin.android.connectiq.exception.InvalidStateException
import com.garmin.android.connectiq.exception.ServiceUnavailableException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.IdentityHashMap
import java.util.concurrent.Executors

internal class GarminDeviceBridge(
    context: Context,
    private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) {
    private val context = context.applicationContext
    private val transportModePreference = GarminTransportModePreference(this.context)
    private var connectIq: ConnectIQ? = null
    private var sdkSession: GarminTransportSession? = null
    private var sdkInitialization = GarminSdkInitializationOwner()
    private var sdkNeedsRecovery = false
    private var tetheredConnection = GarminTetheredConnection()
    private val deviceQueries = GarminDeviceQueryOwner(GarminTransportSnapshot())
    private val pendingDeviceRequests = mutableListOf<PendingDeviceRequest>()
    private val registeredDeviceEvents = mutableMapOf<Long, RegisteredDeviceEvent>()
    private val registeredAppEvents = mutableMapOf<AppEventKey, RegisteredAppEvent>()
    private var nextRegistrationGeneration = 0L
    private val registeredMessengers = IdentityHashMap<BinaryMessenger, GarminEngineBinding>()
    private val deviceEventSinks = IdentityHashMap<BinaryMessenger, EventChannel.EventSink>()
    private val modeEventSinks = IdentityHashMap<BinaryMessenger, EventChannel.EventSink>()
    private val acknowledgementEventSinks =
        IdentityHashMap<BinaryMessenger, EventChannel.EventSink>()
    private var sdkInitTimeout: Runnable? = null
    private val tetheredSends = GarminTetheredSendWorker(
        worker = Executors.newSingleThreadExecutor { task -> Thread(task, "WristLinkGarminAdbSend") },
        postToMain = { task -> mainHandler.post(task) },
        scheduleTimeout = ::scheduleOnMain,
        clock = android.os.SystemClock::elapsedRealtime,
        timeoutMillis = SEND_TIMEOUT_MS,
    )
    private val transportOwner = GarminTransportSessionOwner<GarminEngineBinding>(
        preference = transportModePreference,
        clock = System::currentTimeMillis,
        scheduleExpiry = ::scheduleOnMain,
        sdkReady = { sdkInitialization.isReady && connectIq != null && !sdkNeedsRecovery },
        publishState = { state -> modeEventSinks.values.toList().forEach { it.success(state.payload()) } },
        closeReadiness = { deviceQueries.invalidate(deviceQueries.snapshot) },
        replaceSdk = ::replaceSdkSession,
    )

    fun register(binaryMessenger: BinaryMessenger) {
        if (registeredMessengers.containsKey(binaryMessenger)) return
        val engine = GarminEngineBinding(binaryMessenger)
        registeredMessengers[binaryMessenger] = engine
        engine.register(
            modeCalls = GarminTransportModeMethodHandler(transportModePreference) { call, result ->
                handleModeCall(engine, call, engine.result(result))
            },
            modeEvents = object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    if (events == null || !engine.attached) return
                    try {
                        transportModePreference.requireSupported()
                        val state = transportOwner.load()
                        modeEventSinks[binaryMessenger] = events
                        events.success(state.payload())
                    } catch (failure: GarminTransportModeException) {
                        if (transportModePreference.supportsTethered) {
                            modeEventSinks[binaryMessenger] = events
                            events.success(transportOwner.state.payload())
                        } else {
                            events.error(failure.error.code, failure.error.message, null)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    if (engine.attached) modeEventSinks.remove(binaryMessenger)
                }
            },
            deviceCalls = MethodChannel.MethodCallHandler { call, result ->
                when (call.method) {
                    "discoverDevices" -> requestDevices(
                        engine,
                        engine.result(result),
                        GarminDeviceRequest.DISCOVERY,
                    )
                    "hydrateTransport" -> requestDevices(
                        engine,
                        engine.result(result),
                        GarminDeviceRequest.TRANSPORT_HYDRATION,
                    )
                    else -> result.notImplemented()
                }
            },
            deviceEvents = object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    if (events != null && engine.attached) {
                        deviceEventSinks[binaryMessenger] = events
                    }
                }

                override fun onCancel(arguments: Any?) {
                    if (engine.attached) deviceEventSinks.remove(binaryMessenger)
                }
            },
            sendCalls = MethodChannel.MethodCallHandler { call, result ->
                when (call.method) {
                    "sendMessage" -> sendMessage(engine, call.arguments, engine.result(result))
                    else -> result.notImplemented()
                }
            },
            acknowledgementEvents = object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    if (events != null && engine.attached) {
                        acknowledgementEventSinks[binaryMessenger] = events
                    }
                }

                override fun onCancel(arguments: Any?) {
                    if (engine.attached) acknowledgementEventSinks.remove(binaryMessenger)
                }
            },
        )
    }

    fun unregister(binaryMessenger: BinaryMessenger) {
        val engine = registeredMessengers.remove(binaryMessenger) ?: return
        engine.unregister()
        deviceEventSinks.remove(binaryMessenger)
        acknowledgementEventSinks.remove(binaryMessenger)
        modeEventSinks.remove(binaryMessenger)
        transportOwner.detach(engine)
    }

    private fun handleModeCall(
        engine: GarminEngineBinding,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (!engine.attached) return
        val arguments = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
        when (call.method) {
            "getState" -> result.success(transportOwner.load().payload())
            "setMode" -> {
                val mode = GarminConnectionMode.fromWireValue(arguments["transportMode"])
                    ?: return invalidModeArguments(result)
                transportOwner.changeMode(engine, mode) { result.success(it.payload()) }
            }
            "acquireAdmission" -> {
                val session = GarminTransportSession.from(arguments) ?: return invalidModeArguments(result)
                val deviceId = arguments["deviceId"] as? String ?: return invalidModeArguments(result)
                val messageId = arguments["messageId"] as? String ?: return invalidModeArguments(result)
                val deadline = arguments["deadlineEpochMillis"].asWireInteger()
                    ?: return invalidModeArguments(result)
                if (deviceId.toLongOrNull()?.toString() != deviceId || messageId.isBlank()) {
                    return invalidModeArguments(result)
                }
                result.success(transportOwner.acquire(engine, session, deviceId, messageId, deadline))
            }
            "updateAdmissionDeadline" -> {
                val session = GarminTransportSession.from(arguments) ?: return invalidModeArguments(result)
                val token = arguments["token"] as? String ?: return invalidModeArguments(result)
                val deadline = arguments["deadlineEpochMillis"].asWireInteger()
                    ?: return invalidModeArguments(result)
                result.success(transportOwner.updateDeadline(engine, session, token, deadline))
            }
            "releaseAdmission" -> {
                val session = GarminTransportSession.from(arguments) ?: return invalidModeArguments(result)
                val token = arguments["token"] as? String ?: return invalidModeArguments(result)
                result.success(transportOwner.release(engine, session, token))
            }
            else -> result.notImplemented()
        }
    }

    private fun invalidModeArguments(result: MethodChannel.Result) {
        result.error("invalidPayload", "Invalid Garmin transport mode request.", null)
    }

    private fun scheduleOnMain(delay: Long, onTimeout: () -> Unit): GarminSendTimeout {
        val timeout = Runnable(onTimeout)
        mainHandler.postDelayed(timeout, delay)
        return GarminSendTimeout { mainHandler.removeCallbacks(timeout) }
    }

    private fun acquireSdk(session: GarminTransportSession): ConnectIQ? {
        return try {
            val type = when (session.mode) {
                GarminConnectionMode.WIRELESS -> ConnectIQ.IQConnectType.WIRELESS
                GarminConnectionMode.TETHERED -> ConnectIQ.IQConnectType.TETHERED
            }
            ConnectIQ.getInstance(context, type)
        } catch (error: Throwable) {
            Log.w(TAG, "Garmin Connect IQ SDK acquisition failed.", error)
            null
        }
    }

    private fun isCurrentSdk(sdk: ConnectIQ, session: GarminTransportSession): Boolean =
        connectIq === sdk && sdkSession == session && transportOwner.isCurrent(session)

    private fun replaceSdkSession(
        replacement: GarminTransportReplacement,
        complete: (GarminTransportError?) -> Unit,
    ) {
        val retiredSdk = connectIq
        val retiredSession = sdkSession
        clearSdkInitTimeout()
        sdkInitialization = GarminSdkInitializationOwner()
        sdkNeedsRecovery = true
        tetheredConnection = GarminTetheredConnection()
        deviceQueries.invalidate(GarminTransportSnapshot())
        clearEventRegistrations()
        drainPendingDeviceRequests().forEach { completeSupersededQuery(it.result) }

        fun initializeReplacement() {
            if (!transportOwner.isCurrent(replacement.selected)) return
            try {
                // getInstance shuts down the old SDK when the requested type
                // changes. A retry in the same mode must shut it down here.
                if (retiredSession?.mode == replacement.selected.mode && retiredSdk != null) {
                    try {
                        retiredSdk.shutdown(context)
                    } catch (_: InvalidStateException) {
                        // Failed or already stopped SDK initialization.
                    }
                }
                val nextSdk = acquireSdk(replacement.selected)
                if (nextSdk == null) {
                    complete(GarminTransportError("sdkUnavailable", "Garmin Connect IQ Mobile SDK is unavailable."))
                    return
                }
                connectIq = nextSdk
                sdkSession = replacement.selected
                sdkNeedsRecovery = false
                requestDevicesInSession(
                    replacement.selected,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) = complete(null)
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) =
                            complete(
                                if (errorCode == "noAuthorizedDevices") null
                                else GarminTransportError(errorCode, errorMessage ?: "Garmin readiness query failed."),
                            )

                        override fun notImplemented() =
                            complete(GarminTransportError("sdkUnavailable", "Garmin readiness query is unavailable."))
                    },
                    GarminDeviceRequest.TRANSPORT_HYDRATION,
                )
            } catch (error: Throwable) {
                Log.w(TAG, "Garmin transport replacement failed.", error)
                complete(GarminTransportError("sdkUnavailable", "Garmin transport replacement failed."))
            }
        }

        if (retiredSession?.mode == GarminConnectionMode.TETHERED) {
            tetheredSends.cancelUnstarted()
            retireAdbTransport { failure ->
                if (failure == null) initializeReplacement() else complete(failure)
            }
        } else {
            initializeReplacement()
        }
    }

    private fun retireAdbTransport(complete: (GarminTransportError?) -> Unit) {
        val adb = AdbConnection.getInstance()
        GarminAdbSessionRetirement(
            isActive = adb::isActive,
            isConnected = adb::isConnected,
            disconnect = adb::disconnect,
            wakeIdleListener = { callback -> wakeIdleAdbListener(adb, callback) },
            schedule = { delay, task -> mainHandler.postDelayed(task, delay) },
            clock = android.os.SystemClock::elapsedRealtime,
            isWriting = { tetheredSends.hasActiveWrite },
        ).stop(complete)
    }

    private fun wakeIdleAdbListener(adb: AdbConnection, callback: (Closeable?) -> Unit) {
        Thread {
            var socket: Socket? = null
            try {
                if (adb.isActive && !adb.isConnected) {
                    socket = Socket()
                    socket.connect(InetSocketAddress(InetAddress.getLoopbackAddress(), adb.port), 250)
                }
            } catch (_: java.io.IOException) {
                runCatching { socket?.close() }
                socket = null
            }
            mainHandler.post { callback(socket) }
        }.start()
    }

    private fun sendMessage(engine: GarminEngineBinding, arguments: Any?, result: MethodChannel.Result) {
        if (!engine.attached) return
        val sendingSdk = connectIq
        val sendingSession = sdkSession
        var sendAdmission: GarminSendAdmission? = null
        val validator = GarminSendTransportValidator(
            supportsTethered = transportModePreference.supportsTethered,
            activeSession = { sdkSession?.takeIf(transportOwner::isCurrent) },
            beginAdmission = { session, token, deviceId, messageId ->
                sendAdmission = transportOwner.beginSend(engine, session, token, deviceId, messageId)
                sendAdmission != null
            },
        )
        val coordinator = GarminSendCoordinator<IQDevice, IQApp>(
            validateTransport = validator::validate,
            isSdkReady = {
                sdkInitialization.isReady && sendingSdk != null && sendingSession != null &&
                    isCurrentSdk(sendingSdk, sendingSession) && !sdkNeedsRecovery
            },
            findDevice = { deviceId ->
                GarminNativeDeviceLookup.byRawNumericId(
                    deviceId,
                    deviceQueries.snapshot.devices,
                )
            },
            findApp = { device ->
                val tethered = sendingSession?.mode == GarminConnectionMode.TETHERED
                if (tethered) reconcileTetheredConnection(checkNotNull(sendingSdk), sendingSession, device)
                deviceQueries.snapshot.apps[device.deviceIdentifier]?.takeIf { app ->
                    !tethered || registeredAppEvents.containsKey(AppEventKey(device.deviceIdentifier, app.applicationId))
                }
            },
            scheduleTimeout = { onTimeout -> scheduleOnMain(SEND_TIMEOUT_MS, onTimeout) },
            sendTethered = { device, app, message, completion ->
                val sdk = checkNotNull(sendingSdk)
                val session = checkNotNull(sendingSession)
                val key = AppEventKey(device.deviceIdentifier, app.applicationId)
                val registration = registeredAppEvents[key]
                tetheredSends.submit(
                    admission = checkNotNull(sendAdmission),
                    endpointIsCurrent = {
                        isCurrentSdk(sdk, session) && sdkInitialization.isReady && !sdkNeedsRecovery &&
                            reconcileTetheredConnection(sdk, session, device) &&
                            registration != null && registeredAppEvents[key] === registration
                    },
                    endpointCanWrite = { registration?.active == true && isDeviceConnected(sdk, device) },
                    send = { done -> sendTetheredMessage(sdk, device, app, message, done) },
                    completion = { error ->
                        completion(
                            if (error == null && !isCurrentSdk(sdk, session)) GarminTransportError.uncertainSend()
                            else error,
                        )
                    },
                )
            },
            send = { device, app, message, completion ->
                sendingSdk!!.sendMessage(
                    device,
                    app,
                    message,
                    object : ConnectIQ.IQSendMessageListener {
                        override fun onMessageStatus(
                            device: IQDevice,
                            app: IQApp,
                            status: ConnectIQ.IQMessageStatus,
                        ) {
                            mainHandler.post {
                                if (sendingSession != null && isCurrentSdk(sendingSdk, sendingSession)) {
                                    completion(GarminTransportMapping.errorFor(status))
                                } else {
                                    completion(GarminTransportError("sdkUnavailable", "Garmin transport session changed."))
                                }
                            }
                        }
                    },
                )
            },
            mapThrownError = { error ->
                Log.w(TAG, "Garmin message send failed.", error)
                GarminTransportError(
                    code = when (error) {
                        is InvalidStateException,
                        is ServiceUnavailableException,
                        -> "sdkUnavailable"
                        else -> "nativeFailure"
                    },
                    message = "Garmin message send failed.",
                )
            },
        )
        coordinator.execute(arguments) { error ->
            if (error == null) {
                result.success(null)
            } else {
                result.error(error.code, error.message, null)
            }
        }
    }

    private fun sendTetheredMessage(
        sdk: ConnectIQ,
        device: IQDevice,
        app: IQApp,
        message: Map<*, *>,
        completion: (GarminTransportError?) -> Unit,
    ) {
        try {
            sdk.sendMessage(device, app, message) { _, _, status ->
                val error = when (status) {
                    // SDK 2.4.0 reports the same failure for an unavailable
                    // stream and an IOException during write or flush.
                    ConnectIQ.IQMessageStatus.FAILURE_UNKNOWN,
                    ConnectIQ.IQMessageStatus.FAILURE_DURING_TRANSFER,
                    -> GarminTransportError.uncertainSend()
                    else -> GarminTransportMapping.errorFor(status)
                }
                completion(error)
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Garmin simulator write failed.", error)
            completion(
                when (error) {
                    is InvalidStateException,
                    is ServiceUnavailableException,
                    -> GarminTransportError("sdkUnavailable", "Garmin simulator transport is unavailable.")
                    else -> GarminTransportError.uncertainSend()
                },
            )
        }
    }

    private fun requestDevices(
        engine: GarminEngineBinding,
        result: MethodChannel.Result,
        request: GarminDeviceRequest,
    ) {
        if (!engine.attached) return
        val state = try {
            transportOwner.load()
        } catch (failure: GarminTransportModeException) {
            result.error(failure.error.code, failure.error.message, null)
            return
        }
        if (state.isTransitioning) {
            result.error("sdkUnavailable", "Garmin connection mode is changing.", null)
            return
        }
        if (sdkNeedsRecovery) {
            transportOwner.recoverSdk(engine) { recovered ->
                val error = recovered.error
                if (error == null) {
                    requestDevices(engine, result, request)
                } else {
                    result.error(error.code, error.message, null)
                }
            }
            return
        }
        requestDevicesInSession(state.session, result, request)
    }

    private fun requestDevicesInSession(
        session: GarminTransportSession,
        result: MethodChannel.Result,
        request: GarminDeviceRequest,
    ) {
        if (!transportOwner.isCurrent(session)) {
            completeSupersededQuery(result)
            return
        }
        if (session.mode == GarminConnectionMode.WIRELESS &&
            !isPackageInstalled(GARMIN_CONNECT_PACKAGE) && !isPackageInstalled(GARMIN_CONNECT_IQ_PACKAGE)
        ) {
            transportOwner.recordSdkOutcome(
                session,
                GarminTransportError("garminConnectMissing", "Garmin Connect or Connect IQ is not installed."),
            )
            result.error(
                "garminConnectMissing",
                "Garmin Connect or Connect IQ is not installed.",
                null,
            )
            return
        }

        val currentConnectIq = connectIq ?: acquireSdk(session)

        if (currentConnectIq == null) {
            transportOwner.recordSdkOutcome(
                session,
                GarminTransportError("sdkUnavailable", "Garmin Connect IQ Mobile SDK is unavailable."),
            )
            result.error(
                "sdkUnavailable",
                "Garmin Connect IQ Mobile SDK is unavailable.",
                null,
            )
            return
        }
        connectIq = currentConnectIq
        sdkSession = session

        when (val admission = sdkInitialization.admit(request)) {
            GarminSdkInitializationAdmission.Ready -> {
                queryDevices(currentConnectIq, session, result)
                return
            }
            GarminSdkInitializationAdmission.Join -> {
                pendingDeviceRequests.add(PendingDeviceRequest(result, request))
                return
            }
            GarminSdkInitializationAdmission.Unavailable -> {
                result.error(
                    "sdkUnavailable",
                    "Garmin Connect IQ SDK initialization is already unavailable or interactive.",
                    null,
                )
                return
            }
            is GarminSdkInitializationAdmission.Start -> {
                pendingDeviceRequests.add(PendingDeviceRequest(result, request))
                startSdkInitialization(currentConnectIq, session, admission)
            }
        }
    }

    private fun startSdkInitialization(
        currentConnectIq: ConnectIQ,
        session: GarminTransportSession,
        admission: GarminSdkInitializationAdmission.Start,
    ) {
        val requestId = admission.requestId
        val initialization = sdkInitialization

        fun isCurrentInitialization(): Boolean =
            sdkInitialization === initialization && isCurrentSdk(currentConnectIq, session)

        val timeout = Runnable {
            if (!isCurrentInitialization() || !initialization.markTimedOut(requestId)) return@Runnable
            sdkInitTimeout = null
            sdkNeedsRecovery = true
            transportOwner.recordSdkOutcome(
                session,
                GarminTransportError("timeout", "Garmin Connect IQ SDK initialization timed out."),
            )
            drainPendingDeviceRequests().forEach { pendingRequest ->
                pendingRequest.result.error(
                    "timeout",
                    "Garmin Connect IQ SDK initialization timed out.",
                    null,
                )
            }
        }
        sdkInitTimeout = timeout
        mainHandler.postDelayed(timeout, SDK_INIT_TIMEOUT_MS)

        try {
            currentConnectIq.initialize(
                context.applicationContext,
                admission.initializeWithUserInterface,
                object : ConnectIQ.ConnectIQListener {
                    override fun onSdkReady() {
                        mainHandler.post {
                            if (!isCurrentInitialization() || sdkNeedsRecovery ||
                                !initialization.markReady(requestId)
                            ) return@post
                            clearSdkInitTimeout()
                            transportOwner.recordSdkOutcome(session, null)
                            drainPendingDeviceRequests().forEach { pendingRequest ->
                                queryDevices(currentConnectIq, session, pendingRequest.result)
                            }
                        }
                    }

                    override fun onInitializeError(status: ConnectIQ.IQSdkErrorStatus) {
                        mainHandler.post {
                            val code = when (status) {
                                ConnectIQ.IQSdkErrorStatus.GCM_NOT_INSTALLED -> "garminConnectMissing"
                                else -> "sdkUnavailable"
                            }
                            if (!isCurrentInitialization() || !initialization.markFailed(requestId)) return@post
                            clearSdkInitTimeout()
                            sdkNeedsRecovery = true
                            transportOwner.recordSdkOutcome(
                                session,
                                GarminTransportError(code, "Garmin Connect IQ SDK initialization failed: $status"),
                            )
                            drainPendingDeviceRequests().forEach { pendingRequest ->
                                pendingRequest.result.error(
                                    code,
                                    "Garmin Connect IQ SDK initialization failed: $status",
                                    null,
                                )
                            }
                        }
                    }

                    override fun onSdkShutDown() {
                        mainHandler.post {
                            if (!isCurrentInitialization() || !initialization.markShutDown(requestId)) return@post
                            clearSdkInitTimeout()
                            deviceQueries.invalidate(GarminTransportSnapshot())
                            sdkNeedsRecovery = true
                            clearEventRegistrations()
                            transportOwner.recordSdkOutcome(
                                session,
                                GarminTransportError("sdkUnavailable", "Garmin Connect IQ SDK shut down."),
                            )
                            drainPendingDeviceRequests().forEach { pendingRequest ->
                                pendingRequest.result.error(
                                    "sdkUnavailable",
                                    "Garmin Connect IQ SDK shut down during initialization.",
                                    null,
                                )
                            }
                        }
                    }
                },
            )
        } catch (error: Throwable) {
            Log.w(TAG, "Garmin Connect IQ SDK initialization failed.", error)
            if (isCurrentInitialization() && initialization.markFailed(requestId)) {
                clearSdkInitTimeout()
                sdkNeedsRecovery = true
                transportOwner.recordSdkOutcome(
                    session,
                    GarminTransportError("sdkUnavailable", "Garmin Connect IQ SDK initialization failed."),
                )
                drainPendingDeviceRequests().forEach { pendingRequest ->
                    pendingRequest.result.error(
                        "sdkUnavailable",
                        "Garmin Connect IQ SDK initialization failed.",
                        null,
                    )
                }
            }
        }
    }

    private fun clearSdkInitTimeout() {
        sdkInitTimeout?.let { mainHandler.removeCallbacks(it) }
        sdkInitTimeout = null
    }

    private fun drainPendingDeviceRequests(): List<PendingDeviceRequest> {
        val pendingRequests = pendingDeviceRequests.toList()
        pendingDeviceRequests.clear()
        return pendingRequests
    }

    private fun queryDevices(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        result: MethodChannel.Result,
    ) {
        if (!isCurrentSdk(connectIq, session)) {
            completeSupersededQuery(result)
            return
        }
        if (session.mode == GarminConnectionMode.TETHERED) {
            deviceQueries.snapshot.devices.values.singleOrNull()?.let { device ->
                reconcileTetheredConnection(connectIq, session, device)
            }
        }
        val queryGeneration = deviceQueries.begin()
        try {
            val knownDevices = connectIq.getKnownDevices()
            if (knownDevices.isEmpty()) {
                val emptySnapshot = GarminTransportSnapshot(
                    generation = queryGeneration,
                )
                if (deviceQueries.publish(queryGeneration, emptySnapshot) ==
                    GarminDeviceQueryPublication.PUBLISHED
                ) {
                    reconcileEventRegistrations(connectIq, session, emptySnapshot)
                    transportOwner.recordSdkOutcome(session, null)
                    result.error(
                        "noAuthorizedDevices",
                        "No authorized Garmin devices were returned.",
                        null,
                    )
                } else {
                    completeSupersededQuery(result)
                }
                return
            }

            val appId = connectIqAppId()
            if (appId == null) {
                val latestStates = GarminBridgeMapping.completeCompanionStates(
                    knownDevices.map { it.deviceIdentifier },
                    emptyMap(),
                )
                publishQuerySnapshot(
                    connectIq = connectIq,
                    session = session,
                    generation = queryGeneration,
                    devices = knownDevices,
                    apps = emptyMap(),
                    companionStates = latestStates,
                    result = result,
                )
                return
            }

            queryCompanionStates(
                connectIq,
                session,
                knownDevices,
                appId,
                queryGeneration,
                result,
            )
        } catch (error: Throwable) {
            Log.w(TAG, "Garmin device discovery failed.", error)
            if (deviceQueries.fail(queryGeneration)) {
                transportOwner.recordSdkOutcome(
                    session,
                    GarminTransportError("nativeFailure", GarminBridgeMapping.NATIVE_DISCOVERY_FAILURE_MESSAGE),
                )
                result.error(
                    "nativeFailure",
                    GarminBridgeMapping.NATIVE_DISCOVERY_FAILURE_MESSAGE,
                    null,
                )
            } else {
                completeSupersededQuery(result)
            }
        }
    }

    private fun queryCompanionStates(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        devices: List<IQDevice>,
        appId: String,
        queryGeneration: Int,
        result: MethodChannel.Result,
    ) {
        val states = mutableMapOf<Long, String>()
        val apps = mutableMapOf<Long, IQApp>()
        var remaining = devices.size
        val completion = BridgeCompletion()

        fun finish() {
            completion.run {
                if (!isCurrentSdk(connectIq, session) || !deviceQueries.isCurrent(queryGeneration)) {
                    completeSupersededQuery(result)
                    return@run
                }
                val latestStates = GarminBridgeMapping.completeCompanionStates(
                    devices.map { it.deviceIdentifier },
                    states,
                )
                publishQuerySnapshot(
                    connectIq = connectIq,
                    session = session,
                    generation = queryGeneration,
                    devices = devices,
                    apps = apps,
                    companionStates = latestStates,
                    result = result,
                )
            }
        }

        lateinit var timeout: Runnable

        fun recordState(device: IQDevice, companionState: String) {
            if (completion.isCompleted || states.containsKey(device.deviceIdentifier)) return
            states[device.deviceIdentifier] = companionState
            remaining -= 1
            if (remaining == 0) {
                mainHandler.removeCallbacks(timeout)
                finish()
            }
        }

        timeout = Runnable { finish() }
        mainHandler.postDelayed(timeout, COMPANION_STATUS_TIMEOUT_MS)

        devices.forEach { device ->
            if (session.mode == GarminConnectionMode.TETHERED &&
                !reconcileTetheredConnection(connectIq, session, device)
            ) {
                recordState(device, GarminBridgeMapping.UNKNOWN_COMPANION_STATE)
                return@forEach
            }
            try {
                connectIq.getApplicationInfo(
                    appId,
                    device,
                    object : ConnectIQ.IQApplicationInfoListener {
                        override fun onApplicationInfoReceived(app: IQApp) {
                            mainHandler.post {
                                if (completion.isCompleted || states.containsKey(device.deviceIdentifier)) {
                                    return@post
                                }
                                val matchingApp = GarminBridgeMapping.appIdsMatch(appId, app.applicationId)
                                val companionState = if (matchingApp) {
                                    GarminBridgeMapping.companionStateForMode(session.mode, app.status?.name)
                                } else {
                                    GarminBridgeMapping.UNKNOWN_COMPANION_STATE
                                }
                                if (GarminBridgeMapping.usableAppHandle(
                                        session.mode,
                                        appId,
                                        app.applicationId,
                                        app.status?.name,
                                        connected = session.mode == GarminConnectionMode.WIRELESS ||
                                            isCurrentSdk(connectIq, session) &&
                                            deviceQueries.isCurrent(queryGeneration) &&
                                            reconcileTetheredConnection(connectIq, session, device),
                                    )
                                ) {
                                    apps[device.deviceIdentifier] = app
                                } else {
                                    apps.remove(device.deviceIdentifier)
                                }
                                recordState(
                                    device,
                                    companionState,
                                )
                            }
                        }

                        override fun onApplicationNotInstalled(applicationId: String) {
                            mainHandler.post {
                                if (completion.isCompleted || states.containsKey(device.deviceIdentifier)) {
                                    return@post
                                }
                                apps.remove(device.deviceIdentifier)
                                recordState(
                                    device,
                                    if (GarminBridgeMapping.appIdsMatch(appId, applicationId)) {
                                        GarminBridgeMapping.companionStateForMode(session.mode, "NOT_INSTALLED")
                                    } else {
                                        GarminBridgeMapping.UNKNOWN_COMPANION_STATE
                                    },
                                )
                            }
                        }
                    },
                )
            } catch (_: Throwable) {
                mainHandler.post {
                    recordState(device, GarminBridgeMapping.UNKNOWN_COMPANION_STATE)
                }
            }
        }
    }

    private fun publishQuerySnapshot(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        generation: Int,
        devices: List<IQDevice>,
        apps: Map<Long, IQApp>,
        companionStates: Map<Long, String>,
        result: MethodChannel.Result,
    ) {
        if (!isCurrentSdk(connectIq, session) || !deviceQueries.isCurrent(generation)) {
            completeSupersededQuery(result)
            return
        }
        val currentApps = if (session.mode == GarminConnectionMode.TETHERED) {
            apps.filterKeys { id ->
                devices.firstOrNull { it.deviceIdentifier == id }?.let {
                    reconcileTetheredConnection(connectIq, session, it)
                } == true
            }
        } else apps
        val snapshot = GarminTransportSnapshot(
            generation = generation,
            devices = devices.associateBy { it.deviceIdentifier },
            apps = currentApps.toMap(),
            companionStates = companionStates.toMap(),
        )
        if (deviceQueries.publish(generation, snapshot) ==
            GarminDeviceQueryPublication.SUPERSEDED
        ) {
            completeSupersededQuery(result)
            return
        }
        reconcileEventRegistrations(connectIq, session, snapshot)
        val payload = devices.map { device ->
            mapDevice(
                connectIq,
                session,
                device,
                companionStates[device.deviceIdentifier]
                    ?: GarminBridgeMapping.UNKNOWN_COMPANION_STATE,
            )
        }
        transportOwner.recordSdkOutcome(session, null)
        result.success(payload)
    }

    private fun completeSupersededQuery(result: MethodChannel.Result) {
        result.error(
            "querySuperseded",
            "Garmin device readiness query was superseded.",
            null,
        )
    }

    private fun mapDevice(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
        companionInstallState: String,
        statusOverride: String? = null,
    ): Map<String, Any?> {
        val status = statusOverride ?: when (session.mode) {
            GarminConnectionMode.TETHERED -> if (tetheredConnection.connected) "CONNECTED" else "NOT_CONNECTED"
            GarminConnectionMode.WIRELESS -> try {
                connectIq.getDeviceStatus(device).toString()
            } catch (_: Throwable) {
                device.status?.toString()
            }
        }
        val family = try {
            connectIq.getDevicePartNumber(device)
        } catch (_: Throwable) {
            null
        }
        val app = deviceQueries.snapshot.apps[device.deviceIdentifier]
        val appRegistration = app?.let {
            registeredAppEvents[AppEventKey(device.deviceIdentifier, it.applicationId)]
        }
        val endpointReady = if (session.mode == GarminConnectionMode.TETHERED) {
            GarminBridgeMapping.tetheredEndpointReady(
                nativeStatus = status,
                hasAppHandle = app != null,
                hasAcknowledgementRegistration = appRegistration != null,
            )
        } else {
            app != null && appRegistration != null && GarminBridgeMapping.mapReachability(status) == "reachable"
        }

        return GarminBridgeMapping.devicePayload(
            id = device.deviceIdentifier.toString(),
            name = device.friendlyName,
            modelName = null,
            family = family,
            unitId = device.deviceIdentifier.toString(),
            nativeStatus = status,
            companionInstallState = companionInstallState,
        ) + mapOf(
            "transportMode" to session.mode.wireValue,
            "sessionGeneration" to session.generation,
            "transportEndpointReady" to endpointReady,
        )
    }

    private fun isDeviceConnected(connectIq: ConnectIQ, device: IQDevice): Boolean =
        try {
            connectIq.getDeviceStatus(device) == IQDevice.IQDeviceStatus.CONNECTED
        } catch (_: Throwable) {
            false
        }

    private fun reconcileEventRegistrations(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        snapshot: GarminTransportSnapshot,
    ) {
        val desiredApps = snapshot.apps.map { (id, app) -> AppEventKey(id, app.applicationId) }.toSet()
        val removedAppKeys = registeredAppEvents.keys - desiredApps
        removedAppKeys.forEach { key ->
            val registration = registeredAppEvents.remove(key) ?: return@forEach
            registration.active = false
            unregisterAppEvents(connectIq, registration)
        }
        val removedDeviceIds = registeredDeviceEvents.keys - snapshot.devices.keys
        removedDeviceIds.forEach { id ->
            val registration = registeredDeviceEvents.remove(id) ?: return@forEach
            try {
                connectIq.unregisterForDeviceEvents(registration.device)
            } catch (_: Throwable) {
                // Generation checks keep any already-queued callback harmless.
            }
        }
        snapshot.devices.values.forEach { device ->
            if (!registeredDeviceEvents.containsKey(device.deviceIdentifier)) {
                registerForDeviceEvents(connectIq, session, device)
            }
        }
        snapshot.apps.forEach { (deviceId, app) ->
            if (!registeredAppEvents.containsKey(AppEventKey(deviceId, app.applicationId))) {
                snapshot.devices[deviceId]?.let { device ->
                    registerForAppEvents(connectIq, session, device, app)
                }
            }
        }
    }

    private fun clearEventRegistrations() {
        registeredDeviceEvents.clear()
        registeredAppEvents.values.forEach { it.active = false }
        registeredAppEvents.clear()
    }

    private fun unregisterAppEvents(connectIq: ConnectIQ, registration: RegisteredAppEvent) {
        try {
            connectIq.unregisterForApplicationEvents(registration.device, registration.eventApp)
        } catch (_: Throwable) {
            // Generation checks keep any already-queued callback harmless.
        }
    }

    private fun registerForDeviceEvents(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
    ) {
        val registeredDeviceId = device.deviceIdentifier
        val generation = ++nextRegistrationGeneration
        try {
            connectIq.registerForDeviceEvents(
                device,
                object : ConnectIQ.IQDeviceEventListener {
                    override fun onDeviceStatusChanged(
                        device: IQDevice,
                        status: IQDevice.IQDeviceStatus,
                    ) {
                        val deliverStatus = statusUpdate@{
                            if (!isCurrentSdk(connectIq, session) || transportOwner.state.isTransitioning) {
                                return@statusUpdate
                            }
                            if (!garminDeviceCallbackIsCurrent(
                                    registrationGeneration = registeredDeviceEvents[registeredDeviceId]?.generation,
                                    callbackGeneration = generation,
                                    registeredDeviceId = registeredDeviceId,
                                    callbackDeviceId = device.deviceIdentifier,
                                )
                            ) {
                                return@statusUpdate
                            }
                            val currentDevice = deviceQueries.snapshot.devices[registeredDeviceId]
                                ?: return@statusUpdate
                            if (session.mode == GarminConnectionMode.TETHERED) {
                                reconcileTetheredDeviceStatus(connectIq, session, currentDevice, status)
                            } else {
                                emitDeviceUpdate(connectIq, session, currentDevice, status.toString())
                            }
                        }
                        if (session.mode == GarminConnectionMode.TETHERED && Looper.myLooper() == mainHandler.looper) {
                            deliverStatus()
                        } else {
                            mainHandler.post(deliverStatus)
                        }
                    }
                },
            )
            registeredDeviceEvents[device.deviceIdentifier] = RegisteredDeviceEvent(
                device = device,
                generation = generation,
            )
        } catch (_: Throwable) {
            // Discovery still succeeds if live status events are unavailable.
        }
    }

    private fun registerForAppEvents(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
        app: IQApp,
    ) {
        val key = AppEventKey(device.deviceIdentifier, app.applicationId)
        val generation = ++nextRegistrationGeneration
        val eventApp = GarminBridgeMapping.acknowledgementRegistrationApp(session.mode, app)
        try {
            connectIq.registerForAppEvents(
                device,
                eventApp,
                object : ConnectIQ.IQApplicationEventListener {
                    override fun onMessageReceived(
                        device: IQDevice,
                        app: IQApp,
                        messages: List<Any>?,
                        status: ConnectIQ.IQMessageStatus,
                    ) {
                        mainHandler.post {
                            if (!isCurrentSdk(connectIq, session)) return@post
                            val snapshot = deviceQueries.snapshot
                            if (snapshot.devices[key.deviceId] == null ||
                                snapshot.apps[key.deviceId]?.applicationId != key.appId
                            ) return@post
                            if (!garminAppCallbackIsCurrent(
                                    mode = session.mode,
                                    registrationGeneration = registeredAppEvents[key]?.generation,
                                    callbackGeneration = generation,
                                    registeredDeviceId = key.deviceId,
                                    callbackDeviceId = device.deviceIdentifier,
                                    configuredAppId = key.appId,
                                    callbackAppId = app.applicationId,
                                )
                            ) {
                                return@post
                            }
                            if (status == ConnectIQ.IQMessageStatus.SUCCESS && messages != null) {
                                GarminTransportMapping.deliverRawMessageMaps(messages, ::emitAcknowledgement)
                            }
                        }
                    }
                },
            )
            registeredAppEvents[key] = RegisteredAppEvent(
                device = device,
                eventApp = eventApp,
                generation = generation,
            )
        } catch (error: Throwable) {
            Log.w(TAG, "Garmin acknowledgement registration failed.", error)
        }
    }

    private fun reconcileTetheredDeviceStatus(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
        status: IQDevice.IQDeviceStatus,
    ) {
        val wasConnected = tetheredConnection.connected
        val connected = reconcileTetheredConnection(
            connectIq, session, device,
            callbackConnected = status == IQDevice.IQDeviceStatus.CONNECTED,
        )
        if (connected && (!wasConnected || deviceQueries.snapshot.apps[device.deviceIdentifier] == null)) {
            // A new ADB connection makes getApplicationInfo usable again.
            // Keep the device listener registered while refreshing the app
            // endpoint and acknowledgement registration together.
            queryDevices(
                connectIq,
                session,
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        if (!isCurrentSdk(connectIq, session) || transportOwner.state.isTransitioning) return
                        (result as? List<*>)?.forEach { payload ->
                            deviceEventSinks.values.toList().forEach { it.success(payload) }
                        }
                    }

                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = Unit

                    override fun notImplemented() = Unit
                },
            )
        }
    }

    private fun reconcileTetheredConnection(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
        callbackConnected: Boolean? = null,
    ): Boolean {
        val wasConnected = tetheredConnection.connected
        val connected = tetheredConnection.observe(isDeviceConnected(connectIq, device), callbackConnected)
        val snapshot = deviceQueries.snapshot
        if (!connected && (wasConnected || device.deviceIdentifier in snapshot.apps)) {
            val updated = snapshot.copy(
                apps = snapshot.apps - device.deviceIdentifier,
                companionStates = snapshot.companionStates +
                    (device.deviceIdentifier to GarminBridgeMapping.UNKNOWN_COMPANION_STATE),
            )
            deviceQueries.invalidate(updated)
            reconcileEventRegistrations(connectIq, session, updated)
            emitDeviceUpdate(connectIq, session, device, "NOT_CONNECTED")
        }
        return connected
    }

    private fun emitDeviceUpdate(
        connectIq: ConnectIQ,
        session: GarminTransportSession,
        device: IQDevice,
        status: String,
    ) {
        val snapshot = deviceQueries.snapshot
        val companionInstallState = snapshot.companionStates[device.deviceIdentifier]
            ?: GarminBridgeMapping.UNKNOWN_COMPANION_STATE
        deviceQueries.updateSnapshot { current ->
            current.copy(
                devices = current.devices + (device.deviceIdentifier to device),
            )
        }
        val payload = mapDevice(
            connectIq,
            session,
            device,
            companionInstallState,
            statusOverride = status,
        )
        deviceEventSinks.values.toList().forEach { it.success(payload) }
    }

    private fun emitAcknowledgement(message: Map<*, *>) {
        acknowledgementEventSinks.values.toList().forEach { it.success(message) }
    }

    private fun connectIqAppId(): String? {
        val metadata = context.packageManager.getApplicationInfo(
            context.packageName,
            PackageManager.GET_META_DATA,
        ).metaData
        val value = metadata?.getString(CONNECT_IQ_APP_ID_META_DATA)?.trim().orEmpty()
        return value.takeUnless { it.isEmpty() }
    }

    private fun isPackageInstalled(packageName: String): Boolean {
        return try {
            context.packageManager.getPackageInfo(packageName, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    private data class AppEventKey(val deviceId: Long, val appId: String)

    private data class RegisteredDeviceEvent(
        val device: IQDevice,
        val generation: Long,
    )

    private class RegisteredAppEvent(
        val device: IQDevice,
        val eventApp: IQApp,
        val generation: Long,
    ) {
        @Volatile
        var active = true
    }

    private data class PendingDeviceRequest(
        val result: MethodChannel.Result,
        val request: GarminDeviceRequest,
    )

    private data class GarminTransportSnapshot(
        val generation: Int = 0,
        val devices: Map<Long, IQDevice> = emptyMap(),
        val apps: Map<Long, IQApp> = emptyMap(),
        val companionStates: Map<Long, String> = emptyMap(),
    )

    companion object {
        @Volatile
        private var instance: GarminDeviceBridge? = null

        fun getInstance(context: Context): GarminDeviceBridge {
            return instance ?: synchronized(this) {
                instance ?: GarminDeviceBridge(context.applicationContext).also { instance = it }
            }
        }

        const val GARMIN_CONNECT_PACKAGE = "com.garmin.android.apps.connectmobile"
        const val GARMIN_CONNECT_IQ_PACKAGE = "com.garmin.connectiq"
        const val TAG = "WristLinkGarminBridge"
        const val CONNECT_IQ_APP_ID_META_DATA = "com.wristlink.CONNECT_IQ_APP_ID"
        const val COMPANION_STATUS_TIMEOUT_MS = 3000L
        const val SDK_INIT_TIMEOUT_MS = 10000L
        const val SEND_TIMEOUT_MS = 30000L
    }
}
