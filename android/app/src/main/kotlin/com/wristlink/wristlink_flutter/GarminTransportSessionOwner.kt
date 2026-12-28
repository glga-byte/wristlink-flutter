package com.wristlink.wristlink_flutter

internal data class GarminTransportSession(
    val mode: GarminConnectionMode,
    val generation: Long,
) {
    companion object {
        fun from(arguments: Map<*, *>): GarminTransportSession? {
            val mode = GarminConnectionMode.fromWireValue(arguments["transportMode"]) ?: return null
            val generation = arguments["sessionGeneration"].asWireInteger() ?: return null
            if (generation < 0) return null
            return GarminTransportSession(mode, generation)
        }
    }
}

internal fun Any?.asWireInteger(): Long? = when (this) {
    is Int -> toLong()
    is Long -> this
    else -> null
}

internal data class GarminTransportState(
    val session: GarminTransportSession,
    val isTransitioning: Boolean = false,
    val error: GarminTransportError? = null,
) {
    fun payload(): Map<String, Any?> = mapOf(
        "transportMode" to session.mode.wireValue,
        "sessionGeneration" to session.generation,
        "isTransitioning" to isTransitioning,
        "error" to error?.let { mapOf("code" to it.code, "message" to it.message) },
    )
}

internal data class GarminTransportReplacement(
    val retired: GarminTransportSession,
    val selected: GarminTransportSession,
)

/** An admission deadline also read by the tethered socket worker. */
internal class GarminSendAdmission(deadline: Long, private val clock: () -> Long) {
    @Volatile
    private var deadline: Long? = deadline

    fun isValid(): Boolean = deadline?.let { clock() < it } == true

    fun renew(deadline: Long) {
        this.deadline = deadline
    }

    fun revoke() {
        deadline = null
    }
}

/** Process-wide session and admission state, called only on the main thread. */
internal class GarminTransportSessionOwner<Engine : Any>(
    private val preference: GarminTransportModePreference,
    private val clock: () -> Long,
    private val scheduleExpiry: (Long, () -> Unit) -> GarminSendTimeout,
    private val sdkReady: () -> Boolean,
    private val publishState: (GarminTransportState) -> Unit,
    private val closeReadiness: () -> Unit,
    private val replaceSdk: (
        GarminTransportReplacement,
        (GarminTransportError?) -> Unit,
    ) -> Unit,
) {
    var state = GarminTransportState(GarminTransportSession(GarminConnectionMode.WIRELESS, 0))
        private set
    private var loaded = false
    private var nextToken = 0L
    private val admissions = mutableMapOf<String, Admission<Engine>>()
    private var transition: Transition<Engine>? = null

    fun load(): GarminTransportState {
        if (!loaded) {
            try {
                val mode = preference.load()
                loaded = true
                updateState(state.copy(session = state.session.copy(mode = mode), error = null))
            } catch (failure: GarminTransportModeException) {
                updateState(state.copy(error = failure.error))
                throw failure
            }
        }
        return state
    }

    fun isCurrent(session: GarminTransportSession): Boolean = loaded && state.session == session

    fun changeMode(
        engine: Engine,
        mode: GarminConnectionMode,
        complete: (GarminTransportState) -> Unit,
    ) {
        preference.requireSupported()
        load()
        requireNoTransition()
        if (state.session.mode == mode) {
            complete(state)
            return
        }
        beginTransition(engine, mode, persistMode = true, complete = complete)
    }

    fun recoverSdk(engine: Engine, complete: (GarminTransportState) -> Unit) {
        load()
        requireNoTransition()
        beginTransition(engine, state.session.mode, persistMode = false, complete = complete)
    }

    fun recordSdkOutcome(session: GarminTransportSession, error: GarminTransportError?) {
        if (isCurrent(session) && transition == null) {
            updateState(state.copy(error = error))
        }
    }

    fun acquire(
        engine: Engine,
        session: GarminTransportSession,
        deviceId: String,
        messageId: String,
        deadline: Long,
    ): String? {
        load()
        expireDueAdmissions()
        if (transition != null || !isCurrent(session) || !sdkReady() || deadline <= clock()) {
            return null
        }
        val token = (++nextToken).toString()
        val admission = Admission(engine, session, deviceId, messageId, deadline, GarminSendAdmission(deadline, clock))
        admissions[token] = admission
        schedule(token, admission)
        return token
    }

    fun updateDeadline(engine: Engine, session: GarminTransportSession, token: String, deadline: Long): Boolean {
        expireDueAdmissions()
        val admission = matchingAdmission(engine, session, token) ?: return false
        if (deadline <= clock()) return false
        admission.deadline = deadline
        admission.sendAdmission.renew(deadline)
        schedule(token, admission)
        return true
    }

    fun release(engine: Engine, session: GarminTransportSession, token: String): Boolean {
        expireDueAdmissions()
        val admission = matchingAdmission(engine, session, token) ?: return false
        removeAdmission(token)
        advanceTransition()
        return true
    }

    fun ownsAdmission(
        engine: Engine,
        session: GarminTransportSession,
        token: String,
        deviceId: String,
        messageId: String,
    ): Boolean {
        expireDueAdmissions()
        val admission = matchingAdmission(engine, session, token) ?: return false
        return isCurrent(session) && admission.deviceId == deviceId && admission.messageId == messageId
    }

    fun beginSend(
        engine: Engine,
        session: GarminTransportSession,
        token: String,
        deviceId: String,
        messageId: String,
    ): GarminSendAdmission? {
        if (!ownsAdmission(engine, session, token, deviceId, messageId)) return null
        val admission = admissions.getValue(token)
        if (admission.sendStarted) return null
        admission.sendStarted = true
        return admission.sendAdmission
    }

    fun detach(engine: Engine) {
        // Detached senders can have durable sending rows. Retain their leases
        // until the original recovery deadline, with no ability to send/update.
        admissions.values.filter { it.engine === engine }.forEach {
            it.detached = true
            it.sendAdmission.revoke()
        }
        if (transition?.engine === engine) transition?.complete = null
        expireDueAdmissions()
    }

    private fun beginTransition(
        engine: Engine,
        mode: GarminConnectionMode,
        persistMode: Boolean,
        complete: (GarminTransportState) -> Unit,
    ) {
        transition = Transition(engine, mode, persistMode, complete)
        closeReadiness()
        updateState(state.copy(isTransitioning = true, error = null))
        expireDueAdmissions()
        advanceTransition()
    }

    private fun advanceTransition() {
        val pending = transition ?: return
        if (pending.replacing || admissions.isNotEmpty()) return
        pending.replacing = true
        try {
            if (pending.persistMode) preference.persist(pending.mode)
        } catch (failure: GarminTransportModeException) {
            finishTransition(pending, failure.error)
            return
        }
        val retired = state.session
        val selected = GarminTransportSession(pending.mode, retired.generation + 1)
        updateState(state.copy(session = selected))
        try {
            replaceSdk(GarminTransportReplacement(retired, selected)) { error ->
                if (isCurrent(selected)) finishTransition(pending, error)
            }
        } catch (_: RuntimeException) {
            finishTransition(pending, GarminTransportError("sdkUnavailable", "Garmin transport replacement failed."))
        }
    }

    private fun finishTransition(pending: Transition<Engine>, error: GarminTransportError?) {
        if (transition !== pending) return
        transition = null
        updateState(state.copy(isTransitioning = false, error = error))
        pending.complete?.invoke(state)
    }

    private fun requireNoTransition() {
        if (transition != null) {
            throw GarminTransportModeException(
                GarminTransportError("transitionInProgress", "Garmin connection mode is changing."),
            )
        }
    }

    private fun matchingAdmission(engine: Engine, session: GarminTransportSession, token: String): Admission<Engine>? =
        admissions[token]?.takeIf {
            it.engine === engine && !it.detached && it.session == session
        }

    private fun schedule(token: String, admission: Admission<Engine>) {
        admission.expiry?.cancel()
        val scheduledDeadline = admission.deadline
        admission.expiry = scheduleExpiry((scheduledDeadline - clock()).coerceAtLeast(0)) {
            val current = admissions[token]
            if (current !== admission || current.deadline != scheduledDeadline) return@scheduleExpiry
            if (clock() < scheduledDeadline) {
                schedule(token, admission)
                return@scheduleExpiry
            }
            expireDueAdmissions()
        }
    }

    private fun expireDueAdmissions() {
        val now = clock()
        val expiredTokens = admissions.filterValues { it.deadline <= now }.keys
        expiredTokens.forEach(::removeAdmission)
        advanceTransition()
    }

    private fun removeAdmission(token: String) {
        val admission = admissions.remove(token) ?: return
        admission.sendAdmission.revoke()
        admission.expiry?.cancel()
    }

    private fun updateState(newState: GarminTransportState) {
        if (state == newState) return
        state = newState
        publishState(newState)
    }

    private class Admission<Engine>(
        val engine: Engine,
        val session: GarminTransportSession,
        val deviceId: String,
        val messageId: String,
        var deadline: Long,
        val sendAdmission: GarminSendAdmission,
        var detached: Boolean = false,
        var sendStarted: Boolean = false,
        var expiry: GarminSendTimeout? = null,
    )

    private class Transition<Engine>(
        val engine: Engine,
        val mode: GarminConnectionMode,
        val persistMode: Boolean,
        var complete: ((GarminTransportState) -> Unit)?,
        var replacing: Boolean = false,
    )
}
