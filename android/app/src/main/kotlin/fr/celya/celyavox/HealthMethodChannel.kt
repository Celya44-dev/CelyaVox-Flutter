package fr.celya.celyavox

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Canal "celyavox/health" : écran « État de l'application ».
 * Renvoie uniquement des valeurs brutes ; les règles vert/orange/rouge sont côté Flutter.
 * Rien n'est envoyé au serveur.
 */
class HealthMethodChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL)
    private val ctx: Context = activity.applicationContext

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getHealthSnapshot" -> result.success(snapshot())
                "getCallQualityHistory" -> result.success(CallQualityStore.list(ctx))
                "forceRegister" -> forceRegister(result)
                "dumpNativeLogs" -> dumpNativeLogs(result)
                "openHealthSetting" -> {
                    val action = call.argument<String>("action").orEmpty()
                    result.success(openSetting(action))
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Health call failed: ${call.method}", e)
            result.error("health_error", e.message, null)
        }
    }

    /**
     * Copie le journal Android (logcat) de l'app dans le cache et renvoie son chemin.
     * Une app ne lit que ses propres logs, y compris ceux des process précédents
     * (ex. process réveillé par un push) tant qu'ils sont dans le tampon système.
     */
    private fun dumpNativeLogs(result: MethodChannel.Result) {
        Thread {
            val outcome = try {
                val file = java.io.File(ctx.cacheDir, "celyavox_logcat.txt")
                val process = ProcessBuilder(
                    "logcat", "-d", "-v", "threadtime", "-b", "main,system,crash"
                )
                    .redirectErrorStream(true)
                    .redirectOutput(file)
                    .start()
                if (!process.waitFor(10, java.util.concurrent.TimeUnit.SECONDS)) {
                    process.destroy()
                }
                Result.success(file.absolutePath)
            } catch (e: Exception) {
                Log.e(TAG, "logcat dump failed", e)
                Result.failure(e)
            }
            activity.runOnUiThread {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("logcat_error", it.message, null) },
                )
            }
        }.start()
    }

    // ----------------------------------------------------------- lecture

    private fun snapshot(): Map<String, Any?> = mapOf(
        "platform" to "android",
        "device" to device(),
        "reception" to reception(),
        "audio" to audio(),
        "network" to network(),
    )

    private fun device(): Map<String, Any?> {
        val pkg = try {
            ctx.packageManager.getPackageInfo(ctx.packageName, 0)
        } catch (e: Exception) {
            null
        }
        val build = if (pkg == null) null else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pkg.longVersionCode.toString()
        } else {
            @Suppress("DEPRECATION")
            pkg.versionCode.toString()
        }
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "osVersion" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "appVersion" to pkg?.versionName,
            "appBuild" to build,
        )
    }

    private fun reception(): Map<String, Any?> {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager?
        val channelImportance = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm?.getNotificationChannel(CALL_CHANNEL_ID)?.importance
        } else {
            null
        }
        val fullScreen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            nm?.canUseFullScreenIntent()
        } else {
            null
        }
        val role = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = ctx.getSystemService(RoleManager::class.java)
            when {
                rm == null || !rm.isRoleAvailable(ROLE_SELF_MANAGED_CALLS) -> "unavailable"
                rm.isRoleHeld(ROLE_SELF_MANAGED_CALLS) -> "held"
                else -> "not_held"
            }
        } else {
            null
        }
        val backgroundRestricted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            BatteryReliability.isBackgroundRestricted(ctx)
        } else {
            null
        }
        return mapOf(
            "playServicesStatus" to playServicesStatus(),
            "pushTokenPresent" to !FcmTokenStore.getToken(ctx).isNullOrBlank(),
            "notificationsEnabled" to NotificationManagerCompat.from(ctx).areNotificationsEnabled(),
            "callChannelImportance" to channelImportance,
            "fullScreenIntentAllowed" to fullScreen,
            "canDrawOverlays" to (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(ctx)),
            "selfManagedRole" to role,
            "ignoringBatteryOptimizations" to BatteryReliability.isIgnoringOptimizations(ctx),
            "backgroundRestricted" to backgroundRestricted,
            "oemBrand" to BatteryReliability.oemName(),
            "oemStepDone" to BatteryReliability.isOemStepDone(ctx),
        )
    }

    private fun audio(): Map<String, Any?> = RingerPolicy.describe(ctx) + mapOf(
        "micGranted" to granted(Manifest.permission.RECORD_AUDIO),
        "readPhoneStateGranted" to granted(Manifest.permission.READ_PHONE_STATE),
        "callPhoneGranted" to granted(Manifest.permission.CALL_PHONE),
    )

    private fun network(): Map<String, Any?> {
        val airplane = Settings.Global.getInt(ctx.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager?
        val caps = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            cm?.getNetworkCapabilities(cm.activeNetwork)
        } else {
            null
        }
        val transport = when {
            caps == null -> "none"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
        val dataSaver = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && cm != null) {
            cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
        } else {
            null
        }
        return mapOf(
            "airplaneMode" to airplane,
            "transport" to transport,
            "validated" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true),
            "vpn" to (caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true),
            "dataSaver" to dataSaver,
        )
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(ctx, permission) == PackageManager.PERMISSION_GRANTED

    /**
     * Code GoogleApiAvailability (0 = SUCCESS), ou -1 si la bibliothèque est absente.
     * Appel par réflexion : pas de dépendance directe à play-services-base.
     */
    private fun playServicesStatus(): Int {
        return try {
            val cls = Class.forName("com.google.android.gms.common.GoogleApiAvailability")
            val instance = cls.getMethod("getInstance").invoke(null)
            cls.getMethod("isGooglePlayServicesAvailable", Context::class.java)
                .invoke(instance, ctx) as Int
        } catch (e: Exception) {
            Log.w(TAG, "GoogleApiAvailability unavailable: ${e.message}")
            -1
        }
    }

    // ------------------------------------------------------ test réseau

    /**
     * Envoie un vrai REGISTER (compte réutilisé : pjsua_acc_set_registration).
     * Le résultat arrive par l'évènement "registration", chronométré côté Flutter.
     */
    private fun forceRegister(result: MethodChannel.Result) {
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        Thread {
            val ok = try {
                val manager = com.celya.voip.provisioning.ProvisioningManager(ctx)
                val username = manager.getSipUsername()
                val password = manager.getSipPassword()
                val domain = manager.getSipDomain()
                val proxy = manager.getSipProxy() ?: ""
                if (username.isNullOrBlank() || password.isNullOrBlank() || domain.isNullOrBlank()) {
                    false
                } else {
                    PjsipEngine.instance.register(username, password, domain, proxy)
                }
            } catch (e: Exception) {
                Log.w(TAG, "forceRegister failed: ${e.message}")
                false
            }
            main.post { result.success(ok) }
        }.start()
    }

    // ------------------------------------------------------- correction

    private fun openSetting(action: String): Boolean {
        Log.i(TAG, "openHealthSetting action=$action")
        val pkg = ctx.packageName
        val intent: Intent? = when (action) {
            "notifications" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
            } else {
                null
            }
            "call_channel" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, CALL_CHANNEL_ID)
            } else {
                null
            }
            "full_screen" -> Intent(activity, FullScreenIntentSettingsActivity::class.java)
            "overlay" -> Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION)
                .setData(Uri.fromParts("package", pkg, null))
            "role" -> Intent(activity, RoleRequestActivity::class.java)
            "battery" -> {
                BatteryReliability.requestStandardExemption(activity)
                return true
            }
            "oem" -> {
                BatteryReliability.openOemSettings(activity)
                return true
            }
            else -> null
        }
        if (intent != null) {
            try {
                activity.startActivity(intent)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "Cannot open $action: ${e.message}")
            }
        }
        // Repli : fiche de l'application (permissions, batterie, notifications).
        BatteryReliability.openAppDetails(activity)
        return true
    }

    companion object {
        private const val TAG = "HealthMethodChannel"
        private const val CHANNEL = "celyavox/health"
        private const val CALL_CHANNEL_ID = "voip_call_channel"
        private const val ROLE_SELF_MANAGED_CALLS = "android.app.role.SELF_MANAGED_CALLS"
    }
}
