package fr.celya.celyavox

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.util.Log

/**
 * Routage audio des appels (écouteur / haut-parleur / casque Bluetooth).
 *
 * La sonnerie passe par le profil média (A2DP) et arrive donc dans les oreillettes, mais l'audio
 * d'un appel (MODE_IN_COMMUNICATION) a besoin du profil appel (SCO/HFP ou LE Audio) : sans
 * sélection explicite, Android le laisse sur le téléphone. On choisit donc la sortie nous-mêmes :
 *  - API 31+ : setCommunicationDevice()
 *  - avant : startBluetoothSco() / isSpeakerphoneOn
 * Le mode MODE_IN_COMMUNICATION doit être positionné AVANT d'appeler ces méthodes.
 */
object CallAudioRouter {
    private const val TAG = "CallAudioRouter"

    private fun audioManager(ctx: Context) =
        ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun isBluetoothCallDevice(type: Int): Boolean =
        type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                type == AudioDeviceInfo.TYPE_BLE_HEADSET)

    /** Un casque Bluetooth capable de transporter un appel (HFP / LE Audio) est-il connecté ? */
    fun isBluetoothCallDeviceAvailable(ctx: Context): Boolean {
        val am = audioManager(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return am.availableCommunicationDevices.any { isBluetoothCallDevice(it.type) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            return am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                .any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
        }
        @Suppress("DEPRECATION")
        return am.isBluetoothScoAvailableOffCall
    }

    /** Route par défaut au début d'un appel : casque Bluetooth s'il y en a un, sinon écouteur. */
    fun routeDefault(ctx: Context) {
        if (isBluetoothCallDeviceAvailable(ctx)) {
            routeToBluetooth(ctx)
        } else {
            routeToEarpiece(ctx)
        }
    }

    fun routeToBluetooth(ctx: Context): Boolean {
        val am = audioManager(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val device = am.availableCommunicationDevices.firstOrNull { isBluetoothCallDevice(it.type) }
            if (device == null) {
                Log.w(TAG, "routeToBluetooth: no Bluetooth communication device")
                return false
            }
            val ok = am.setCommunicationDevice(device)
            Log.i(TAG, "routeToBluetooth: ${device.productName} (type=${device.type}) ok=$ok")
            return ok
        }
        @Suppress("DEPRECATION")
        run {
            am.isSpeakerphoneOn = false
            am.startBluetoothSco()
            am.isBluetoothScoOn = true
        }
        Log.i(TAG, "routeToBluetooth: SCO started (legacy)")
        return true
    }

    fun routeToSpeaker(ctx: Context): Boolean {
        val am = audioManager(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val device = am.availableCommunicationDevices
                .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            if (device != null) {
                val ok = am.setCommunicationDevice(device)
                Log.i(TAG, "routeToSpeaker ok=$ok")
                return ok
            }
        }
        @Suppress("DEPRECATION")
        run {
            if (am.isBluetoothScoOn) {
                am.stopBluetoothSco()
                am.isBluetoothScoOn = false
            }
            am.isSpeakerphoneOn = true
        }
        Log.i(TAG, "routeToSpeaker (legacy)")
        return true
    }

    fun routeToEarpiece(ctx: Context): Boolean {
        val am = audioManager(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val device = am.availableCommunicationDevices
                .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
            if (device != null) {
                val ok = am.setCommunicationDevice(device)
                Log.i(TAG, "routeToEarpiece ok=$ok")
                return ok
            }
            am.clearCommunicationDevice()
            return true
        }
        @Suppress("DEPRECATION")
        run {
            if (am.isBluetoothScoOn) {
                am.stopBluetoothSco()
                am.isBluetoothScoOn = false
            }
            am.isSpeakerphoneOn = false
        }
        Log.i(TAG, "routeToEarpiece (legacy)")
        return true
    }

    /** Fin d'appel : rend la main au routage système. */
    fun release(ctx: Context) {
        val am = audioManager(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            am.clearCommunicationDevice()
        }
        @Suppress("DEPRECATION")
        run {
            if (am.isBluetoothScoOn) {
                am.stopBluetoothSco()
                am.isBluetoothScoOn = false
            }
        }
        Log.i(TAG, "release")
    }
}
