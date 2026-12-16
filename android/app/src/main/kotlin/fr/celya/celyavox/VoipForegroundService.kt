package fr.celya.celyavox

import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.util.Log

/**
 * Service de premier plan (type phoneCall) pendant un appel déclaré à Android
 * (TelecomCalls) : il garde l'appel actif en arrière-plan et porte la notification
 * d'appel CallStyle (pastille d'appel dans la barre d'état).
 *
 * Si Android refuse de le démarrer (ex. app en arrière-plan sans exemption), la
 * notification est publiée directement (CallNotification.post*).
 */
class VoipForegroundService : Service() {

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val callId = intent?.getStringExtra(EXTRA_CALL_ID).orEmpty()
        val callerId = intent?.getStringExtra(EXTRA_CALLER_ID)
        val kind = intent?.getStringExtra(EXTRA_KIND) ?: KIND_ONGOING
        val connected = intent?.getBooleanExtra(EXTRA_CONNECTED, false) ?: false
        val notification = if (kind == KIND_INCOMING) {
            CallNotification.buildIncoming(this, callId, callerId)
        } else {
            CallNotification.buildOngoing(this, callId, callerId, connected)
        }
        try {
            startForeground(
                CallNotification.NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
            )
            isRunning = true
            Log.i(TAG, "Foreground call service started ($kind) callId=$callId")
        } catch (e: Exception) {
            Log.e(TAG, "startForeground refused; posting notification directly", e)
            postFallback(this, kind, callId, callerId, connected)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        isRunning = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        Log.i(TAG, "Foreground call service stopped")
        super.onDestroy()
    }

    companion object {
        private const val TAG = "VoipForegroundService"
        private const val EXTRA_CALL_ID = "callId"
        private const val EXTRA_CALLER_ID = "callerId"
        private const val EXTRA_KIND = "kind"
        private const val EXTRA_CONNECTED = "connected"
        private const val KIND_INCOMING = "incoming"
        private const val KIND_ONGOING = "ongoing"

        @Volatile private var isRunning = false

        fun showIncoming(ctx: Context, callId: String, callerId: String?) {
            show(ctx, KIND_INCOMING, callId, callerId, connected = false)
        }

        fun showOngoing(ctx: Context, callId: String, callerId: String?, connected: Boolean) {
            show(ctx, KIND_ONGOING, callId, callerId, connected)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, VoipForegroundService::class.java))
            CallNotification.cancel(context)
        }

        private fun show(ctx: Context, kind: String, callId: String, callerId: String?, connected: Boolean) {
            if (isRunning) {
                // Service déjà au premier plan : on met simplement sa notification à jour.
                val notification = if (kind == KIND_INCOMING) {
                    CallNotification.buildIncoming(ctx, callId, callerId)
                } else {
                    CallNotification.buildOngoing(ctx, callId, callerId, connected)
                }
                try {
                    ctx.getSystemService(NotificationManager::class.java)
                        ?.notify(CallNotification.NOTIFICATION_ID, notification)
                } catch (e: Exception) {
                    Log.e(TAG, "Unable to update call notification", e)
                }
                return
            }
            val intent = Intent(ctx, VoipForegroundService::class.java).apply {
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER_ID, callerId)
                putExtra(EXTRA_KIND, kind)
                putExtra(EXTRA_CONNECTED, connected)
            }
            try {
                ctx.startForegroundService(intent)
            } catch (e: Exception) {
                // Ex. ForegroundServiceStartNotAllowedException (app en arrière-plan).
                Log.w(TAG, "Foreground call service not allowed; posting notification directly", e)
                postFallback(ctx, kind, callId, callerId, connected)
            }
        }

        private fun postFallback(ctx: Context, kind: String, callId: String, callerId: String?, connected: Boolean) {
            if (kind == KIND_INCOMING) {
                CallNotification.postIncoming(ctx, callId, callerId)
            } else {
                CallNotification.postOngoingFallback(ctx, callId, callerId, connected)
            }
        }
    }
}
