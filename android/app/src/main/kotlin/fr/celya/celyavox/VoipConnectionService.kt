package fr.celya.celyavox

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.telecom.Connection
import android.telecom.ConnectionRequest
import android.telecom.ConnectionService
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.util.Log
import java.util.concurrent.ConcurrentHashMap

class VoipConnectionService : ConnectionService() {

    private val engine = PjsipEngine.instance

    override fun onCreateIncomingConnection(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest
    ): Connection {
        if (!isSupportedSdk()) {
            return failedConnection(DisconnectCause.ERROR)
        }
        if (!isOurAccount(request.accountHandle)) {
            return failedConnection(DisconnectCause.ERROR)
        }
        val callId = request.extras?.getString(EXTRA_CALL_ID)
        val callerId = request.extras?.getString(EXTRA_CALLER_ID)
        val callerNumber = request.extras?.getString(EXTRA_CALLER_NUMBER)
        val connection = createManagedConnection(callId, callerId, callerNumber, incoming = true)
        // L'écran Flutter a pu lancer sa sonnerie avant la création de la connexion :
        // une seule sonnerie, celle de la connexion.
        VoipEngine.stopIncomingRingtone()
        connection.markRinging()
        registerConnection(callId, connection)
        return connection
    }

    override fun onCreateOutgoingConnection(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest
    ): Connection {
        if (!isSupportedSdk()) {
            return failedConnection(DisconnectCause.ERROR)
        }
        if (!isOurAccount(request.accountHandle)) {
            return failedConnection(DisconnectCause.ERROR)
        }
        val callId = request.extras?.getString(EXTRA_CALL_ID)
        val connection = createManagedConnection(callId, null, null, incoming = false)
        connection.markDialing()
        registerConnection(callId, connection)
        return connection
    }

    override fun onCreateOutgoingConnectionFailed(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest
    ) {
        super.onCreateOutgoingConnectionFailed(connectionManagerPhoneAccount, request)
        Log.w(TAG, "Outgoing connection failed for request: ${request.extras}")
    }

    override fun onCreateIncomingConnectionFailed(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest
    ) {
        super.onCreateIncomingConnectionFailed(connectionManagerPhoneAccount, request)
        Log.w(TAG, "Incoming connection failed for request: ${request.extras}")
        // Android refuse l'appel (ex. un appel GSM déjà en cours) : on présente quand même
        // l'appel avec l'écran d'appel de l'appli, comme sans Telecom.
        val callId = request.extras?.getString(EXTRA_CALL_ID).orEmpty()
        if (callId.isBlank()) return
        try {
            startActivity(
                Intent(applicationContext, CallActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                    putExtra(CallActivity.EXTRA_CALL_ID, callId)
                    putExtra(CallActivity.EXTRA_CALLER_ID, request.extras?.getString(EXTRA_CALLER_ID).orEmpty())
                }
            )
        } catch (e: Exception) {
            Log.w(TAG, "Unable to launch CallActivity after Telecom refusal", e)
        }
    }

    private fun failedConnection(code: Int): Connection {
        return Connection.createFailedConnection(DisconnectCause(code))
    }

    private fun createManagedConnection(
        callId: String?,
        callerId: String?,
        callerNumber: String?,
        incoming: Boolean,
    ): VoipConnection {
        return object : VoipConnection(
            applicationContext,
            callId = callId,
            callerId = callerId,
            callerNumber = callerNumber,
        ) {
            // Décroché depuis le système (ex. Android Auto, bouton du casque Bluetooth).
            override fun onAnswer() {
                val id = callId ?: ""
                Log.i(TAG, "ConnectionService onAnswer callId=$id")
                // Audio préparé (mode communication, routage) AVANT que PJSIP ouvre le micro.
                super.onAnswer()
                val ok = engine.acceptCall(id)
                Log.i(TAG, "ConnectionService onAnswer acceptCall result callId=$id ok=$ok")
            }

            // Refusé depuis le système (ex. Android Auto).
            override fun onReject() {
                engine.hangupCall(callId ?: "")
                CallNotification.cancel(applicationContext)
                super.onReject()
                unregisterConnection(callId)
            }

            override fun onDisconnect() {
                engine.hangupCall(callId ?: "")
                super.onDisconnect()
                unregisterConnection(callId)
            }

            override fun onAbort() {
                engine.hangupCall(callId ?: "")
                super.onAbort()
                unregisterConnection(callId)
            }
        }
    }

    private fun isSupportedSdk(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    private fun isOurAccount(handle: PhoneAccountHandle?): Boolean {
        return handle?.id == PHONE_ACCOUNT_ID
    }

    companion object {
        private const val TAG = "VoipConnectionService"
        private const val PHONE_ACCOUNT_LABEL = "CelyaVox"
        const val PHONE_ACCOUNT_ID = "voip-self-managed"
        const val EXTRA_CALL_ID = "callId"
        const val EXTRA_CALLER_ID = "callerId"
        const val EXTRA_CALLER_NUMBER = "callerNumber"

        private val connections = ConcurrentHashMap<String, VoipConnection>()

        fun registerSelfManaged(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                return false
            }
            if (!canManageOwnCalls(context)) {
                Log.w(TAG, "MANAGE_OWN_CALLS not granted; PhoneAccount not registered")
                return false
            }
            val telecomManager = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val handle = PhoneAccountHandle(
                ComponentName(context, VoipConnectionService::class.java),
                PHONE_ACCOUNT_ID
            )
            val account = PhoneAccount.builder(handle, PHONE_ACCOUNT_LABEL)
                .setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)
                .setSupportedUriSchemes(listOf(PhoneAccount.SCHEME_SIP, PhoneAccount.SCHEME_TEL))
                .build()
            return try {
                telecomManager.registerPhoneAccount(account)
                true
            } catch (sec: SecurityException) {
                // Devices will throw if MANAGE_OWN_CALLS/role not granted; avoid crashing app.
                Log.e(TAG, "Failed to register PhoneAccount (missing permission/role)", sec)
                false
            }
        }

        fun unregisterSelfManaged(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
            val telecomManager = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val handle = PhoneAccountHandle(
                ComponentName(context, VoipConnectionService::class.java),
                PHONE_ACCOUNT_ID
            )
            telecomManager.unregisterPhoneAccount(handle)
            Log.i(TAG, "Unregistered self-managed PhoneAccount: ${handle.id}")
        }

        fun startIncomingCall(
            context: Context,
            callId: String,
            callerId: String?,
            callerNumber: String? = null,
        ): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                return false
            }
            if (!canManageOwnCalls(context)) {
                Log.w(TAG, "Skipping Telecom incoming call: MANAGE_OWN_CALLS not granted")
                return false
            }
            val telecomManager = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val handle = PhoneAccountHandle(
                ComponentName(context, VoipConnectionService::class.java),
                PHONE_ACCOUNT_ID
            )
            val extras = android.os.Bundle().apply {
                putString(EXTRA_CALL_ID, callId)
                putString(EXTRA_CALLER_ID, callerId)
                putString(EXTRA_CALLER_NUMBER, callerNumber)
            }
            return try {
                // Compte d'appel déclaré au besoin (ex. process réveillé par un push).
                if (telecomManager.getPhoneAccount(handle) == null) {
                    registerSelfManaged(context)
                }
                telecomManager.addNewIncomingCall(handle, extras)
                Log.i(TAG, "Telecom incoming call added callId=$callId")
                true
            } catch (sec: SecurityException) {
                Log.e(TAG, "PhoneAccount not registered; attempting re-register", sec)
                try {
                    if (registerSelfManaged(context)) {
                        telecomManager.addNewIncomingCall(handle, extras)
                        return true
                    }
                } catch (inner: SecurityException) {
                    Log.e(TAG, "Failed to add incoming call after re-register", inner)
                }
                false
            }
        }

        /**
         * Appels auto-gérés : seule la permission MANAGE_OWN_CALLS (accordée à l'installation)
         * est nécessaire. Il n'existe pas de rôle Android "SELF_MANAGED_CALLS".
         */
        private fun canManageOwnCalls(context: Context): Boolean =
            context.checkSelfPermission(Manifest.permission.MANAGE_OWN_CALLS) ==
                PackageManager.PERMISSION_GRANTED

        /** Une connexion Telecom sonne-t-elle pour cet appel ? (elle porte alors la sonnerie) */
        @JvmStatic
        fun isRinging(callId: String?): Boolean =
            !callId.isNullOrBlank() && connections[callId]?.isRingingNow() == true

        /** Une connexion Telecom sonne-t-elle (n'importe quel appel) ? */
        @JvmStatic
        fun isAnyRinging(): Boolean = connections.values.any { it.isRingingNow() }

        /** Coupe la sonnerie de la connexion Telecom (l'appel continue de sonner chez l'appelant). */
        @JvmStatic
        fun silenceRinging(callId: String?) {
            if (callId.isNullOrBlank()) {
                connections.values.forEach { it.stopRingingNow() }
            } else {
                connections[callId]?.stopRingingNow()
            }
        }

        fun markCallActive(context: Context, callId: String, callerDisplay: String?) {
            val connection = connections[callId]
            connection?.apply {
                onCallConnected()
                setActive()
            }
            PjsipEngine.instance.refreshAudio()
            if (connection != null) {
                CallNotification.showOngoing(context, callId, callerDisplay)
                // Décroché ailleurs (ex. Android Auto) : l'écran d'appel encore ouvert se ferme.
                context.sendBroadcast(Intent(ACTION_CALL_ANSWERED).setPackage(context.packageName))
            }
        }

        fun markCallEnded(context: Context, callId: String) {
            val connection = connections.remove(callId)
            connection?.apply {
                releaseNow()
                setDisconnected(DisconnectCause(DisconnectCause.LOCAL))
                destroy()
            }
            if (connection != null || connections.isEmpty()) {
                CallNotification.cancel(context)
            }
        }

        /** Appel décroché (diffusé à l'écran d'appel pour qu'il se ferme). */
        const val ACTION_CALL_ANSWERED = "fr.celya.celyavox.ACTION_CALL_ANSWERED"

        @JvmStatic
        fun registerConnection(callId: String?, connection: VoipConnection) {
            if (callId != null) connections[callId] = connection
        }

        @JvmStatic
        fun unregisterConnection(callId: String?) {
            if (callId != null) connections.remove(callId)
        }
    }
}
