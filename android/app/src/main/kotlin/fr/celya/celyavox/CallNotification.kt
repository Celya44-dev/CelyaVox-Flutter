package fr.celya.celyavox

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Person
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.PowerManager
import android.util.Log

/**
 * Notification d'un appel passé par Telecom (ConnectionService auto-géré).
 *
 * - Appel entrant : notification CallStyle "Répondre / Refuser", affichée quand Telecom
 *   appelle Connection.onShowIncomingCallUi(). Téléphone verrouillé ou écran éteint :
 *   l'écran d'appel (CallActivity) s'ouvre en plein écran, comme avant.
 * - Appel en cours : notification permanente avec "Raccrocher".
 *
 * La sonnerie n'est PAS jouée par la notification (canal silencieux) : c'est la
 * connexion Telecom (VoipConnection) qui sonne, selon les réglages du téléphone.
 */
object CallNotification {
    private const val TAG = "CallNotification"
    private const val INCOMING_CHANNEL_ID = "voip_incoming_call_style"
    private const val ONGOING_CHANNEL_ID = "voip_ongoing_call"
    private const val NOTIFICATION_ID = 2201

    fun showIncoming(ctx: Context, callId: String, callerDisplay: String?) {
        if (callId.isBlank()) return
        val manager = ctx.getSystemService(NotificationManager::class.java) ?: return
        createChannels(manager)
        val caller = callerDisplay?.takeIf { it.isNotBlank() } ?: "Appel entrant"

        val fullScreenIntent = PendingIntent.getActivity(
            ctx,
            REQ_FULL_SCREEN,
            callActivityIntent(ctx, callId, callerDisplay, autoAnswer = false),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val answerIntent = PendingIntent.getActivity(
            ctx,
            REQ_ANSWER,
            callActivityIntent(ctx, callId, callerDisplay, autoAnswer = true),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val declineIntent = CallActionReceiver.pendingIntent(ctx, CallActionReceiver.ACTION_DECLINE, callId)

        val person = Person.Builder().setName(caller).setImportant(true).build()
        val notification = Notification.Builder(ctx, INCOMING_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.sym_call_incoming)
            .setContentTitle(caller)
            .setContentText("Appel CelyaVox")
            .setStyle(Notification.CallStyle.forIncomingCall(person, declineIntent, answerIntent))
            .setContentIntent(fullScreenIntent)
            .setFullScreenIntent(fullScreenIntent, true)
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .build()
        try {
            manager.notify(NOTIFICATION_ID, notification)
            Log.i(TAG, "Incoming call notification shown callId=$callId")
        } catch (e: Exception) {
            Log.e(TAG, "Unable to show incoming call notification", e)
        }

        // Téléphone verrouillé ou écran éteint : l'écran d'appel s'ouvre directement, comme
        // avant (même si l'autorisation "plein écran" a été retirée). Téléphone déverrouillé :
        // seule la bannière d'appel s'affiche.
        if (isLockedOrScreenOff(ctx)) {
            try {
                ctx.startActivity(callActivityIntent(ctx, callId, callerDisplay, autoAnswer = false))
            } catch (e: Exception) {
                Log.w(TAG, "Unable to launch CallActivity over lock screen", e)
            }
        }
    }

    fun showOngoing(ctx: Context, callId: String, callerDisplay: String?) {
        if (callId.isBlank()) return
        val manager = ctx.getSystemService(NotificationManager::class.java) ?: return
        createChannels(manager)
        val caller = callerDisplay?.takeIf { it.isNotBlank() } ?: "Appel en cours"
        val openApp = PendingIntent.getActivity(
            ctx,
            REQ_OPEN_APP,
            Intent(ctx, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val hangUp = CallActionReceiver.pendingIntent(ctx, CallActionReceiver.ACTION_HANGUP, callId)
        // Notification classique (pas CallStyle) : Android n'autorise CallStyle que pour un
        // service de premier plan ou une notification plein écran.
        val notification = Notification.Builder(ctx, ONGOING_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(caller)
            .setContentText("Appel en cours")
            .setContentIntent(openApp)
            .addAction(Notification.Action.Builder(null as Icon?, "Raccrocher", hangUp).build())
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setUsesChronometer(true)
            .setWhen(System.currentTimeMillis())
            .setOngoing(true)
            .build()
        try {
            manager.notify(NOTIFICATION_ID, notification)
        } catch (e: Exception) {
            Log.e(TAG, "Unable to show ongoing call notification", e)
        }
    }

    fun cancel(ctx: Context) {
        ctx.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
    }

    private fun callActivityIntent(
        ctx: Context,
        callId: String,
        callerDisplay: String?,
        autoAnswer: Boolean,
    ): Intent = Intent(ctx, CallActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or
            Intent.FLAG_ACTIVITY_CLEAR_TOP or
            Intent.FLAG_ACTIVITY_SINGLE_TOP
        putExtra(CallActivity.EXTRA_CALL_ID, callId)
        putExtra(CallActivity.EXTRA_CALLER_ID, callerDisplay.orEmpty())
        putExtra(CallActivity.EXTRA_AUTO_ANSWER, autoAnswer)
    }

    private fun isLockedOrScreenOff(ctx: Context): Boolean {
        val keyguard = ctx.getSystemService(KeyguardManager::class.java)
        val power = ctx.getSystemService(PowerManager::class.java)
        return keyguard?.isKeyguardLocked == true || power?.isInteractive == false
    }

    private fun createChannels(manager: NotificationManager) {
        val incoming = NotificationChannel(
            INCOMING_CHANNEL_ID,
            "Appels entrants",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Bannière des appels entrants"
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            // La sonnerie est jouée par l'appli : pas de son de notification en plus.
            setSound(null, null)
            enableVibration(false)
        }
        val ongoing = NotificationChannel(
            ONGOING_CHANNEL_ID,
            "Appel en cours",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Appel en cours"
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(incoming)
        manager.createNotificationChannel(ongoing)
    }

    private const val REQ_FULL_SCREEN = 3001
    private const val REQ_ANSWER = 3002
    private const val REQ_OPEN_APP = 3003
}
