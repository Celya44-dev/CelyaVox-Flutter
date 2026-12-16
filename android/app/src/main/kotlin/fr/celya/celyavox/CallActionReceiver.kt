package fr.celya.celyavox

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Boutons "Répondre" / "Refuser" (appel entrant) et "Raccrocher" (appel en cours) de
 * CallNotification. Un récepteur, et non un écran : les actions fonctionnent depuis
 * l'écran verrouillé sans demander le code de déverrouillage.
 */
class CallActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty()
        Log.i(TAG, "Notification action ${intent.action} callId=$callId")
        when (intent.action) {
            ACTION_ANSWER -> {
                IncomingRinger.stop(callId)
                // Même décroché que le bouton "Répondre" de l'écran d'appel (Telecom + audio + SIP).
                // L'écran d'appel éventuellement ouvert se ferme à la connexion (ACTION_CALL_ANSWERED).
                val ok = VoipEngine.acceptIncomingCall(context.applicationContext, callId)
                Log.i(TAG, "Answer from notification callId=$callId ok=$ok")
            }
            ACTION_DECLINE, ACTION_HANGUP -> {
                IncomingRinger.stop(callId)
                CallNotification.cancel(context)
                val ok = PjsipEngine.instance.hangupCall(callId)
                Log.i(TAG, "Hangup from notification callId=$callId ok=$ok")
                // Même signal que le bouton "Refuser" de CallActivity : ferme l'écran d'appel.
                context.sendBroadcast(
                    Intent(VoipEngine.ACTION_CALL_TERMINATE_REQUESTED).setPackage(context.packageName)
                )
            }
        }
    }

    companion object {
        private const val TAG = "CallActionReceiver"
        const val ACTION_ANSWER = "fr.celya.celyavox.ACTION_NOTIFICATION_ANSWER"
        const val ACTION_DECLINE = "fr.celya.celyavox.ACTION_NOTIFICATION_DECLINE"
        const val ACTION_HANGUP = "fr.celya.celyavox.ACTION_NOTIFICATION_HANGUP"
        private const val EXTRA_CALL_ID = "callId"

        fun pendingIntent(ctx: Context, action: String, callId: String): PendingIntent =
            PendingIntent.getBroadcast(
                ctx,
                action.hashCode(),
                Intent(ctx, CallActionReceiver::class.java).apply {
                    this.action = action
                    putExtra(EXTRA_CALL_ID, callId)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
    }
}
