package fr.celya.celyavox

import android.content.Context
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/**
 * Sonnerie d'un appel entrant déclaré à Android (TelecomCalls) : une appli VoIP joue
 * elle-même sa sonnerie, selon les réglages du téléphone (silencieux, vibreur, NPD).
 *
 * Une seule sonnerie à la fois. CallActivity et l'écran Flutter ne sonnent pas quand
 * celle-ci est active (voir isRinging / isAnyRinging).
 */
object IncomingRinger {
    private const val TAG = "IncomingRinger"

    private val lock = Any()
    private var ringingCallId: String? = null
    private var mediaPlayer: MediaPlayer? = null
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private var focusRequest: AudioFocusRequest? = null
    private var audioManagerRef: AudioManager? = null

    fun isRinging(callId: String?): Boolean = synchronized(lock) {
        !callId.isNullOrBlank() && ringingCallId == callId
    }

    fun isAnyRinging(): Boolean = synchronized(lock) { ringingCallId != null }

    fun start(context: Context, callId: String) {
        synchronized(lock) {
            if (ringingCallId != null) return
            ringingCallId = callId
        }
        // L'écran Flutter a pu lancer sa sonnerie juste avant : une seule sonnerie.
        VoipEngine.stopIncomingRingtone()

        val decision = RingerPolicy.decide(context)
        if (!decision.playSound && !decision.vibrate) {
            Log.i(TAG, "Phone is silent: no ringtone for callId=$callId")
            return
        }
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        // Mode normal pendant la sonnerie (haut-parleur du téléphone).
        audioManager.mode = AudioManager.MODE_NORMAL
        val ringAttrs = RingerPolicy.ringtoneAttributes
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(ringAttrs)
            .setAcceptsDelayedFocusGain(false)
            .setOnAudioFocusChangeListener { }
            .build()
        audioManager.requestAudioFocus(request)

        var player: MediaPlayer? = null
        var ring: Ringtone? = null
        if (decision.playSound) {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_RINGTONE)
            try {
                player = MediaPlayer().apply {
                    setAudioAttributes(ringAttrs)
                    setDataSource(context, uri)
                    isLooping = true
                    setOnPreparedListener { it.start() }
                    prepareAsync()
                }
            } catch (e: Exception) {
                Log.w(TAG, "MediaPlayer failed, falling back to Ringtone: ${e.message}")
                player = null
                try {
                    ring = RingtoneManager.getRingtone(context, uri)?.apply {
                        audioAttributes = ringAttrs
                        isLooping = true
                        play()
                    }
                } catch (e2: Exception) {
                    Log.e(TAG, "Fallback Ringtone failed: ${e2.message}", e2)
                }
            }
        }

        var vib: Vibrator? = null
        if (decision.vibrate) {
            vib = context.getSystemService(VibratorManager::class.java)?.defaultVibrator
            if (vib != null && vib.hasVibrator()) {
                vib.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 500, 500), 0))
            }
        }

        synchronized(lock) {
            if (ringingCallId != callId) {
                // Arrêtée entre-temps (appel décroché ou terminé très vite).
                releaseMedia(player, ring, vib, audioManager, request)
                return
            }
            mediaPlayer = player
            ringtone = ring
            vibrator = vib
            focusRequest = request
            audioManagerRef = audioManager
        }
        Log.i(TAG, "Ringing for callId=$callId")
    }

    /** Arrête la sonnerie de cet appel (ou de n'importe quel appel si callId est null). */
    fun stop(callId: String?) {
        val player: MediaPlayer?
        val ring: Ringtone?
        val vib: Vibrator?
        val request: AudioFocusRequest?
        val audioManager: AudioManager?
        synchronized(lock) {
            val current = ringingCallId ?: return
            if (!callId.isNullOrBlank() && callId != current) return
            ringingCallId = null
            player = mediaPlayer
            ring = ringtone
            vib = vibrator
            request = focusRequest
            audioManager = audioManagerRef
            mediaPlayer = null
            ringtone = null
            vibrator = null
            focusRequest = null
            audioManagerRef = null
        }
        releaseMedia(player, ring, vib, audioManager, request)
        Log.i(TAG, "Ringing stopped")
    }

    private fun releaseMedia(
        player: MediaPlayer?,
        ring: Ringtone?,
        vib: Vibrator?,
        audioManager: AudioManager?,
        request: AudioFocusRequest?,
    ) {
        try {
            player?.let {
                if (it.isPlaying) it.stop()
                it.release()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping MediaPlayer: ${e.message}")
        }
        ring?.stop()
        vib?.cancel()
        if (audioManager != null && request != null) {
            audioManager.abandonAudioFocusRequest(request)
        }
    }
}
