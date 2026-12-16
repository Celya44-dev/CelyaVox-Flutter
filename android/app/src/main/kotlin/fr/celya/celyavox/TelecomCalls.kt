package fr.celya.celyavox

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.util.Log
import androidx.core.telecom.CallAttributesCompat
import androidx.core.telecom.CallControlResult
import androidx.core.telecom.CallControlScope
import androidx.core.telecom.CallEndpointCompat
import androidx.core.telecom.CallsManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

/**
 * Appels déclarés à Android avec Jetpack Core-Telecom (CallsManager), entrants et sortants.
 *
 * C'est ce qui rend les appels visibles et pilotables hors de l'app : Android Auto, montres,
 * casques Bluetooth (Répondre / Refuser / Raccrocher / Micro). Android choisit aussi la
 * sortie audio (voiture, casque, écouteur, haut-parleur) : l'app ne la force plus.
 *
 * Si Android refuse l'appel, l'app retombe sur son fonctionnement sans Telecom (écran
 * d'appel CallActivity, routage audio par CallAudioRouter).
 *
 * Toutes les opérations sur l'état des appels se font sur le thread principal.
 */
object TelecomCalls {
    private const val TAG = "TelecomCalls"

    /** Appel décroché ailleurs (Android Auto, casque...) : l'écran d'appel se ferme. */
    const val ACTION_CALL_ANSWERED = "fr.celya.celyavox.ACTION_CALL_ANSWERED"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    @Volatile private var callsManager: CallsManager? = null
    @Volatile private var appContext: Context? = null

    private class Call(
        val callId: String,
        val incoming: Boolean,
        val display: String,
        val number: String,
    ) {
        @Volatile var control: CallControlScope? = null
        /** L'appel est actif côté Telecom (décroché / connecté). */
        @Volatile var active = false
        /** Décroché depuis l'app avant que Telecom ait fini d'ajouter l'appel. */
        @Volatile var answerRequested = false
        /** Appel SIP connecté. */
        @Volatile var connected = false
        @Volatile var ended = false
        @Volatile var endCause: Int = DisconnectCause.LOCAL
        @Volatile var endpoints: List<CallEndpointCompat> = emptyList()
    }

    private val calls = ConcurrentHashMap<String, Call>()

    // ---- Enregistrement ----

    /** Déclare l'app à Android comme appli d'appels VoIP. Sans effet si déjà fait. */
    fun init(context: Context) {
        if (appContext == null) appContext = context.applicationContext
        if (callsManager != null) return
        if (!canManageOwnCalls(context)) {
            Log.w(TAG, "MANAGE_OWN_CALLS not granted; Telecom integration disabled")
            return
        }
        try {
            val manager = CallsManager(context.applicationContext)
            manager.registerAppWithTelecom(CallsManager.CAPABILITY_BASELINE)
            callsManager = manager
            Log.i(TAG, "App registered with Telecom (Core-Telecom)")
        } catch (e: Exception) {
            Log.e(TAG, "registerAppWithTelecom failed; Telecom integration disabled", e)
        }
    }

    /** Les appels peuvent être déclarés à Android. */
    fun isAvailable(): Boolean = callsManager != null

    /** Cet appel est déclaré à Android (non terminé). */
    fun hasCall(callId: String?): Boolean =
        !callId.isNullOrBlank() && calls[callId]?.ended == false

    /** Android gère l'audio d'un appel en cours : l'app ne doit pas router l'audio elle-même. */
    fun managesAudio(): Boolean = calls.values.any { !it.ended }

    // ---- Appels entrants ----

    /**
     * Déclare un appel entrant (INVITE reçu). Retourne false si Telecom n'est pas utilisable :
     * l'appelant présente alors l'appel sans Telecom. Si Android refuse l'appel plus tard,
     * [onRefused] est appelé (thread principal) pour le présenter sans Telecom.
     */
    fun startIncoming(
        context: Context,
        callId: String,
        display: String,
        number: String,
        onRefused: () -> Unit,
    ): Boolean {
        init(context)
        val manager = callsManager ?: return false
        val ctx = context.applicationContext
        val call = Call(callId, incoming = true, display = display, number = number)
        calls[callId] = call
        // Une appli VoIP joue elle-même sa sonnerie.
        IncomingRinger.start(ctx, callId)
        launchCall(ctx, manager, call, CallAttributesCompat.DIRECTION_INCOMING, onRefused)
        return true
    }

    /** Décroché depuis l'app (écran d'appel, Flutter, notification), avant l'accept SIP. */
    fun answeredByApp(callId: String) {
        IncomingRinger.stop(callId)
        val call = calls[callId] ?: return
        call.answerRequested = true
        // Même cas depuis la notification ou l'écran d'appel : plus de notification "entrant".
        appContext?.let { ctx ->
            if (!call.ended) VoipForegroundService.showOngoing(ctx, call.callId, call.display, call.connected)
        }
        scope.launch { answerInTelecom(call) }
    }

    // ---- Appels sortants ----

    /** Déclare un appel sortant déjà lancé en SIP. [onRefused] : Android l'a refusé. */
    fun startOutgoing(context: Context, callId: String, number: String, onRefused: () -> Unit): Boolean {
        init(context)
        val manager = callsManager ?: return false
        val ctx = context.applicationContext
        val call = Call(callId, incoming = false, display = number, number = number)
        calls[callId] = call
        launchCall(ctx, manager, call, CallAttributesCompat.DIRECTION_OUTGOING, onRefused)
        return true
    }

    // ---- Évènements SIP ----

    /** Appel SIP connecté (200 OK) : l'appel devient actif côté Telecom. */
    fun callConnected(context: Context, callId: String) {
        IncomingRinger.stop(callId)
        val call = calls[callId] ?: return
        call.connected = true
        val ctx = context.applicationContext
        scope.launch {
            if (call.ended) return@launch
            if (call.incoming) answerInTelecom(call) else setActiveInTelecom(call)
            VoipForegroundService.showOngoing(ctx, call.callId, call.display, connected = true)
            // Décroché ailleurs (ex. Android Auto) : l'écran d'appel encore ouvert se ferme.
            ctx.sendBroadcast(Intent(ACTION_CALL_ANSWERED).setPackage(ctx.packageName))
        }
    }

    /**
     * Appel SIP terminé. [cause] : android.telecom.DisconnectCause (LOCAL, REMOTE,
     * REJECTED, MISSED...), affichée par Android (journal, Android Auto).
     */
    fun callEnded(context: Context, callId: String, cause: Int) {
        IncomingRinger.stop(callId)
        val call = calls[callId] ?: return
        val ctx = context.applicationContext
        scope.launch {
            if (call.ended) return@launch
            call.ended = true
            call.endCause = cause
            disconnectInTelecom(call)
            stopUiIfIdle(ctx)
        }
    }

    // ---- Audio ----

    /** Haut-parleur demandé depuis l'app. Retourne false si Android ne gère pas l'audio. */
    fun requestSpeaker(enabled: Boolean): Boolean {
        val call = activeCallWithControl() ?: return false
        val target = if (enabled) {
            call.endpoints.firstOrNull { it.type == CallEndpointCompat.TYPE_SPEAKER }
        } else {
            preferredPrivateEndpoint(call.endpoints)
        }
        return requestEndpoint(call, target)
    }

    /** Casque Bluetooth demandé (true) ou écouteur (false) depuis l'app. */
    fun requestBluetooth(enabled: Boolean): Boolean {
        val call = activeCallWithControl() ?: return false
        val target = if (enabled) {
            call.endpoints.firstOrNull { it.type == CallEndpointCompat.TYPE_BLUETOOTH }
        } else {
            call.endpoints.firstOrNull { it.type == CallEndpointCompat.TYPE_WIRED_HEADSET }
                ?: call.endpoints.firstOrNull { it.type == CallEndpointCompat.TYPE_EARPIECE }
        }
        return requestEndpoint(call, target)
    }

    // ---- Interne ----

    private fun launchCall(
        ctx: Context,
        manager: CallsManager,
        call: Call,
        direction: Int,
        onRefused: () -> Unit,
    ) {
        // Paramètres : nom affiché, adresse, sens, type d'appel, capacités.
        val attributes = CallAttributesCompat(
            call.display.ifBlank { call.number.ifBlank { "CelyaVox" } },
            addressOf(call.number),
            direction,
            CallAttributesCompat.CALL_TYPE_AUDIO_CALL,
            // Pas de mise en attente : PJSIP ne la gère pas dans l'app.
            0,
        )
        scope.launch {
            try {
                // addCall ne se termine qu'à la fin de l'appel.
                // Paramètres : attributs, onAnswer, onDisconnect, onSetActive, onSetInactive, bloc.
                manager.addCall(
                    attributes,
                    { _: Int -> onSystemAnswer(ctx, call) },
                    { cause: DisconnectCause -> onSystemDisconnect(ctx, call, cause) },
                    { Log.i(TAG, "onSetActive callId=${call.callId}") },
                    { Log.i(TAG, "onSetInactive callId=${call.callId}") },
                ) {
                    onCallAdded(ctx, call, this)
                }
                Log.i(TAG, "Telecom call session ended callId=${call.callId}")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "Telecom refused call callId=${call.callId}", e)
                if (call.control == null && !call.ended) {
                    // Jamais ajouté : l'app présente l'appel sans Telecom.
                    calls.remove(call.callId, call)
                    IncomingRinger.stop(call.callId)
                    onRefused()
                }
            } finally {
                calls.remove(call.callId, call)
                stopUiIfIdle(ctx)
            }
        }
    }

    /** Bloc de addCall : l'appel vient d'être ajouté par Android. */
    private fun onCallAdded(ctx: Context, call: Call, control: CallControlScope) {
        call.control = control
        Log.i(TAG, "Telecom call added callId=${call.callId} incoming=${call.incoming}")
        if (call.ended) {
            // Terminé (SIP) pendant l'ajout.
            control.launch { disconnectInTelecom(call) }
            return
        }
        // Notification d'appel (obligatoire dans les 5 s) et service de premier plan.
        if (call.incoming && !call.connected && !call.answerRequested) {
            VoipForegroundService.showIncoming(ctx, call.callId, call.display)
            CallNotification.launchCallScreenIfLocked(ctx, call.callId, call.display)
        } else {
            VoipForegroundService.showOngoing(ctx, call.callId, call.display, call.connected)
        }
        control.launch {
            when {
                call.incoming && (call.connected || call.answerRequested) -> answerInTelecom(call)
                !call.incoming && call.connected -> setActiveInTelecom(call)
            }
        }
        control.launch {
            control.availableEndpoints.collect { list ->
                call.endpoints = list
                Log.i(TAG, "Available audio endpoints: ${list.joinToString { "${it.name}(${it.type})" }}")
            }
        }
        control.launch {
            control.currentCallEndpoint.collect { endpoint ->
                Log.i(TAG, "Current audio endpoint: ${endpoint.name} (type=${endpoint.type})")
            }
        }
        // Micro coupé / rétabli depuis Android (Android Auto, casque) ; la 1re valeur est l'état initial.
        control.launch {
            control.isMuted.drop(1).collect { muted ->
                Log.i(TAG, "Mute from system: $muted callId=${call.callId}")
                val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                audioManager.isMicrophoneMute = muted
            }
        }
    }

    /** Répondre demandé par Android (Android Auto, casque Bluetooth, montre). */
    private suspend fun onSystemAnswer(ctx: Context, call: Call) {
        Log.i(TAG, "Answer from system callId=${call.callId}")
        IncomingRinger.stop(call.callId)
        call.active = true
        call.answerRequested = true
        // Tout de suite, avant l'accept SIP (~1 s avec la préparation audio) : sinon, l'écran
        // d'appel fermé, la notification "appel entrant" réapparaît sur l'écran verrouillé.
        leaveIncomingUi(ctx, call)
        val ok = VoipEngine.acceptIncomingCallFromSystem(ctx, call.callId)
        Log.i(TAG, "SIP accept from system callId=${call.callId} ok=$ok")
    }

    /**
     * Appel décroché : la notification passe en "appel en cours" (sans écran plein écran
     * ni bouton Répondre) et l'écran d'appel encore ouvert se ferme.
     */
    private fun leaveIncomingUi(ctx: Context, call: Call) {
        if (call.ended) return
        VoipForegroundService.showOngoing(ctx, call.callId, call.display, call.connected)
        ctx.sendBroadcast(Intent(ACTION_CALL_ANSWERED).setPackage(ctx.packageName))
    }

    /** Refuser / Raccrocher demandé par Android (Android Auto, casque Bluetooth, montre). */
    private suspend fun onSystemDisconnect(ctx: Context, call: Call, cause: DisconnectCause) {
        Log.i(TAG, "Disconnect from system callId=${call.callId} cause=${cause.code}")
        if (call.ended) return
        call.ended = true
        IncomingRinger.stop(call.callId)
        val ok = PjsipEngine.instance.hangupCall(call.callId)
        Log.i(TAG, "SIP hangup from system callId=${call.callId} ok=$ok")
        // Même signal que le bouton "Refuser" de CallActivity : ferme l'écran d'appel.
        ctx.sendBroadcast(Intent(VoipEngine.ACTION_CALL_TERMINATE_REQUESTED).setPackage(ctx.packageName))
    }

    private suspend fun answerInTelecom(call: Call) {
        val control = call.control ?: return
        if (call.active || call.ended) return
        val result = control.answer(CallAttributesCompat.CALL_TYPE_AUDIO_CALL)
        call.active = result is CallControlResult.Success
        Log.i(TAG, "Telecom answer callId=${call.callId} result=$result")
    }

    private suspend fun setActiveInTelecom(call: Call) {
        val control = call.control ?: return
        if (call.active || call.ended) return
        val result = control.setActive()
        call.active = result is CallControlResult.Success
        Log.i(TAG, "Telecom setActive callId=${call.callId} result=$result")
    }

    private suspend fun disconnectInTelecom(call: Call) {
        val control = call.control ?: return
        try {
            val result = control.disconnect(DisconnectCause(call.endCause))
            Log.i(TAG, "Telecom disconnect callId=${call.callId} cause=${call.endCause} result=$result")
        } catch (e: Exception) {
            Log.w(TAG, "Telecom disconnect failed callId=${call.callId}", e)
        }
    }

    private fun stopUiIfIdle(ctx: Context) {
        if (calls.values.none { !it.ended }) {
            VoipForegroundService.stop(ctx)
        }
    }

    private fun activeCallWithControl(): Call? =
        calls.values.firstOrNull { !it.ended && it.control != null }

    private fun requestEndpoint(call: Call, endpoint: CallEndpointCompat?): Boolean {
        val control = call.control ?: return false
        if (endpoint == null) {
            Log.w(TAG, "Requested audio endpoint not available: ${call.endpoints.joinToString { "${it.name}(${it.type})" }}")
            return true
        }
        scope.launch {
            val result = control.requestEndpointChange(endpoint)
            Log.i(TAG, "Audio endpoint change to ${endpoint.name} (type=${endpoint.type}): $result")
        }
        return true
    }

    /** Sortie "privée" : casque Bluetooth, sinon filaire, sinon écouteur. */
    private fun preferredPrivateEndpoint(list: List<CallEndpointCompat>): CallEndpointCompat? =
        list.firstOrNull { it.type == CallEndpointCompat.TYPE_BLUETOOTH }
            ?: list.firstOrNull { it.type == CallEndpointCompat.TYPE_WIRED_HEADSET }
            ?: list.firstOrNull { it.type == CallEndpointCompat.TYPE_EARPIECE }

    private fun addressOf(number: String): Uri =
        if (number.isBlank()) Uri.fromParts(PhoneAccount.SCHEME_SIP, "inconnu", null)
        else Uri.fromParts(PhoneAccount.SCHEME_TEL, number, null)

    private fun canManageOwnCalls(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.MANAGE_OWN_CALLS) == PackageManager.PERMISSION_GRANTED
}
