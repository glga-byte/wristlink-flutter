package com.wristlink.wristlink_flutter

import java.util.concurrent.Executor

/** Owns the serial ADB writes for both Flutter engines. Its queue and completions live on main. */
internal class GarminTetheredSendWorker(
    private val worker: Executor,
    private val postToMain: (() -> Unit) -> Unit,
    private val scheduleTimeout: (Long, () -> Unit) -> GarminSendTimeout,
    private val clock: () -> Long,
    private val timeoutMillis: Long,
) {
    private val queued = ArrayDeque<Write>()
    private var active: Write? = null

    val hasActiveWrite: Boolean
        get() = active != null

    fun submit(
        admission: GarminSendAdmission,
        endpointIsCurrent: () -> Boolean,
        endpointCanWrite: () -> Boolean = { true },
        send: ((GarminTransportError?) -> Unit) -> Unit,
        completion: (GarminTransportError?) -> Unit,
    ) {
        val write = Write(admission, clock() + timeoutMillis, endpointIsCurrent, endpointCanWrite, send, completion)
        write.timeout = scheduleTimeout(timeoutMillis) {
            queued.remove(write)
            finish(
                write,
                if (write.cancelBeforeStart()) timedOut() else GarminTransportError.uncertainSend(),
            )
        }
        queued.addLast(write)
        dispatchNext()
    }

    fun cancelUnstarted() {
        val cancelled = queued.toList()
        queued.clear()
        cancelled.forEach { write ->
            write.cancelBeforeStart()
            finish(write, unavailable())
        }
        active?.let { write ->
            if (write.cancelBeforeStart()) finish(write, unavailable())
        }
    }

    private fun dispatchNext() {
        while (active == null) {
            val write = queued.removeFirstOrNull() ?: return
            val error = startError(write) ?: if (write.endpointIsCurrent()) null else endpointUnavailable()
            if (error != null) {
                finish(write, error)
                continue
            }
            active = write
            worker.execute { runWrite(write) }
        }
    }

    private fun runWrite(write: Write) {
        try {
            val error = write.start {
                startError(write) ?: if (write.endpointCanWrite()) null else endpointUnavailable()
            }
            if (error == null) {
                write.send { error ->
                    postToMain {
                        finish(write, if (clock() >= write.deadline) GarminTransportError.uncertainSend() else error)
                    }
                }
            } else {
                postToMain { finish(write, error) }
            }
        } finally {
            postToMain {
                active = null
                dispatchNext()
            }
        }
    }

    private fun startError(write: Write): GarminTransportError? = when {
        clock() >= write.deadline -> timedOut()
        !write.admission.isValid() -> unavailable()
        else -> null
    }

    private fun finish(write: Write, error: GarminTransportError?) {
        write.completed.run {
            write.timeout.cancel()
            write.completion(error)
        }
    }

    private class Write(
        val admission: GarminSendAdmission,
        val deadline: Long,
        val endpointIsCurrent: () -> Boolean,
        val endpointCanWrite: () -> Boolean,
        val send: ((GarminTransportError?) -> Unit) -> Unit,
        val completion: (GarminTransportError?) -> Unit,
    ) {
        val completed = BridgeCompletion()
        lateinit var timeout: GarminSendTimeout
        private var started = false
        private var cancelled = false

        @Synchronized
        fun start(check: () -> GarminTransportError?): GarminTransportError? {
            if (cancelled) return unavailable()
            val error = check()
            if (error != null) return error
            started = true
            return null
        }

        @Synchronized
        fun cancelBeforeStart(): Boolean {
            if (started) return false
            cancelled = true
            return true
        }
    }

    private companion object {
        fun timedOut() = GarminTransportError("transportTimeout", "The Garmin simulator write timed out before it started.")
        fun unavailable() = GarminTransportError("sdkUnavailable", "Garmin simulator delivery admission is no longer available.")
        fun endpointUnavailable() = GarminTransportError(
            "deviceUnavailable", "The Garmin simulator app endpoint changed before sending.",
        )
    }
}
