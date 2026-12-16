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
 * Notifications d'un appel déclaré à Android (TelecomCalls).
 *
 * - Appel entrant : CallStyle "Répondre / Refuser", avec écran d'appel plein écran.
 * - Appel en cours (entrant décroché ou sortant) : CallStyle "Raccrocher", affichée par le
 *   service de premier plan VoipForegroundService (pastille d'appel dans la barre d'état).
 *
 * Si Android refuse de démarrer le service, les notifications sont publiées directement
 * (postIncoming / postOngoingFallback).
 *
 * La sonnerie n'est PAS jouée par la notification (canal silencieux) : voir IncomingRinger.
 */
object CallNotification {
    private const val TAG = "CallNotification"
    private const val INCOMING_CHANNEL_ID = "voip_incoming_call_style"
    private const val ONGOING_CHANNEL_ID = "voip_ongoing_call"
    const val NOTIFICATION_ID = 2201

    // ---- Notifications construites (service de premier plan) ----

    fun buildIncoming(ctx: Context, callId: String, callerDisplay: String?): Notification {
        createChannels(ctx)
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
        return Notification.Builder(ctx, INCOMING_CHANNEL_ID)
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
    }

    /** Appel en cours, CallStyle : réservé au service de premier plan. */
    fun buildOngoing(ctx: Context, callId: String, callerDisplay: String?, connected: Boolean): Notification {
        createChannels(ctx)
        val caller = callerDisplay?.takeIf { it.isNotBlank() } ?: "Appel en cours"
        val person = Person.Builder().setName(caller).setImportant(true).build()
        val hangUp = CallActionReceiver.pendingIntent(ctx, CallActionReceiver.ACTION_HANGUP, callId)
        return Notification.Builder(ctx, ONGOING_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(caller)
            .setContentText(if (connected) "Appel en cours" else "Appel…")
            .setStyle(Notification.CallStyle.forOngoingCall(person, hangUp))
            .setContentIntent(openAppIntent(ctx))
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setUsesChronometer(connected)
            .setWhen(System.currentTimeMillis())
            .setOngoing(true)
            .build()
    }

    // ---- Notifications publiées directement (service refusé par Android) ----

    fun postIncoming(ctx: Context, callId: String, callerDisplay: String?) {
        notify(ctx, buildIncoming(ctx, callId, callerDisplay))
    }

    /** Appel en cours sans service de premier plan : notification classique (pas CallStyle). */
    fun postOngoingFallback(ctx: Context, callId: String, callerDisplay: String?, connected: Boolean) {
        createChannels(ctx)
        val caller = callerDisplay?.takeIf { it.isNotBlank() } ?: "Appel en cours"
        val hangUp = CallActionReceiver.pendingIntent(ctx, CallActionReceiver.ACTION_HANGUP, callId)
        val notification = Notification.Builder(ctx, ONGOING_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(caller)
            .setContentText(if (connected) "Appel en cours" else "Appel…")
            .setContentIntent(openAppIntent(ctx))
            .addAction(Notification.Action.Builder(null as Icon?, "Raccrocher", hangUp).build())
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setUsesChronometer(connected)
            .setWhen(System.currentTimeMillis())
            .setOngoing(true)
            .build()
        notify(ctx, notification)
    }

    fun cancel(ctx: Context) {
        ctx.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
    }

    /**
     * Téléphone verrouillé ou écran éteint : l'écran d'appel s'ouvre directement, comme
     * avant (même si l'autorisation "plein écran" a été retirée). Téléphone déverrouillé :
     * seule la bannière d'appel s'affiche.
     */
    fun launchCallScreenIfLocked(ctx: Context, callId: String, callerDisplay: String?) {
        if (!isLockedOrScreenOff(ctx)) return
        try {
            ctx.startActivity(callActivityIntent(ctx, callId, callerDisplay, autoAnswer = false))
        } catch (e: Exception) {
            Log.w(TAG, "Unable to launch CallActivity over lock screen", e)
        }
    }

    private fun notify(ctx: Context, notification: Notification) {
        try {
            ctx.getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification)
        } catch (e: Exception) {
            Log.e(TAG, "Unable to post call notification", e)
        }
    }

    private fun openAppIntent(ctx: Context): PendingIntent = PendingIntent.getActivity(
        ctx,
        REQ_OPEN_APP,
        Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        },
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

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

    private fun createChannels(ctx: Context) {
        val manager = ctx.getSystemService(NotificationManager::class.java) ?: return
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
