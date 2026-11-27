package fr.celya.celyavox

import androidx.annotation.Keep
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

class PjsipEngine private constructor() {

    interface Callback {
        fun onEvent(type: String, message: String)
    }

    companion object {
        private const val TAG = "PjsipEngine"
        val instance: PjsipEngine by lazy { PjsipEngine() }

        @Volatile
        private var libraryLoaded = false

        init {
            try {
                System.loadLibrary("voip_engine")
                libraryLoaded = true
            } catch (t: Throwable) {
                // On emulators/ABIs without the native lib, avoid crashing; callers will see init=false.
                Log.e(TAG, "Failed to load native library", t)
                libraryLoaded = false
            }
        }

        @Volatile
        private var callback: Callback? = null

        /** Si un push a réveillé l'app mais qu'aucun appel n'est en cours après ce délai,
         *  on se désenregistre (INVITE jamais reçu, appel annulé...). */
        private const val PUSH_IDLE_TIMEOUT_MS = 45_000L

        @Keep
        @JvmStatic
        fun handleNativeEvent(type: String, message: String) {
            Log.d(TAG, "Native event: $type | $message")
            when (type) {
                // Tenu à jour ici aussi, pour le cas où l'app est réveillée par un push sans
                // moteur Flutter (callback null).
                "registration" -> instance.registered.set(message.startsWith("200"))
                "call_ended" -> instance.unregisterAsapAfterCall()
            }
            callback?.onEvent(type, message)
        }
    }

    private val initialized = AtomicBoolean(false)
    private val registered = AtomicBoolean(false)

    /** true tant qu'un REGISTER a été demandé et pas encore annulé par un unregister. */
    private val registrationWanted = AtomicBoolean(false)

    /** Un unregister a été demandé (app en arrière-plan / veille / réveil par push)
     *  mais reporté car un appel était en cours. */
    private val unregisterPending = AtomicBoolean(false)

    /** MainActivity visible (mis à jour dans onResume / onPause). */
    @Volatile
    var appInForeground: Boolean = false

    private val mainHandler = Handler(Looper.getMainLooper())
    private val idleUnregisterCheck = Runnable { runIdleUnregisterCheck() }

    fun setCallback(cb: Callback?) {
        callback = cb
    }

    fun hasCallback(): Boolean = callback != null

    fun isRegistered(): Boolean = registered.get()

    fun setRegistered(value: Boolean) {
        registered.set(value)
    }

    @Synchronized
    fun init(): Boolean {
        if (!libraryLoaded) {
            Log.e(TAG, "Skipping init: native lib not loaded (check ABI / jniLibs)")
            return false
        }
        if (initialized.get()) return true
        val ok = try {
            nativeInit()
        } catch (t: Throwable) {
            Log.e(TAG, "nativeInit failed", t)
            false
        }
        initialized.set(ok)
        return ok
    }

    @Synchronized
    fun register(username: String, password: String, domain: String, proxy: String = ""): Boolean {
        if (!initialized.get()) init()
        // Un register explicite (retour au premier plan) annule tout unregister en attente.
        unregisterPending.set(false)
        mainHandler.removeCallbacks(idleUnregisterCheck)
        registrationWanted.set(true)
        return nativeRegister(username, password, domain, proxy)
    }

    /**
     * Enregistrement déclenché par un push alors que l'app est en arrière-plan :
     * l'unregister sera envoyé automatiquement dès que plus aucun appel n'est en cours.
     */
    @Synchronized
    fun registerForIncomingPush(username: String, password: String, domain: String, proxy: String = ""): Boolean {
        val ok = register(username, password, domain, proxy)
        if (ok && !appInForeground) {
            Log.i(TAG, "Push registration in background: unregister scheduled once idle")
            unregisterPending.set(true)
            scheduleIdleUnregisterCheck(PUSH_IDLE_TIMEOUT_MS)
        }
        return ok
    }

    /**
     * Demande d'unregister (app réduite, veille, destruction...).
     * Reportée si un appel est en cours : envoyée à la fin de l'appel.
     */
    @Synchronized
    fun unregister() {
        val ready = initialized.get()
        Log.i(TAG, "unregister requested initialized=$ready")
        if (!ready) {
            Log.w(TAG, "unregister ignored: engine not initialized")
            return
        }
        val activeCalls = activeCallCount()
        if (activeCalls > 0) {
            Log.i(TAG, "unregister deferred: $activeCalls call(s) in progress")
            unregisterPending.set(true)
            return
        }
        unregisterPending.set(false)
        mainHandler.removeCallbacks(idleUnregisterCheck)
        if (!registrationWanted.getAndSet(false)) {
            Log.d(TAG, "unregister skipped: already unregistered")
            return
        }
        nativeUnregister()
        Log.i(TAG, "unregister native call dispatched")
    }

    fun activeCallCount(): Int {
        if (!initialized.get()) return 0
        return try {
            nativeGetActiveCallCount()
        } catch (t: Throwable) {
            Log.w(TAG, "nativeGetActiveCallCount failed", t)
            0
        }
    }

    /**
     * Fin d'appel : l'app n'est pas relancée, donc si elle est en veille on se
     * désenregistre tout de suite (si un unregister était en attente : push, ou app mise
     * en arrière-plan pendant l'appel). call_ended est émis pendant
     * on_call_state(DISCONNECTED), avant que PJSIP libère l'appel : on vérifie toutes
     * les 50 ms (max ~1 s) que le compteur d'appels est retombé à 0.
     */
    fun unregisterAsapAfterCall() {
        mainHandler.removeCallbacks(idleUnregisterCheck)
        mainHandler.post(object : Runnable {
            var attemptsLeft = 20
            override fun run() {
                if (activeCallCount() > 0 && attemptsLeft-- > 0) {
                    mainHandler.postDelayed(this, 50L)
                    return
                }
                runIdleUnregisterCheck()
            }
        })
    }

    private fun scheduleIdleUnregisterCheck(delayMs: Long) {
        mainHandler.removeCallbacks(idleUnregisterCheck)
        mainHandler.postDelayed(idleUnregisterCheck, delayMs)
    }

    @Synchronized
    private fun runIdleUnregisterCheck() {
        if (!unregisterPending.get()) return
        if (appInForeground) {
            Log.i(TAG, "Pending unregister cancelled: app back in foreground")
            unregisterPending.set(false)
            return
        }
        if (activeCallCount() > 0) {
            // Sera re-vérifié au prochain événement call_ended.
            Log.i(TAG, "Pending unregister still deferred: call in progress")
            return
        }
        Log.i(TAG, "Sending pending unregister (app in background, no call in progress)")
        unregister()
    }

    @Synchronized
    fun makeCall(number: String): Int {
        if (!initialized.get()) init()
        return nativeMakeCall(number)
    }

    @Synchronized
    fun refreshAudio(): Boolean {
        if (!initialized.get()) init()
        return nativeRefreshAudio()
    }

    @Synchronized
    fun acceptCall(callId: String): Boolean {
        val ready = initialized.get()
        Log.i(TAG, "acceptCall requested callId=$callId initialized=$ready")
        if (!ready) {
            Log.w(TAG, "acceptCall ignored: engine not initialized")
            return false
        }
        val ok = try {
            nativeAcceptCall(callId)
        } catch (t: Throwable) {
            Log.e(TAG, "nativeAcceptCall failed for callId=$callId", t)
            false
        }
        Log.i(TAG, "acceptCall result callId=$callId ok=$ok")
        return ok
    }

    /** Appels raccrochés/rejetés par l'utilisateur (≠ annulés par l'appelant). */
    private val localHangups = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    /** true si l'utilisateur a lui-même raccroché/rejeté cet appel (et oublie l'info). */
    fun consumeLocalHangup(callId: String): Boolean = localHangups.remove(callId.trim())

    @Synchronized
    fun hangupCall(callId: String): Boolean {
        val ready = initialized.get()
        if (!ready) {
            Log.w(TAG, "hangupCall ignored: engine not initialized")
            return false
        }
        val normalized = callId.trim()
        if (normalized.isEmpty() || normalized.toIntOrNull() == null) {
            Log.w(TAG, "hangupCall ignored: invalid callId=$callId")
            return false
        }
        localHangups.add(normalized)
        return try {
            nativeHangupCall(normalized)
        } catch (t: Throwable) {
            Log.e(TAG, "nativeHangupCall failed for callId=$callId", t)
            false
        }
    }

    @Synchronized
    fun sendDtmf(callId: String, digits: String): Boolean {
        if (!initialized.get()) return false
        return nativeSendDtmf(callId, digits)
    }

    @Synchronized
    fun getCallerInfo(callId: String): String? {
        if (!initialized.get()) {
            Log.w(TAG, "getCallerInfo ignored: engine not initialized")
            return null
        }
        return try {
            val info = nativeGetCallerInfo(callId)
            if (info.isNullOrBlank()) null else info
        } catch (t: Throwable) {
            Log.w(TAG, "getCallerInfo failed for callId=$callId", t)
            null
        }
    }

    /** En-tête SIP Call-ID de l'appel (≠ callId, qui est le numéro d'appel PJSIP 0..3). */
    @Synchronized
    fun getSipCallId(callId: String): String? {
        if (!initialized.get()) return null
        return try {
            nativeGetSipCallId(callId)?.takeIf { it.isNotBlank() }
        } catch (t: Throwable) {
            Log.w(TAG, "getSipCallId failed for callId=$callId", t)
            null
        }
    }

    /** Valeur de l'en-tête X-Push-Call-Id de l'INVITE (identique au "callId" du push), ou null. */
    fun getPushCallId(callId: String): String? {
        if (!initialized.get()) return null
        return try {
            nativeGetPushCallId(callId)?.takeIf { it.isNotBlank() }
        } catch (t: Throwable) {
            Log.w(TAG, "getPushCallId failed for callId=$callId", t)
            null
        }
    }

    @Synchronized
    fun subscribePresence(contact: String, prefix: String = ""): Boolean {
        Log.i(TAG, ">>> PjsipEngine.subscribePresence: contact=$contact, prefix=$prefix, initialized=${initialized.get()}")
        if (!initialized.get()) init()
        val result = nativeSubscribePresence(contact, prefix)
        Log.i(TAG, ">>> PjsipEngine.subscribePresence result: $result")
        return result
    }

    @Synchronized
    fun unsubscribePresence(contact: String): Boolean {
        if (!initialized.get()) {
            Log.w(TAG, ">>> PjsipEngine.unsubscribePresence: engine not initialized")
            return false
        }
        Log.i(TAG, ">>> PjsipEngine.unsubscribePresence: contact=$contact")
        val result = nativeUnsubscribePresence(contact)
        Log.i(TAG, ">>> PjsipEngine.unsubscribePresence result: $result")
        return result
    }

    @Synchronized
    fun getPresenceStatus(contact: String): String {
        Log.i(TAG, ">>> PjsipEngine.getPresenceStatus: contact=$contact, initialized=${initialized.get()}")
        if (!initialized.get()) {
            Log.w(TAG, ">>> PjsipEngine.getPresenceStatus: engine not initialized")
            return "offline"
        }
        return nativeGetPresenceStatus(contact)
    }

    private external fun nativeInit(): Boolean
    private external fun nativeRegister(username: String, password: String, domain: String, proxy: String): Boolean
    private external fun nativeUnregister()
    private external fun nativeGetActiveCallCount(): Int
    private external fun nativeMakeCall(number: String): Int
    private external fun nativeAcceptCall(callId: String): Boolean
    private external fun nativeHangupCall(callId: String): Boolean
    private external fun nativeRefreshAudio(): Boolean
    private external fun nativeSendDtmf(callId: String, digits: String): Boolean
    private external fun nativeGetCallerInfo(callId: String): String?
    private external fun nativeGetSipCallId(callId: String): String?
    private external fun nativeGetPushCallId(callId: String): String?
    private external fun nativeSubscribePresence(contact: String, prefix: String): Boolean
    private external fun nativeUnsubscribePresence(contact: String): Boolean
    private external fun nativeGetPresenceStatus(contact: String): String
}
