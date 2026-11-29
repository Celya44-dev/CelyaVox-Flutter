package fr.celya.celyavox

import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.os.Build
import android.provider.Settings
import android.util.Log

/**
 * Applique les réglages sonores du téléphone à la sonnerie d'un appel entrant
 * (y compris quand l'app est réveillée par un push) :
 *  - mode sonnerie / vibreur / silencieux,
 *  - mode Ne pas déranger (les appels sont-ils autorisés ?),
 *  - option "Vibrer pendant la sonnerie",
 *  - volume de sonnerie (STREAM_RING, via l'usage NOTIFICATION_RINGTONE ; jamais modifié).
 */
object RingerPolicy {
    private const val TAG = "RingerPolicy"

    data class Decision(val playSound: Boolean, val vibrate: Boolean)

    /** Attributs audio d'une sonnerie : volume = volume de sonnerie du téléphone. */
    val ringtoneAttributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    fun decide(context: Context): Decision {
        if (!callsAllowedByDnd(context)) {
            Log.i(TAG, "Do Not Disturb blocks calls: no sound, no vibration")
            return Decision(playSound = false, vibrate = false)
        }
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val decision = when (audioManager.ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> Decision(playSound = false, vibrate = false)
            AudioManager.RINGER_MODE_VIBRATE -> Decision(playSound = false, vibrate = true)
            else -> Decision(
                playSound = audioManager.getStreamVolume(AudioManager.STREAM_RING) > 0,
                vibrate = vibrateWhenRinging(context),
            )
        }
        Log.i(TAG, "ringerMode=${audioManager.ringerMode} -> $decision")
        return decision
    }

    /** Valeurs brutes pour l'écran « État de l'application ». */
    fun describe(context: Context): Map<String, Any?> {
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val decision = decide(context)
        return mapOf(
            "ringerMode" to when (audioManager.ringerMode) {
                AudioManager.RINGER_MODE_SILENT -> "silent"
                AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
                else -> "normal"
            },
            "dndAllowsCalls" to callsAllowedByDnd(context),
            "ringVolume" to audioManager.getStreamVolume(AudioManager.STREAM_RING),
            "ringVolumeMax" to audioManager.getStreamMaxVolume(AudioManager.STREAM_RING),
            "vibrateWhenRinging" to vibrateWhenRinging(context),
            "playSound" to decision.playSound,
            "vibrate" to decision.vibrate,
        )
    }

    /** Option système "Vibrer pendant la sonnerie" (mode sonnerie normal). */
    private fun vibrateWhenRinging(context: Context): Boolean {
        return try {
            Settings.System.getInt(context.contentResolver, "vibrate_when_ringing", 0) != 0
        } catch (e: Exception) {
            false
        }
    }

    /** Ne pas déranger : on ne sonne que si les appels de n'importe qui sont autorisés. */
    private fun callsAllowedByDnd(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            when (nm.currentInterruptionFilter) {
                NotificationManager.INTERRUPTION_FILTER_ALL,
                NotificationManager.INTERRUPTION_FILTER_UNKNOWN -> true
                NotificationManager.INTERRUPTION_FILTER_PRIORITY -> {
                    val policy = nm.notificationPolicy
                    val callsAllowed = policy.priorityCategories and
                        NotificationManager.Policy.PRIORITY_CATEGORY_CALLS != 0
                    // L'appelant VoIP n'est pas un contact Android identifiable :
                    // on ne sonne que si les appels de tout le monde passent.
                    callsAllowed && policy.priorityCallSenders ==
                        NotificationManager.Policy.PRIORITY_SENDERS_ANY
                }
                else -> false // NONE, ALARMS
            }
        } catch (e: Exception) {
            Log.w(TAG, "Unable to read DND state: ${e.message}")
            true
        }
    }
}
