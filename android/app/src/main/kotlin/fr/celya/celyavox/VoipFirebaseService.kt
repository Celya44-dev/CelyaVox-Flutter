package fr.celya.celyavox

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import com.celya.voip.provisioning.ProvisioningManager
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

private const val TAG = "VoipFirebaseService"

class VoipFirebaseService : FirebaseMessagingService() {

    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        val wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "voip:fcm_message_wake_lock"
        ).apply {
            setReferenceCounted(false)
            acquire(10000) // 10s max pour traiter le message
        }

        try {
            val data = remoteMessage.data
            if (data.isEmpty()) {
                Log.w(TAG, "Received FCM message without data")
                return
            }

            val type = data["type"] ?: "unknown"
            // Identifiant d'appel du SERVEUR (pas le numéro d'appel PJSIP 0..3).
            // Le serveur le recopie dans l'en-tête X-Push-Call-Id de l'INVITE, ce qui
            // permet de relier le push à l'appel SIP (voir matchInvite).
            val pushCallId = data["callId"] ?: ""
            val callerId = data["callerId"] ?: ""
            Log.i(TAG, "FCM push received: type=$type pushCallId=$pushCallId callerId=$callerId")
            // Diagnostic de latence : sentTime = heure d'envoi côté serveurs FCM.
            // originalPriority=HIGH mais priority=NORMAL → FCM a déclassé le push
            // (ex. pushs "high" qui n'aboutissent pas à une notification visible).
            val latencyMs = System.currentTimeMillis() - remoteMessage.sentTime
            Log.i(
                TAG,
                "FCM push latency=${latencyMs}ms " +
                    "priority=${priorityName(remoteMessage.priority)} " +
                    "originalPriority=${priorityName(remoteMessage.originalPriority)} " +
                    "messageId=${remoteMessage.messageId} ttl=${remoteMessage.ttl}s"
            )
            // Délai total depuis le serveur SIP : "timestamp" du push (secondes ou millisecondes).
            data["timestamp"]?.toLongOrNull()?.let { ts ->
                val serverMs = if (ts < 100_000_000_000L) ts * 1000 else ts
                val beforeFcmMs = remoteMessage.sentTime - serverMs
                Log.i(
                    TAG,
                    "FCM push end-to-end=${System.currentTimeMillis() - serverMs}ms " +
                        "(serveur→FCM=${beforeFcmMs}ms, FCM→téléphone=${latencyMs}ms)"
                )
            }

            // Mark that app was woken up by FCM push
            VoipFirebaseService.setFcmWakeup(true)

            if (type == "incoming_call") {
                if (isAppInForeground()) {
                    Log.i(TAG, "App in foreground; ignoring incoming_call push and waiting for SIP invite")
                    return
                }
                handleIncomingCallPush(pushCallId, callerId)
            }
        } finally {
            try {
                wakeLock.release()
            } catch (e: Exception) {
                Log.w(TAG, "Error releasing FCM wake lock", e)
            }
        }
    }

    private fun priorityName(priority: Int): String = when (priority) {
        RemoteMessage.PRIORITY_HIGH -> "HIGH"
        RemoteMessage.PRIORITY_NORMAL -> "NORMAL"
        else -> "UNKNOWN($priority)"
    }

    private fun isAppInForeground(): Boolean {
        val activityManager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
        val running = activityManager.runningAppProcesses ?: return false
        val current = running.firstOrNull { it.processName == packageName } ?: return false
        return current.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND ||
            current.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
    }

    private fun handleIncomingCallPush(pushCallId: String, callerId: String) {
        logPowerState()
        // Veille profonde (Doze) : sans wakelock, le CPU se rendort dès la fin de
        // onMessageReceived, avant que l'enregistrement SIP (autre thread) et l'INVITE
        // ne soient traités ; le délai d'appel manqué (Handler) est lui aussi figé.
        // Le wakelock est tenu jusqu'à l'INVITE ou l'expiration du délai.
        VoipFirebaseService.holdPushWakeLock(applicationContext, MISSED_CALL_DELAY_MS + 5_000L)
        // Mémorise le push : l'INVITE correspondant l'annulera (matchInvite).
        VoipFirebaseService.registerPendingPush(pushCallId, callerId)
        registerSipInBackground()
        // Aucune notification à la réception du push : l'appel est présenté à l'arrivée de
        // l'INVITE. Si l'INVITE n'arrive jamais (appelant qui raccroche avant, réseau...),
        // l'appel est signalé comme manqué. L'INVITE correspondant annule ce délai
        // (cancelInviteWaitFallback) ; un appel non décroché est alors signalé par callEnded.
        scheduleMissedCallIfNoInvite(callerId)
    }

    /** Diagnostic veille : Doze, exemption batterie, bucket de mise en veille de l'app. */
    private fun logPowerState() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val bucket = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                (getSystemService(Context.USAGE_STATS_SERVICE) as? android.app.usage.UsageStatsManager)
                    ?.appStandbyBucket?.toString() ?: "?"
            } else {
                "n/a"
            }
            Log.i(
                TAG,
                "Power state at push: deviceIdle=${pm.isDeviceIdleMode} " +
                    "lightIdle=${if (Build.VERSION.SDK_INT >= 33) pm.isDeviceLightIdleMode else "n/a"} " +
                    "interactive=${pm.isInteractive} " +
                    "ignoringBatteryOptim=${pm.isIgnoringBatteryOptimizations(packageName)} " +
                    "standbyBucket=$bucket"
            )
        } catch (e: Exception) {
            Log.w(TAG, "Unable to read power state", e)
        }
    }

    private fun scheduleMissedCallIfNoInvite(callerId: String) {
        val context = applicationContext
        val runnable = Runnable {
            // Un appel en cours (ex. INVITE arrivé mais non relié au push) : pas d'appel manqué.
            if (PjsipEngine.instance.activeCallCount() > 0) {
                Log.i(TAG, "No matching INVITE, but a call is in progress; no missed call notification")
                return@Runnable
            }
            Log.w(TAG, "No INVITE for push after ${MISSED_CALL_DELAY_MS}ms; showing missed call notification")
            VoipFirebaseService.showCancelledCallNotification(context, "", callerId)
        }
        VoipFirebaseService.scheduleInviteWaitFallback(runnable, MISSED_CALL_DELAY_MS)
    }

    companion object {
        const val ACTION_FCM_TOKEN = "fr.celya.celyavox.FCM_TOKEN"
        const val EXTRA_TOKEN = "token"
        private const val INCOMING_CALL_CHANNEL_ID = "voip_call_channel"
        /** Ancienne notification "Appel recu" (plus affichée) : encore retirée par sécurité. */
        private const val INCOMING_CALL_NOTIFICATION_ID = 2101
        private const val CANCELLED_CALL_NOTIFICATION_ID = 2102
        /** Sans INVITE après ce délai, l'appel annoncé par push est signalé comme manqué. */
        private const val MISSED_CALL_DELAY_MS = 15_000L
        private const val TAG = "VoipFirebaseService"
        private val fallbackHandler = Handler(Looper.getMainLooper())
        @Volatile var fallbackRunnable: Runnable? = null
        @Volatile private var isWakeupFromFcmPush = false

        /** Délai pendant lequel un INVITE peut encore être relié au push. */
        private const val PUSH_MATCH_WINDOW_MS = 15_000L

        /** Push "incoming_call" reçu, en attente de son INVITE SIP. */
        private data class PendingPush(
            val pushCallId: String,
            val callerNumber: String,
            val receivedAtMs: Long,
        )

        @Volatile private var pendingPush: PendingPush? = null

        /** true tant qu'un push attend son INVITE (et n'a pas expiré). */
        val isWaitingForInvite: Boolean
            get() {
                val p = pendingPush ?: return false
                if (System.currentTimeMillis() - p.receivedAtMs > PUSH_MATCH_WINDOW_MS) {
                    pendingPush = null
                    return false
                }
                return true
            }

        @JvmStatic
        fun registerPendingPush(pushCallId: String, callerId: String) {
            pendingPush = PendingPush(
                pushCallId = pushCallId.trim(),
                callerNumber = CallerNumbers.digits(callerId),
                receivedAtMs = System.currentTimeMillis(),
            )
            Log.i(TAG, "Pending push registered: $pendingPush")
        }

        /**
         * Indique si cet INVITE correspond au push en attente (et le consomme si oui).
         * 1. X-Push-Call-Id de l'INVITE égal au callId du push : même appel.
         * 2. Sinon (identifiant absent ou différent) : comparaison du numéro de l'appelant,
         *    dans la fenêtre de 15 s. Si l'un des numéros est inconnu, on accepte.
         */
        @JvmStatic
        fun matchInvite(invitePushCallId: String?, inviteCallerNumber: String?): Boolean {
            if (!isWaitingForInvite) return false
            val p = pendingPush ?: return false
            val headerId = invitePushCallId?.trim().orEmpty()
            // Identifiant égal : même appel. Sinon (absent, ou différent car le serveur de
            // push et le PBX ne génèrent pas le même identifiant), on compare le numéro de
            // l'appelant : l'app ne gère qu'un appel à la fois, et un INVITE non relié au push
            // déclencherait à tort la notification d'appel manqué (même règle que sur iOS).
            val sameId = headerId.isNotEmpty() && headerId == p.pushCallId
            val matched = sameId ||
                CallerNumbers.match(p.callerNumber, inviteCallerNumber.orEmpty(), acceptIfUnknown = true)
            if (!sameId && headerId.isNotEmpty() && p.pushCallId.isNotEmpty()) {
                Log.w(TAG, "matchInvite: X-Push-Call-Id $headerId differs from push callId ${p.pushCallId}")
            }
            Log.i(
                TAG,
                "matchInvite: header=$headerId number=$inviteCallerNumber vs push=$p -> matched=$matched"
            )
            if (matched) pendingPush = null
            return matched
        }

        @JvmStatic
        fun setFcmWakeup(value: Boolean) {
            isWakeupFromFcmPush = value
        }

        @JvmStatic
        fun consumeFcmWakeup(): Boolean {
            val value = isWakeupFromFcmPush
            isWakeupFromFcmPush = false
            return value
        }

        @JvmStatic
        fun cancelInviteWaitFallback() {
            fallbackRunnable?.let { fallbackHandler.removeCallbacks(it) }
            fallbackRunnable = null
            pendingPush = null
            releasePushWakeLock("invite received")
        }

        /** Wakelock tenu entre le push et l'INVITE (voir handleIncomingCallPush). */
        private var pushWakeLock: PowerManager.WakeLock? = null

        @JvmStatic
        @Synchronized
        fun holdPushWakeLock(context: Context, timeoutMs: Long) {
            try {
                pushWakeLock?.takeIf { it.isHeld }?.release()
                val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                pushWakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "celyavox:push_invite_wait"
                ).apply {
                    setReferenceCounted(false)
                    acquire(timeoutMs)
                }
                Log.i(TAG, "Push wake lock held for ${timeoutMs}ms")
            } catch (e: Exception) {
                Log.w(TAG, "Unable to hold push wake lock", e)
            }
        }

        @JvmStatic
        @Synchronized
        fun releasePushWakeLock(reason: String) {
            val lock = pushWakeLock ?: return
            pushWakeLock = null
            try {
                if (lock.isHeld) {
                    lock.release()
                    Log.i(TAG, "Push wake lock released ($reason)")
                }
            } catch (e: Exception) {
                Log.w(TAG, "Error releasing push wake lock", e)
            }
        }

        @JvmStatic
        fun scheduleInviteWaitFallback(runnable: Runnable, delayMs: Long) {
            fallbackRunnable?.let { fallbackHandler.removeCallbacks(it) }
            // Une fois exécuté, le fallback doit être oublié : sinon fallbackRunnable reste
            // non-null pour toute la vie du process et les pushs suivants sont ignorés
            // ("Fallback already scheduled; skipping duplicate").
            lateinit var wrapped: Runnable
            wrapped = Runnable {
                if (fallbackRunnable === wrapped) fallbackRunnable = null
                try {
                    runnable.run()
                } finally {
                    releasePushWakeLock("no invite timeout")
                }
            }
            fallbackRunnable = wrapped
            fallbackHandler.postDelayed(wrapped, delayMs)
        }

        @JvmStatic
        fun cancelSimpleIncomingNotification(context: Context) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(INCOMING_CALL_NOTIFICATION_ID)
            Log.i(TAG, "Simple incoming call notification cancelled")
        }

        @JvmStatic
        fun showCancelledCallNotification(context: Context, message: String, callerId: String = "") {
            
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                INCOMING_CALL_CHANNEL_ID,
                "VoIP Calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Incoming VoIP calls"
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            manager.createNotificationChannel(channel)
            
            val contentIntent = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                    putExtra("navigate_to_call_history", true)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            )

            val title = "Appel reçu en absence"
            val notification = NotificationCompat.Builder(context, INCOMING_CALL_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(callerId.ifEmpty { "L'appel a été annulé" })
                .setSmallIcon(android.R.drawable.sym_call_missed)
                .setContentIntent(contentIntent)
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_CALL)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .build()

            manager.notify(CANCELLED_CALL_NOTIFICATION_ID, notification)
        }
    }

    private fun registerSipInBackground() {
        Thread {
            try {
                val manager = ProvisioningManager(applicationContext)
                val username = manager.getSipUsername()
                val password = manager.getSipPassword()
                val domain = manager.getSipDomain()
                val proxy = manager.getSipProxy() ?: ""
                if (username.isNullOrBlank() || password.isNullOrBlank() || domain.isNullOrBlank()) {
                    Log.w(TAG, "Skipping SIP register: missing provisioning data")
                    return@Thread
                }
                // Process démarré par le push (pas de MainActivity) : sans VoipEngine,
                // personne ne traite l'événement natif "incoming_call".
                if (!PjsipEngine.instance.hasCallback()) {
                    Log.i(TAG, "No VoipEngine attached; creating headless engine for incoming call")
                    VoipEngine().initialize(applicationContext)
                }
                // Enregistrement temporaire : unregister automatique une fois l'appel terminé
                // (ou après un délai si aucun appel n'arrive) tant que l'app reste en arrière-plan.
                val ok = PjsipEngine.instance.registerForIncomingPush(username, password, domain, proxy)
                Log.i(TAG, "SIP register triggered from push: $ok")
            } catch (e: Exception) {
                Log.e(TAG, "Failed to register SIP from push", e)
            }
        }.start()
    }

    override fun onNewToken(token: String) {
        Log.i(TAG, "FCM token refreshed: $token")
        FcmTokenStore.saveToken(this, token)
        val intent = android.content.Intent(ACTION_FCM_TOKEN).apply {
            putExtra(EXTRA_TOKEN, token)
        }
        sendBroadcast(intent)
    }
}

/** Comparaison des numéros d'appelant entre le push et l'INVITE. */
object CallerNumbers {
    /** Garde uniquement les chiffres : "Jean (+33 6 12 34 56 78)" -> "33612345678". */
    fun digits(value: String?): String = value.orEmpty().filter { it.isDigit() }

    /**
     * Même numéro ? Égalité stricte, ou mêmes 9 derniers chiffres pour les numéros
     * longs (+33 6… et 06… désignent le même numéro).
     */
    fun match(a: String?, b: String?, acceptIfUnknown: Boolean): Boolean {
        val da = digits(a)
        val db = digits(b)
        if (da.isEmpty() || db.isEmpty()) return acceptIfUnknown
        if (da == db) return true
        return da.length >= 9 && db.length >= 9 && da.takeLast(9) == db.takeLast(9)
    }
}
