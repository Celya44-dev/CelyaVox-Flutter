package fr.celya.celyavox

import android.app.ActivityManager
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioManager
import android.media.AudioDeviceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.telecom.DisconnectCause
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import com.google.firebase.messaging.FirebaseMessaging
import kotlin.math.sin
import kotlin.math.PI

/**
 * Bridges Flutter to native PJSIP and ConnectionService, relaying events via EventChannel.
 */
class VoipEngine(
    messenger: BinaryMessenger? = null
) : EventChannel.StreamHandler, PjsipEngine.Callback {

    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private var eventChannel: EventChannel? = null
    private val sipEngine = PjsipEngine.instance
    @Volatile
    private var appContext: Context? = null
    private var audioDeviceCallback: AudioDeviceCallback? = null
    private var bluetoothAvailable: Boolean = false
    private var fcmReceiver: BroadcastReceiver? = null
    private var pendingFcmToken: String? = null
    private var pendingConnectedCallId: String? = null
    private var incomingRingtone: Ringtone? = null
    private var outgoingRingbackTone: Ringtone? = null
    private var incomingVibrator: Vibrator? = null
    private var ringbackAudioTrack: AudioTrack? = null
    private var ringbackPlaybackThread: Thread? = null
    private var ringbackShouldPlay: Boolean = false

    init {
        messenger?.let { bindEventChannel(it) }
        sipEngine.setCallback(this)
        setInstance(this)
    }

    fun bindEventChannel(messenger: BinaryMessenger) {
        synchronized(this) {
            if (eventChannel == null) {
                eventChannel = EventChannel(messenger, "voip_events").also { channel ->
                    channel.setStreamHandler(this)
                }
            }
        }
    }

    fun initialize(context: Context) {
        appContext = context.applicationContext
        // Déclare l'app à Android comme appli d'appels VoIP (Android Auto, Bluetooth...).
        TelecomCalls.init(appContext!!)
        val ok = sipEngine.init()
        if (!ok) {
            Log.e(TAG, "PJSIP init failed (native lib missing or init error); continuing without SIP")
        }
        startAudioDeviceMonitoring()
        startFcmTokenMonitoring()
    }

    fun dispose() {
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null
        // On reste le callback PJSIP : le process (et le compte SIP) survit souvent à
        // MainActivity. Sans callback, un INVITE reçu après un réveil par push serait
        // ignoré (ni écran d'appel, ni matchInvite). Un nouveau VoipEngine le remplacera.
        stopAudioDeviceMonitoring()
        stopFcmTokenMonitoring()
    }

    fun register(username: String, password: String, domain: String, proxy: String) {
        sipEngine.register(username, password, domain, proxy)
    }

    fun unregister() {
        sipEngine.unregister()
    }

    fun startCall(callee: String): Int {
        Log.i(TAG, "VoipEngine.startCall callee=$callee")
        val ctx = appContext
        // Appel déclaré à Android : c'est lui qui choisit la sortie audio (voiture, casque...).
        val telecom = TelecomCalls.isAvailable()
        if (ctx != null) prepareCallAudio(ctx, routeAudio = !telecom)
        // Activate real audio devices in PJSIP (was using null audio at app startup)
        refreshAudio()
        val callId = sipEngine.makeCall(callee)
        if (ctx != null && callId >= 0 && telecom) {
            val number = callee.removePrefix("sip:").substringBefore("@")
            TelecomCalls.startOutgoing(ctx, callId.toString(), number) {
                // Refusé par Android : l'app route l'audio elle-même, comme avant.
                Log.w(TAG, "Outgoing call $callId not accepted by Telecom; routing audio in app")
                CallAudioRouter.routeDefault(ctx)
            }
        }
        return callId
    }

    fun endCall(callId: String): Boolean {
        val ok = sipEngine.hangupCall(callId)
        Log.i(TAG, "VoipEngine.endCall callId=$callId ok=$ok")
        if (!ok) {
            Log.e(TAG, "ERROR: hangupCall failed for callId=$callId - BYE may not be sent!")
        }
        appContext?.let { ctx ->
            stopInAppRinging()
            VoipForegroundService.stop(ctx)
            try {
                ctx.sendBroadcast(Intent(ACTION_CALL_TERMINATE_REQUESTED).setPackage(ctx.packageName))
                Log.i(TAG, "Broadcasted ACTION_CALL_TERMINATE_REQUESTED")
            } catch (e: Exception) {
                Log.w(TAG, "Failed to broadcast ACTION_CALL_TERMINATE_REQUESTED", e)
            }
            // Aucun appel SIP à raccrocher (déjà terminé) : ne pas relancer MainActivity.
            // Sa pause / reprise enverrait un unregister (plus d'appel pour le différer)
            // en concurrence avec le register de la reprise : compte laissé non enregistré.
            if (ok) try {
                ctx.startActivity(
                    Intent(ctx, MainActivity::class.java).apply {
                        action = ACTION_CALL_TERMINATE_REQUESTED
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                    }
                )
                Log.i(TAG, "Dispatched ACTION_CALL_TERMINATE_REQUESTED intent to MainActivity")
            } catch (e: Exception) {
                Log.w(TAG, "Failed to dispatch ACTION_CALL_TERMINATE_REQUESTED intent", e)
            }
        }
        return ok
    }

    fun acceptCall(callId: String) {
        Log.i(TAG, "VoipEngine.acceptCall callId=$callId")
        TelecomCalls.answeredByApp(callId)
        // Initialize audio for incoming calls (same as for outgoing calls)
        appContext?.let { prepareCallAudio(it, routeAudio = !TelecomCalls.hasCall(callId)) }
        // Activate real audio devices in PJSIP
        refreshAudio()
        val ok = sipEngine.acceptCall(callId)
        Log.i(TAG, "VoipEngine.acceptCall result callId=$callId ok=$ok")
    }

    fun refreshAudio(): Boolean {
        return sipEngine.refreshAudio()
    }

    fun subscribePresence(contact: String, prefix: String = "") {
        Log.i(TAG, ">>> VoipEngine.subscribePresence: contact=$contact, prefix=$prefix")
        sipEngine.subscribePresence(contact, prefix)
        Log.i(TAG, ">>> VoipEngine.subscribePresence DONE for $contact")
    }

    fun unsubscribePresence(contact: String) {
        Log.i(TAG, ">>> VoipEngine.unsubscribePresence: contact=$contact")
        sipEngine.unsubscribePresence(contact)
        Log.i(TAG, ">>> VoipEngine.unsubscribePresence DONE for $contact")
    }

    fun getPresenceStatus(contact: String): String {
        Log.i(TAG, ">>> VoipEngine.getPresenceStatus: contact=$contact")
        val status = sipEngine.getPresenceStatus(contact)
        Log.i(TAG, ">>> VoipEngine.getPresenceStatus result: $contact -> $status")
        return status
    }

    fun setSpeakerphone(enabled: Boolean) {
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        
        Log.i(TAG, ">>> setSpeakerphone($enabled) BEGIN")
        // Appel déclaré à Android : la sortie audio se demande à Telecom.
        if (TelecomCalls.requestSpeaker(enabled)) {
            Log.i(TAG, ">>> setSpeakerphone($enabled) requested from Telecom")
            return
        }
        logAudioState(audioManager, "BEFORE setSpeakerphone($enabled)")
        
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        if (enabled) {
            CallAudioRouter.routeToSpeaker(ctx)
        } else {
            // Haut-parleur coupé : retour au casque Bluetooth s'il est là, sinon écouteur.
            CallAudioRouter.routeDefault(ctx)
        }

        logAudioState(audioManager, "AFTER setSpeakerphone($enabled)")
        Log.i(TAG, ">>> setSpeakerphone($enabled) END\n")
    }

    fun setBluetooth(enabled: Boolean) {
        val ctx = appContext ?: return
        // Appel déclaré à Android : la sortie audio se demande à Telecom.
        if (TelecomCalls.requestBluetooth(enabled)) return
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        if (enabled) {
            CallAudioRouter.routeToBluetooth(ctx)
        } else {
            CallAudioRouter.routeToEarpiece(ctx)
        }
    }

    fun setMuted(enabled: Boolean) {
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        
        Log.i(TAG, ">>> setMuted($enabled) BEGIN")
        logAudioState(audioManager, "BEFORE setMuted($enabled)")
        audioManager.isMicrophoneMute = enabled
        logAudioState(audioManager, "AFTER setMuted($enabled)")
        Log.i(TAG, ">>> setMuted($enabled) END\n")
    }

    fun isBluetoothAvailable(): Boolean {
        val ctx = appContext ?: return false
        // Seuls les casques capables de porter un appel (HFP / LE Audio) comptent :
        // une enceinte A2DP seule ne peut pas recevoir l'audio d'un appel.
        return CallAudioRouter.isBluetoothCallDeviceAvailable(ctx)
    }

    private fun startAudioDeviceMonitoring() {
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            publishBluetoothAvailability(isBluetoothAvailable(), null)
            return
        }
        if (audioDeviceCallback != null) return
        audioDeviceCallback = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                publishBluetoothAvailability(isBluetoothAvailable(), getBluetoothDeviceName())
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                publishBluetoothAvailability(isBluetoothAvailable(), getBluetoothDeviceName())
            }
        }
        audioManager.registerAudioDeviceCallback(audioDeviceCallback, null)
        publishBluetoothAvailability(isBluetoothAvailable(), getBluetoothDeviceName())
    }

    private fun stopAudioDeviceMonitoring() {
        val ctx = appContext ?: return
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audioDeviceCallback?.let { audioManager.unregisterAudioDeviceCallback(it) }
        audioDeviceCallback = null
    }

    private fun publishBluetoothAvailability(available: Boolean, name: String?) {
        if (available == bluetoothAvailable && (name == null || name.isBlank())) return
        bluetoothAvailable = available
        emit(
            mapOf(
                "type" to "bluetooth_available",
                "available" to available,
                "name" to (name ?: ""),
            )
        )
    }

    private fun startFcmTokenMonitoring() {
        val ctx = appContext ?: return
        if (fcmReceiver != null) return
        fcmReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != VoipFirebaseService.ACTION_FCM_TOKEN) return
                val token = intent.getStringExtra(VoipFirebaseService.EXTRA_TOKEN) ?: return
                emit(
                    mapOf(
                        "type" to "fcm_token",
                        "token" to token,
                        "updatedAt" to System.currentTimeMillis(),
                    )
                )
            }
        }
        val filter = IntentFilter(VoipFirebaseService.ACTION_FCM_TOKEN)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ctx.registerReceiver(fcmReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            ctx.registerReceiver(fcmReceiver, filter)
        }

        // Ensure we have a token even if onNewToken hasn't fired yet.
        FirebaseMessaging.getInstance().token
            .addOnSuccessListener { token ->
                if (!token.isNullOrBlank()) {
                    FcmTokenStore.saveToken(ctx, token)
                    Log.i(TAG, "FCM token fetched: ${token.take(8)}…")
                    if (eventSink != null) {
                        emit(
                            mapOf(
                                "type" to "fcm_token",
                                "token" to token,
                                "updatedAt" to System.currentTimeMillis(),
                            )
                        )
                    } else {
                        pendingFcmToken = token
                    }
                } else {
                    Log.w(TAG, "FCM token fetch returned empty")
                }
            }
            .addOnFailureListener { e ->
                Log.w(TAG, "Failed to fetch FCM token: ${e.message}", e)
            }

        // Emit cached token if present.
        val cached = FcmTokenStore.getToken(ctx)
        if (!cached.isNullOrBlank()) {
            if (eventSink != null) {
                emit(
                    mapOf(
                        "type" to "fcm_token",
                        "token" to cached,
                        "updatedAt" to FcmTokenStore.getUpdatedAt(ctx),
                    )
                )
            } else {
                pendingFcmToken = cached
            }
        }
    }

    private fun stopFcmTokenMonitoring() {
        val ctx = appContext ?: return
        fcmReceiver?.let { ctx.unregisterReceiver(it) }
        fcmReceiver = null
    }

    private fun getBluetoothDeviceName(): String? {
        val ctx = appContext ?: return null
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return null
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val device = devices.firstOrNull { d ->
            d.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                d.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
        }
        return device?.productName?.toString()
    }

    fun sendDtmf(callId: String, digits: String): Boolean {
        return sipEngine.sendDtmf(callId, digits)
    }

    fun startInAppRinging(isOutgoing: Boolean = false) {
        val ctx = appContext
        if (ctx == null) {
            return
        }
        
        Log.i(TAG, ">>> startInAppRinging called with isOutgoing=$isOutgoing")
        
        if (isOutgoing) {
            // Play ringback tone for outgoing calls
            Log.i(TAG, ">>> Playing OUTGOING ringback tone (440 Hz)")
            startOutgoingRingbackTone()
        } else {
            // Sonnerie seulement si un appel entrant attend encore une réponse. L'écran
            // Flutter "appel entrant" peut s'ouvrir en retard (app réveillée après un
            // décroché sur l'écran plein écran) : sonner alors remettrait le mode audio
            // en NORMAL en pleine communication, et le micro serait mal réglé.
            val ringingCallIds = incomingCallIds.filter { it !in connectedCallIds }
            if (ringingCallIds.isEmpty() || connectedCallIds.isNotEmpty()) {
                Log.i(
                    TAG,
                    ">>> INCOMING ringtone skipped: incoming=$incomingCallIds connected=$connectedCallIds"
                )
                return
            }
            // Appel déclaré à Android : IncomingRinger sonne déjà.
            if (IncomingRinger.isAnyRinging()) {
                Log.i(TAG, ">>> INCOMING ringtone skipped: Telecom connection is ringing")
                return
            }
            // Play ringtone for incoming calls
            Log.i(TAG, ">>> Playing INCOMING ringtone")
            startIncomingRingtone()
        }
    }

    private fun startOutgoingRingbackTone() {
        val ctx = appContext
        if (ctx == null) {
            return
        }
        if (ringbackAudioTrack != null || ringbackPlaybackThread != null) {
            return
        }
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager

        // Set audio mode for outgoing call
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION

        // Comme le composeur natif : la tonalité de retour d'appel est un son "en communication"
        // (écouteur / haut-parleur), joué au volume d'appel réglé sur le téléphone
        // (STREAM_VOICE_CALL, jamais modifié) et indépendamment du mode silencieux / vibreur,
        // qui ne concerne que les sonneries.
        run {
            try {
                // Generate 400 Hz ringback tone synthetically (international standard)
                ringbackShouldPlay = true
                ringbackPlaybackThread = Thread {
                    playRingbackToneSynthetic()
                }.apply { start() }
                Log.i(TAG, "Started outgoing ringback tone (440 Hz European pattern: 1.5s ON / 3.5s OFF)")
            } catch (e: Exception) {
                Log.w(TAG, "Failed to start ringback tone: ${e.message}", e)
                ringbackShouldPlay = false
            }
        }
    }

    private fun playRingbackToneSynthetic() {
        var track: AudioTrack? = null
        try {
            val sampleRate = 44100 // Hz
            val frequency = 440.0 // Hz (standard European ringback tone)
            val toneDurationMs = 1500 // 1.5 seconds ON (European standard)
            val silenceDurationMs = 3500 // 3.5 seconds OFF (European standard)
            val toneSamples = (sampleRate * toneDurationMs / 1000).toInt()
            val silenceSamples = (sampleRate * silenceDurationMs / 1000).toInt()
            
            val audioFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            } else {
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            }
            
            val bufferSize = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            
            val audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            
            track = AudioTrack(
                audioAttributes,
                audioFormat,
                bufferSize,
                AudioTrack.MODE_STREAM,
                AudioManager.AUDIO_SESSION_ID_GENERATE
            ).apply { play() }
            ringbackAudioTrack = track
            
            val toneBuffer = ShortArray(toneSamples)
            val silenceBuffer = ShortArray(silenceSamples)
            
            // Generate 440 Hz sine wave (standard European ringback)
            for (i in 0 until toneSamples) {
                val sample = ((Short.MAX_VALUE * sin(2 * PI * frequency * i / sampleRate)).toInt()).toShort()
                toneBuffer[i] = sample
            }
            
            // Play pattern: 1.5 seconds tone + 3.5 seconds silence, repeat
            while (ringbackShouldPlay && track != null) {
                try {
                    track.write(toneBuffer, 0, toneSamples, AudioTrack.WRITE_BLOCKING)
                    track.write(silenceBuffer, 0, silenceSamples, AudioTrack.WRITE_BLOCKING)
                } catch (e: Exception) {
                    Log.w(TAG, "Error writing to ringback AudioTrack: ${e.message}")
                    break
                }
            }
            
        } catch (e: Exception) {
            Log.w(TAG, "Error in playRingbackToneSynthetic: ${e.message}", e)
        } finally {
            // Use local reference to avoid race condition with stopInAppRinging()
            try {
                if (track != null && track.state == AudioTrack.STATE_INITIALIZED) {
                    track.stop()
                    track.release()
                }
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping/releasing ringback track: ${e.message}")
            }
            ringbackAudioTrack = null
        }
    }

    private fun startIncomingRingtone() {
        val ctx = appContext
        if (ctx == null) {
            return
        }
        if (incomingRingtone != null || incomingVibrator != null) {
            return
        }
        val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        // Réglages sonores du téléphone (silencieux / vibreur / NPD / vibrer en sonnerie).
        val decision = RingerPolicy.decide(ctx)
        if (!decision.playSound && !decision.vibrate) {
            return
        }

        // Set audio mode for incoming call (use NORMAL to allow speaker)
        audioManager.mode = AudioManager.MODE_NORMAL

        // Le volume de sonnerie est celui réglé sur le téléphone (STREAM_RING) : on ne le modifie pas.
        if (decision.playSound) {
            // Use system ringtone for incoming calls
            val uri = RingtoneManager.getActualDefaultRingtoneUri(
                ctx,
                RingtoneManager.TYPE_RINGTONE
            )
            val ring = RingtoneManager.getRingtone(ctx, uri)
            if (ring != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                    ring.audioAttributes = RingerPolicy.ringtoneAttributes
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    ring.isLooping = true
                }
                incomingRingtone = ring
                ring.play()
            }
        }

        if (decision.vibrate) {
            val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = ctx.getSystemService(VibratorManager::class.java)
                manager?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                ctx.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            incomingVibrator = vib
            if (vib != null && vib.hasVibrator()) {
                val pattern = longArrayOf(0, 500, 500)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    vib.vibrate(VibrationEffect.createWaveform(pattern, 0))
                } else {
                    @Suppress("DEPRECATION")
                    vib.vibrate(pattern, 0)
                }
            }
        }
    }

    /**
     * Coupe uniquement la sonnerie d'appel entrant jouée par l'appli (pas la tonalité
     * d'un appel sortant) : la connexion Telecom prend le relais pour sonner.
     */
    fun stopIncomingRingtoneOnly() {
        try {
            incomingRingtone?.isLooping = false
            incomingRingtone?.stop()
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping incoming ringtone: ${e.message}")
        }
        incomingRingtone = null
        incomingVibrator?.cancel()
        incomingVibrator = null
    }

    fun stopInAppRinging() {
        // Sonnerie d'un appel entrant déclaré à Android.
        IncomingRinger.stop(null)
        // Stop incoming ringtone (disable looping first to ensure it stops immediately)
        if (incomingRingtone != null) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    incomingRingtone?.isLooping = false
                }
                incomingRingtone?.stop()
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping incoming ringtone: ${e.message}")
            }
        }
        incomingRingtone = null
        outgoingRingbackTone?.stop()
        outgoingRingbackTone = null
        ringbackShouldPlay = false
        
        // Stop ringback AudioTrack - check state first to avoid IllegalStateException
        val track = ringbackAudioTrack
        if (track != null) {
            try {
                // Only stop if the track is in a valid state
                if (track.state == AudioTrack.STATE_INITIALIZED) {
                    track.stop()
                }
                track.release()
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping ringback audio track: ${e.message}")
            }
            ringbackAudioTrack = null
        }
        
        if (ringbackPlaybackThread != null) {
            ringbackPlaybackThread?.join(500)  // Wait up to 500ms for thread to finish
        }
        ringbackPlaybackThread = null
        incomingVibrator?.cancel()
        incomingVibrator = null
    }

    private fun emit(event: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post { sink.success(event) }
    }

    override fun onEvent(type: String, message: String) {
        Log.d(TAG, "Native event $type | $message")
        when (type) {
            "registration" -> {
                // Update SIP registration status based on status code
                val isRegistered = message.startsWith("200")
                sipEngine.setRegistered(isRegistered)
                Log.i(TAG, "SIP registration status updated: registered=$isRegistered ($message)")
                emit(mapOf("type" to "registration", "message" to message))
            }
            "incoming_call" -> {
                val ctx = appContext
                // message = numéro d'appel PJSIP ; l'appelant et les identifiants viennent de l'INVITE
                val callerInfo = parseCallerInfo(sipEngine.getCallerInfo(message)).copy(
                    sipCallId = sipEngine.getSipCallId(message).orEmpty(),
                    pushCallId = sipEngine.getPushCallId(message).orEmpty(),
                )
                callerInfoMap[message] = callerInfo
                // Les numéros d'appel PJSIP sont réutilisés : repartir d'un état propre.
                incomingCallIds.add(message)
                connectedCallIds.remove(message)
                sipEngine.consumeLocalHangup(message)

                // Le push en attente n'est soldé que si CET INVITE lui correspond
                // (X-Push-Call-Id, sinon numéro de l'appelant). Un autre appel qui arrive
                // entre-temps ne doit pas annuler la notification de secours du push.
                val waitingForPush = VoipFirebaseService.isWaitingForInvite
                val matchesPush = VoipFirebaseService.matchInvite(callerInfo.pushCallId, callerInfo.number)
                if (matchesPush || !waitingForPush) {
                    VoipFirebaseService.cancelInviteWaitFallback()
                    if (ctx != null) {
                        VoipFirebaseService.cancelSimpleIncomingNotification(ctx)
                    }
                } else {
                    Log.i(TAG, "INVITE $message does not match the pending push; keeping push fallback")
                }
                
                // Check if SIP account is registered before processing incoming call
                val isRegistered = sipEngine.isRegistered()
                if (!isRegistered) {
                    Log.w(TAG, "SIP account not registered; ignoring incoming call")
                    return
                }
                
                if (ctx != null) {
                    val callerId = callerInfo.display
                    Log.i(TAG, "INCOMING_CALL: callId=$message, caller=$callerInfo")
                    
                    // Always notify Flutter about the incoming call
                    incomingCall(message, callerId)
                    
                    // Appel déclaré à Android (Android Auto, Bluetooth...). Si Android ne peut
                    // pas le prendre, l'app le présente elle-même, comme avant.
                    val ok = TelecomCalls.startIncoming(ctx, message, callerId, callerInfo.number) {
                        presentIncomingWithoutTelecom(ctx, message, callerId)
                    }
                    if (!ok) {
                        presentIncomingWithoutTelecom(ctx, message, callerId)
                    }
                } else {
                    Log.w(TAG, "appContext is null, cannot process incoming call")
                }
            }
            "outgoing_call" -> {
                emit(
                    mapOf(
                        "type" to "outgoing_call",
                        "callId" to message,
                    )
                )
            }
            "call_ringing" -> {
                Log.i(TAG, "Call RINGING - callId=$message")
                emit(
                    mapOf(
                        "type" to "call_ringing",
                        "callId" to message,
                    )
                )
            }
            "call_connected" -> {
                connectedCallIds.add(message)
                // Toute sonnerie en cours s'arrête, et l'audio doit être en mode
                // communication pendant l'appel quel que soit le chemin du décroché.
                stopInAppRinging()
                appContext?.let { ctx ->
                    val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    if (audioManager.mode != AudioManager.MODE_IN_COMMUNICATION) {
                        Log.w(TAG, "call_connected with audio mode ${audioManager.mode}; restoring communication mode")
                        prepareCallAudio(ctx, routeAudio = !TelecomCalls.hasCall(message))
                        sipEngine.refreshAudio()
                    }
                }
                appContext?.let { ctx -> TelecomCalls.callConnected(ctx, message) }
                // Reset FCM wakeup flag since call is now accepted and active
                VoipFirebaseService.setFcmWakeup(false)
                callConnected(message)
            }
            "call_ended" -> {
                val parts = message.split("|", limit = 2)
                val callId = parts.firstOrNull().orEmpty()
                val reason = parts.getOrNull(1)
                callEnded(callId, reason)
            }
            "call_quality" -> {
                // Stocké côté natif : couvre aussi les appels reçus par push sans Flutter.
                appContext?.let { CallQualityStore.add(it, message) }
            }
            "presence_updated" -> {
                // Message format: "contact:status" (contact is already provided by native code)
                Log.i(TAG, ">>> presence_updated event: message=$message")
                val parts = message.split(":", limit = 2)
                if (parts.size == 2) {
                    val contact = parts[0]
                    val status = parts[1]
                    Log.i(TAG, ">>> presence_updated: contact=$contact, status=$status")
                    if (contact.isNotEmpty()) {
                        emit(
                            mapOf(
                                "type" to "presence_state",
                                "number" to contact,
                                "state" to status,
                            )
                        )
                    } else {
                        Log.w(TAG, ">>> presence_updated: contact empty")
                    }
                } else {
                    Log.w(TAG, ">>> presence_updated: invalid format, expected 'contact:status', got '$message'")
                }
            }
            else -> {
                emit(mapOf("type" to type, "message" to message))
            }
        }
    }

    private fun isAppInForeground(context: Context): Boolean {
        val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val running = activityManager.runningAppProcesses ?: return false
        val current = running.firstOrNull { it.processName == context.packageName } ?: return false
        return current.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND ||
            current.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
    }

    fun incomingCall(callId: String, callerId: String?) {
        Log.i(TAG, "incomingCall: callId=$callId, callerId=\"$callerId\"")
        emit(
            mapOf(
                "type" to "incoming_call",
                "callId" to callId,
            ) + callerFields(callId, callerId)
        )
    }

    /** callerId (affichage), callerName, callerNumber, sipCallId pour Flutter. */
    private fun callerFields(callId: String, fallbackDisplay: String? = null): Map<String, String> {
        val info = callerInfoMap[callId]
        return mapOf(
            "callerId" to (info?.display ?: fallbackDisplay ?: ""),
            "callerName" to (info?.name ?: ""),
            "callerNumber" to (info?.number ?: ""),
            "sipCallId" to (info?.sipCallId ?: ""),
            "pushCallId" to (info?.pushCallId ?: ""),
        )
    }

    fun callConnected(callId: String) {
        if (eventSink == null) {
            Log.w(TAG, "call_connected queued (no Flutter listener) callId=$callId")
            pendingConnectedCallId = callId
            return
        }
        Log.i(TAG, "Emitting call_connected to Flutter callId=$callId")
        Log.i(TAG, "callConnected: callId=$callId, caller=${callerInfoMap[callId]}")
        emit(
            mapOf(
                "type" to "call_connected",
                "callId" to callId,
            ) + callerFields(callId)
        )
    }

    fun callEnded(callId: String, reason: String? = null) {
        appContext?.let { ctx ->
            stopInAppRinging()
            VoipForegroundService.stop(ctx)
            // Un push peut attendre l'INVITE d'un AUTRE appel : ne pas l'annuler dans ce cas.
            if (!VoipFirebaseService.isWaitingForInvite) {
                VoipFirebaseService.cancelInviteWaitFallback()
                VoipFirebaseService.cancelSimpleIncomingNotification(ctx)
            }
            
            VoipFirebaseService.setFcmWakeup(false)

            // Appel entrant jamais décroché : l'app reste (ou retourne) en veille.
            //  - rejeté par l'utilisateur (notification / CallActivity) : rien de plus ;
            //  - non répondu (l'appelant a raccroché, timeout...) : notification d'appel manqué.
            val wasIncoming = incomingCallIds.remove(callId)
            val wasAnswered = connectedCallIds.remove(callId)
            val rejectedByUser = sipEngine.consumeLocalHangup(callId)
            val unansweredIncoming = wasIncoming && !wasAnswered
            // Fin de l'appel côté Android (journal, Android Auto) avec la bonne raison.
            val telecomCause = when {
                unansweredIncoming && rejectedByUser -> DisconnectCause.REJECTED
                unansweredIncoming -> DisconnectCause.MISSED
                rejectedByUser -> DisconnectCause.LOCAL
                else -> DisconnectCause.REMOTE
            }
            TelecomCalls.callEnded(ctx, callId, telecomCause)
            if (connectedCallIds.isEmpty()) {
                CallAudioRouter.release(ctx)
            }

            try {
                ctx.sendBroadcast(Intent(ACTION_CALL_ENDED).setPackage(ctx.packageName))
                Log.i(TAG, "Broadcasted ACTION_CALL_ENDED")
            } catch (e: Exception) {
                Log.w(TAG, "Failed to broadcast ACTION_CALL_ENDED", e)
            }

            if (unansweredIncoming) {
                if (rejectedByUser) {
                    Log.i(TAG, "Incoming call $callId rejected by user ($reason)")
                } else {
                    val callerId = callerInfoMap[callId]?.display
                        ?: parseCallerInfo(sipEngine.getCallerInfo(callId)).display
                    Log.i(TAG, "Incoming call $callId missed ($reason); showing missed call notification")
                    VoipFirebaseService.showCancelledCallNotification(ctx, reason ?: "", callerId)
                }
            }
            // MainActivity n'est jamais relancée en fin d'appel : si l'app était en veille
            // elle y reste (le broadcast ACTION_CALL_ENDED renvoie aussi en arrière-plan une
            // MainActivity ouverte sur l'écran verrouillé pour l'appel). L'unregister est
            // géré par PjsipEngine dès réception de call_ended.
        }
        // call_connected mis de côté (Flutter non à l'écoute, ex. décroché à l'oreillette en
        // veille) : l'appel est fini, il ne doit plus être rejoué à l'ouverture de l'app
        // (sinon page "communication en cours" sans communication).
        if (pendingConnectedCallId == callId) {
            Log.i(TAG, "Dropping pending call_connected for ended call callId=$callId")
            pendingConnectedCallId = null
        }
        // Clean up stored CallerID
        callerInfoMap.remove(callId)
        emit(
            mapOf(
                "type" to "call_ended",
                "callId" to callId,
                "reason" to reason,
            )
        )
    }

    fun navigateToCallHistory() {
        Log.i(TAG, "Emitting navigate_to_call_history event to Flutter")
        emit(
            mapOf(
                "type" to "navigate_to_call_history",
            )
        )
    }

    /** Appel entrant présenté par l'app seule (Android ne l'a pas pris en charge). */
    private fun presentIncomingWithoutTelecom(ctx: Context, callId: String, callerId: String) {
        val now = System.currentTimeMillis()
        val recentLaunch = now - CallActivity.lastLaunchAtMs < 10000L
        if (CallActivity.isVisible) {
            if (callId.isNotBlank() && CallActivity.visibleCallId != callId) {
                startIncomingCallActivity(ctx, callId, callerId)
            }
            return
        }
        if (recentLaunch) {
            startIncomingCallActivity(ctx, callId, callerId)
            return
        }
        if (isAppInForeground(ctx)) {
            incomingCall(callId, callerId)
            return
        }
        val launched = startIncomingCallActivity(ctx, callId, callerId)
        if (!launched) {
            incomingCall(callId, callerId)
        }
    }

    private fun startIncomingCallActivity(context: Context, callId: String, callerId: String?): Boolean {
        val intent = Intent(context, CallActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(CallActivity.EXTRA_CALL_ID, callId)
            putExtra(CallActivity.EXTRA_CALLER_ID, callerId)
        }
        return try {
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Failed to launch CallActivity", e)
            false
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        val ctx = appContext
        val pending = pendingFcmToken
        if (ctx != null && !pending.isNullOrBlank()) {
            emit(
                mapOf(
                    "type" to "fcm_token",
                    "token" to pending,
                    "updatedAt" to FcmTokenStore.getUpdatedAt(ctx),
                )
            )
            pendingFcmToken = null
        }
        val pendingConnected = pendingConnectedCallId
        if (!pendingConnected.isNullOrBlank()) {
            Log.i(TAG, "Replaying pending call_connected to Flutter callId=$pendingConnected")
            emit(
                mapOf(
                    "type" to "call_connected",
                    "callId" to pendingConnected,
                ) + callerFields(pendingConnected)
            )
            pendingConnectedCallId = null
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    /**
     * Extrait le nom et le numéro du CallerID SIP brut.
     * Format SIP: "Display Name" <sip:number@domain> ou sip:number@domain
     * Retourne une string formatée: "Display Name" ou "Number" ou "Display Name (Number)"
     */
    private fun parseCallerInfo(rawCallerInfo: String?): CallerInfo {
        if (rawCallerInfo.isNullOrBlank()) return CallerInfo()

        val info = rawCallerInfo.trim()

        // Nom affiché (avant <), sans guillemets
        val displayName = if (info.contains("<")) {
            info.substringBefore("<").trim().replace("\"", "").replace("'", "").trim()
        } else {
            ""
        }

        // Numéro (après sip:/tel:, jusqu'à @ ; ou >)
        val number = when {
            info.contains("tel:") ->
                info.substringAfter("tel:").substringBefore(">").substringBefore(";").trim()
            info.contains("sip:") ->
                info.substringAfter("sip:").substringBefore("@").substringBefore(";").substringBefore(">").trim()
            else -> ""
        }

        val display = when {
            displayName.isNotBlank() && number.isNotBlank() && displayName != number -> "$displayName ($number)"
            displayName.isNotBlank() -> displayName
            number.isNotBlank() -> number
            else -> info
        }
        return CallerInfo(display = display, name = displayName, number = number)
    }

    companion object {
        private const val TAG = "VoipEngine"
        const val ACTION_MINIMIZE_APP = "fr.celya.celyavox.MINIMIZE_APP"
        const val ACTION_CALL_ENDED = "fr.celya.celyavox.ACTION_CALL_ENDED"
        const val ACTION_CALL_TERMINATE_REQUESTED = "fr.celya.celyavox.ACTION_CALL_TERMINATE_REQUESTED"
        private var instance: VoipEngine? = null

        // État des appels partagé entre les instances : l'appel peut arriver sur le moteur
        // "headless" créé au réveil par push, puis être affiché par celui de MainActivity.
        /** Appelant de chaque appel, indexé par le numéro d'appel PJSIP (callId). */
        private val callerInfoMap = java.util.concurrent.ConcurrentHashMap<String, CallerInfo>()
        /** Appels entrants en cours, et ceux qui ont été décrochés (callId PJSIP). */
        private val incomingCallIds = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        private val connectedCallIds = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

        @JvmStatic
        fun setInstance(voipEngine: VoipEngine) {
            instance = voipEngine
        }

        @JvmStatic
        fun startRinging() {
            instance?.startInAppRinging()
        }

        @JvmStatic
        fun stopRinging() {
            instance?.stopInAppRinging()
        }

        @JvmStatic
        fun stopIncomingRingtone() {
            instance?.stopIncomingRingtoneOnly()
        }

        /**
         * Préparation audio d'un appel : mode communication, micro actif, routage
         * (Bluetooth ou écouteur) et focus audio. À faire AVANT que PJSIP ouvre le micro :
         * en mode normal, Android n'applique pas le traitement "voix" (gain, écho, bruit).
         */
        @JvmStatic
        fun prepareCallAudio(ctx: Context, routeAudio: Boolean = true) {
            val audioManager = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager

            Log.i(TAG, ">>> CALL: prepareCallAudio() BEGIN")
            logAudioState(audioManager, "BEFORE prepareCallAudio()")

            // Set audio mode to communication and unmute microphone
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            audioManager.isMicrophoneMute = false
            if (!routeAudio) {
                // Appel déclaré à Android : sortie audio (voiture, casque, écouteur) et focus
                // audio sont gérés par Telecom. Les forcer ici casserait le son.
                logAudioState(audioManager, "AFTER prepareCallAudio() (routing by Telecom)")
                Log.i(TAG, ">>> CALL: prepareCallAudio() END (routing by Telecom)\n")
                return
            }
            // Casque Bluetooth connecté → l'appel passe dedans ; sinon écouteur.
            CallAudioRouter.routeDefault(ctx)

            // Request audio focus for voice call
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(attrs)
                    .setAcceptsDelayedFocusGain(false)
                    .setOnAudioFocusChangeListener { }
                    .build()
                audioManager.requestAudioFocus(request)
            } else {
                @Suppress("DEPRECATION")
                audioManager.requestAudioFocus(
                    null,
                    AudioManager.STREAM_VOICE_CALL,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
                )
            }

            logAudioState(audioManager, "AFTER prepareCallAudio()")
            Log.i(TAG, ">>> CALL: prepareCallAudio() END\n")
        }

        /**
         * Décroche un appel entrant avec la même préparation audio que depuis l'app
         * (écran d'appel plein écran, téléphone en veille) : sans elle, le micro est
         * ouvert en mode normal et son niveau n'est pas correct.
         */
        @JvmStatic
        fun acceptIncomingCall(ctx: Context, callId: String): Boolean {
            TelecomCalls.answeredByApp(callId)
            prepareCallAudio(ctx, routeAudio = !TelecomCalls.hasCall(callId))
            PjsipEngine.instance.refreshAudio()
            return PjsipEngine.instance.acceptCall(callId)
        }

        /** Décroché depuis Android (Android Auto, casque Bluetooth) : audio géré par Telecom. */
        @JvmStatic
        fun acceptIncomingCallFromSystem(ctx: Context, callId: String): Boolean {
            prepareCallAudio(ctx, routeAudio = false)
            PjsipEngine.instance.refreshAudio()
            return PjsipEngine.instance.acceptCall(callId)
        }

        private fun logAudioState(audioManager: AudioManager, label: String) {
            Log.i(TAG, ">>> ============================================")
            Log.i(TAG, ">>> AUDIO STATE: $label")
            Log.i(TAG, ">>> ============================================")
            Log.i(TAG, ">>> AudioManager.mode: ${audioManager.mode} (MODE_NORMAL=${AudioManager.MODE_NORMAL}, MODE_IN_COMMUNICATION=${AudioManager.MODE_IN_COMMUNICATION}, MODE_IN_CALL=${AudioManager.MODE_IN_CALL})")
            Log.i(TAG, ">>> isSpeakerphoneOn: ${audioManager.isSpeakerphoneOn}")
            Log.i(TAG, ">>> isMicrophoneMute: ${audioManager.isMicrophoneMute}")
            Log.i(TAG, ">>> isBluetoothScoOn: ${audioManager.isBluetoothScoOn}")
            Log.i(TAG, ">>> Volume STREAM_VOICE_CALL: ${audioManager.getStreamVolume(AudioManager.STREAM_VOICE_CALL)} / Max: ${audioManager.getStreamMaxVolume(AudioManager.STREAM_VOICE_CALL)}")
            Log.i(TAG, ">>> Volume STREAM_MUSIC: ${audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)} / Max: ${audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)}")
            Log.i(TAG, ">>> RingerMode: ${audioManager.ringerMode} (SILENT=${AudioManager.RINGER_MODE_SILENT}, VIBRATE=${AudioManager.RINGER_MODE_VIBRATE}, NORMAL=${AudioManager.RINGER_MODE_NORMAL})")
            Log.i(TAG, ">>> ============================================")
        }
    }
}

/**
 * Appelant d'un appel entrant, extrait de l'INVITE.
 * - display : texte à afficher, ex. "Jean (101)" (envoyé à Flutter sous la clé "callerId")
 * - name / number : séparés, pour la recherche dans les contacts
 * - sipCallId : en-tête SIP Call-ID de l'INVITE (≠ callId = numéro d'appel PJSIP 0..3)
 * - pushCallId : en-tête X-Push-Call-Id de l'INVITE (= "callId" du push), vide si absent
 */
data class CallerInfo(
    val display: String = "",
    val name: String = "",
    val number: String = "",
    val sipCallId: String = "",
    val pushCallId: String = "",
)
