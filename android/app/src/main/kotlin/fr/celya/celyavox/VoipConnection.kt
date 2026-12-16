package fr.celya.celyavox

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.telecom.Connection
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.telecom.TelecomManager
import android.util.Log

private const val TAG = "VoipConnection"

open class VoipConnection(
    private val context: Context,
    private val callId: String? = null,
    private val callerId: String? = null,
    callerNumber: String? = null
) : Connection() {

    private val audioManager: AudioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var audioFocusRequest: AudioFocusRequest? = null
    private var previousMode: Int? = null
    private var previousSpeakerphone: Boolean? = null
    private var previousMicMute: Boolean? = null
    private var ringtone: Ringtone? = null
    private var mediaPlayer: MediaPlayer? = null
    private var ringFocusRequest: AudioFocusRequest? = null
    private var isRinging = false
    private var vibrator: Vibrator? = null

    init {
        // Self-managed connection per Telecom requirements.
        connectionProperties = connectionProperties or PROPERTY_SELF_MANAGED
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            setAudioModeIsVoip(true)
        }
        if (!callerId.isNullOrEmpty()) {
            setCallerDisplayName(callerId, TelecomManager.PRESENTATION_ALLOWED)
        }
        // Numéro de l'appelant : affiché par le système (bannière, Android Auto, journal).
        if (!callerNumber.isNullOrBlank()) {
            setAddress(
                Uri.fromParts(PhoneAccount.SCHEME_TEL, callerNumber, null),
                TelecomManager.PRESENTATION_ALLOWED
            )
        }
        connectionCapabilities = connectionCapabilities or CAPABILITY_MUTE
        setInitializing()
    }

    /**
     * Appel auto-géré : Telecom demande à l'appli d'afficher elle-même l'appel entrant.
     * Notification d'appel (Répondre / Refuser), et écran d'appel si le téléphone est verrouillé.
     */
    override fun onShowIncomingCallUi() {
        Log.i(TAG, "onShowIncomingCallUi callId=$callId")
        CallNotification.showIncoming(context, callId.orEmpty(), callerId)
    }

    /** Bouton micro du système (ex. Android Auto) : coupe ou rétablit le micro. */
    override fun onMuteStateChanged(isMuted: Boolean) {
        Log.i(TAG, "onMuteStateChanged isMuted=$isMuted callId=$callId")
        audioManager.isMicrophoneMute = isMuted
    }

    /** La connexion est-elle en train de sonner ? */
    fun isRingingNow(): Boolean = isRinging

    /** Fin d'appel signalée par PJSIP : sonnerie coupée et audio remis comme avant l'appel. */
    fun releaseNow() {
        stopRinging()
        stopAudio()
    }



    override fun onAnswer() {
        stopRinging()
        startAudio()
        // Synchronize with outgoing calls: refresh audio immediately like in VoipEngine.startCall()
        // This ensures consistent microphone volume for incoming calls
        PjsipEngine.instance.refreshAudio()
        setActive()
    }

    override fun onReject() {
        stopRinging()
        stopAudio()
        setDisconnected(DisconnectCause(DisconnectCause.REJECTED))
        destroy()
    }

    override fun onDisconnect() {
        stopRinging()
        stopAudio()
        setDisconnected(DisconnectCause(DisconnectCause.LOCAL))
        destroy()
    }

    override fun onAbort() {
        stopRinging()
        stopAudio()
        setDisconnected(DisconnectCause(DisconnectCause.CANCELED))
        destroy()
    }

    fun onCallConnected() {
        stopRinging()
        startAudio()
    }

    fun stopRingingNow() {
        stopRinging()
    }

    private fun startAudio() {
        if (previousMode != null) return
        // Décroché depuis l'écran d'appel : VoipEngine.prepareCallAudio() a déjà mis le mode
        // communication. On ne le "restaure" pas en fin d'appel : retour au mode normal.
        previousMode = audioManager.mode.takeIf { it != AudioManager.MODE_IN_COMMUNICATION }
            ?: AudioManager.MODE_NORMAL
        previousSpeakerphone = audioManager.isSpeakerphoneOn
        previousMicMute = audioManager.isMicrophoneMute

        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        audioManager.isMicrophoneMute = false
        // Casque Bluetooth connecté → l'appel passe dedans ; sinon écouteur.
        CallAudioRouter.routeDefault(context)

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
            audioFocusRequest = request
            audioManager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                null,
                AudioManager.STREAM_VOICE_CALL,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
            )
        }

    }

    private fun stopAudio() {

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(null)
        }
        audioFocusRequest = null

        if (previousMode != null) {
            CallAudioRouter.release(context)
        }
        previousMode?.let { audioManager.mode = it }
        previousSpeakerphone?.let { audioManager.isSpeakerphoneOn = it }
        previousMicMute?.let { audioManager.isMicrophoneMute = it }
        previousMode = null
        previousSpeakerphone = null
        previousMicMute = null
    }

    fun markRinging() {
        setRinging()
        startRinging()
    }

    fun markDialing() {
        setDialing()
    }

    private fun startRinging() {
        if (isRinging) {
            return
        }
        isRinging = true
        // Réglages sonores du téléphone (silencieux / vibreur / NPD / vibrer en sonnerie).
        val decision = RingerPolicy.decide(context)
        if (!decision.playSound && !decision.vibrate) {
            return
        }

        // Set audio mode for incoming call (use NORMAL to allow speaker)
        audioManager.mode = AudioManager.MODE_NORMAL

        // Le volume de sonnerie est celui réglé sur le téléphone (STREAM_RING) :
        // on ne le modifie pas, on joue la sonnerie avec l'usage "ringtone".
        val ringAttrs = RingerPolicy.ringtoneAttributes

        // Request audio focus before playing
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = ringAttrs
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setAcceptsDelayedFocusGain(false)
                .setOnAudioFocusChangeListener { }
                .build()
            ringFocusRequest = request
            audioManager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                null,
                AudioManager.STREAM_RING,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
            )
        }

        // Mode vibreur : pas de son, uniquement la vibration ci-dessous.
        if (decision.playSound) try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_RINGTONE)

            val player = MediaPlayer()
            player.setAudioAttributes(ringAttrs)
            player.setDataSource(context, uri)
            player.isLooping = true
            player.setOnErrorListener { mp, what, extra ->
                false
            }
            player.setOnPreparedListener {
                it.start()
            }
            player.prepareAsync()
            mediaPlayer = player
        } catch (e: Exception) {
            // Fallback to Ringtone if MediaPlayer fails
            try {
                val uri = RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_RINGTONE)
                val ring = RingtoneManager.getRingtone(context, uri)
                if (ring != null) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                        ring.audioAttributes = ringAttrs
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        ring.isLooping = true
                    }
                    ringtone = ring
                    ring.play()
                }
            } catch (e2: Exception) {
                Log.e("VoipConnection", "Fallback Ringtone failed: ${e2.message}", e2)
            }
        }
        
        // Vibration seulement si le téléphone le demande (vibreur ou "vibrer pendant la sonnerie").
        val vib = if (!decision.vibrate) null else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = context.getSystemService(VibratorManager::class.java)
            manager?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
        vibrator = vib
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

    private fun stopRinging() {
        if (!isRinging) {
            return
        }
        isRinging = false
        
        // Stop MediaPlayer
        if (mediaPlayer != null) {
            try {
                if (mediaPlayer!!.isPlaying) {
                    mediaPlayer!!.stop()
                }
                mediaPlayer!!.release()
                mediaPlayer = null
            } catch (e: Exception) {
                Log.w("VoipConnection", "Error stopping MediaPlayer: ${e.message}")
            }
        }
        
        // Stop Ringtone
        ringtone?.stop()
        ringtone = null
        vibrator?.cancel()
        vibrator = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ringFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(null)
        }
        ringFocusRequest = null
    }
}
