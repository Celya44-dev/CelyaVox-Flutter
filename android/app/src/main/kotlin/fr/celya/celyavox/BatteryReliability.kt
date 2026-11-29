package fr.celya.celyavox

import android.app.ActivityManager
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.appcompat.app.AlertDialog

/**
 * Fiabilité de la réception des appels face aux économies de batterie, toutes marques :
 *  1. exemption Android standard (Doze / batterie adaptative) ;
 *  2. restriction d'arrière-plan posée par l'utilisateur (Android 9 à 11) ;
 *  3. réglages propres au fabricant (démarrage auto, applis en veille…), que l'API
 *     standard ne couvre pas.
 *
 * Une seule fenêtre à la fois, avec « Plus tard » (re-proposé après 7 jours).
 * Les écrans constructeurs sont ouverts par essais successifs, puis repli sur la
 * fiche de l'application : aucune déclaration <queries> n'est nécessaire.
 */
object BatteryReliability {
    private const val TAG = "BatteryReliability"
    private const val PREFS = "celyavox_battery_reliability"
    private const val KEY_STANDARD_SNOOZE = "standard_snooze_until"
    private const val KEY_BG_SNOOZE = "bg_restricted_snooze_until"
    private const val KEY_OEM_SNOOZE = "oem_snooze_until"
    private const val KEY_OEM_DONE = "oem_done"
    private const val SNOOZE_MS = 7L * 24 * 60 * 60 * 1000

    private enum class Oem { XIAOMI, HUAWEI, HONOR, OPPO, VIVO, SAMSUNG, ASUS, NOKIA, TRANSSION }

    private var currentDialog: java.lang.ref.WeakReference<AlertDialog>? = null
    private val dialogVisible: Boolean
        get() = currentDialog?.get()?.isShowing == true

    // ---------------------------------------------------------------- état

    fun isIgnoringOptimizations(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(context.packageName)
    }

    /** "Restreindre l'activité en arrière-plan" activé par l'utilisateur (Android 9+). */
    fun isBackgroundRestricted(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return am.isBackgroundRestricted
    }

    /** Marque concernée par une étape fabricant (ex. "XIAOMI"), ou null. */
    fun oemName(): String? = detectOem()?.name

    /** L'utilisateur a ouvert l'écran du fabricant depuis la demande guidée. */
    fun isOemStepDone(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_OEM_DONE, false)

    private fun detectOem(): Oem? {
        val names = listOf(Build.MANUFACTURER, Build.BRAND).map { it.orEmpty().lowercase() }
        fun any(vararg keys: String) = names.any { n -> keys.any { n.contains(it) } }
        return when {
            any("xiaomi", "redmi", "poco") -> Oem.XIAOMI
            any("honor") -> Oem.HONOR
            any("huawei") -> Oem.HUAWEI
            any("oppo", "realme", "oneplus") -> Oem.OPPO
            any("vivo", "iqoo") -> Oem.VIVO
            any("samsung") -> Oem.SAMSUNG
            any("asus") -> Oem.ASUS
            any("nokia", "hmd") -> Oem.NOKIA
            any("tecno", "infinix", "itel") -> Oem.TRANSSION
            else -> null // Pixel, Motorola, Sony, Fairphone… : l'exemption standard suffit
        }
    }

    // ------------------------------------------------------------ parcours

    /**
     * Propose l'étape suivante si nécessaire. À appeler depuis onResume, quand aucune
     * autre demande (permissions, rôle, superposition) n'est en cours.
     */
    fun maybePrompt(activity: Activity) {
        if (dialogVisible || activity.isFinishing) return
        val prefs = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()

        if (!isIgnoringOptimizations(activity)) {
            if (now < prefs.getLong(KEY_STANDARD_SNOOZE, 0)) return
            showDialog(
                activity,
                title = "Réception des appels",
                message = "Pour que CelyaVox puisse recevoir vos appels même quand le téléphone " +
                    "est en veille, autorisez l'application à ignorer l'optimisation de la batterie.",
                positive = "Autoriser",
                snoozeKey = KEY_STANDARD_SNOOZE,
            ) { requestStandardExemption(activity) }
            return
        }

        if (isBackgroundRestricted(activity)) {
            if (now < prefs.getLong(KEY_BG_SNOOZE, 0)) return
            showDialog(
                activity,
                title = "Activité en arrière-plan limitée",
                message = "L'activité en arrière-plan de CelyaVox est restreinte : les appels " +
                    "risquent de ne pas sonner. Dans « Batterie », retirez cette restriction.",
                positive = "Ouvrir les réglages",
                snoozeKey = KEY_BG_SNOOZE,
            ) { openAppDetails(activity) }
            return
        }

        val oem = detectOem() ?: return
        if (prefs.getBoolean(KEY_OEM_DONE, false)) return
        if (now < prefs.getLong(KEY_OEM_SNOOZE, 0)) return
        showDialog(
            activity,
            title = "Réglage du fabricant",
            message = "Votre téléphone applique ses propres économies d'énergie. " +
                oemInstructions(oem),
            positive = "Ouvrir les réglages",
            snoozeKey = KEY_OEM_SNOOZE,
        ) {
            prefs.edit().putBoolean(KEY_OEM_DONE, true).apply()
            openOemSettings(activity, oem)
        }
    }

    private fun showDialog(
        activity: Activity,
        title: String,
        message: String,
        positive: String,
        snoozeKey: String,
        onPositive: () -> Unit,
    ) {
        val prefs = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        // Le snooze est posé dans tous les cas : si l'utilisateur refuse ensuite dans
        // l'écran système, on ne lui repose pas la question au retour (onResume).
        fun snooze() = prefs.edit()
            .putLong(snoozeKey, System.currentTimeMillis() + SNOOZE_MS).apply()
        val dialog = AlertDialog.Builder(activity)
            .setTitle(title)
            .setMessage(message)
            .setCancelable(true)
            .setPositiveButton(positive) { _, _ ->
                snooze()
                onPositive()
            }
            .setNegativeButton("Plus tard") { _, _ -> snooze() }
            .setOnCancelListener { snooze() }
            .show()
        currentDialog = java.lang.ref.WeakReference(dialog)
    }

    // ------------------------------------------------------ ouverture écrans

    fun requestStandardExemption(activity: Activity) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
            .setData(Uri.fromParts("package", activity.packageName, null))
        // Certaines surcouches n'exposent pas la demande directe : liste globale en repli.
        val list = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        if (!tryStart(activity, listOf(direct, list))) openAppDetails(activity)
    }

    private fun openOemSettings(activity: Activity, oem: Oem) {
        if (!tryStart(activity, oemIntents(activity, oem))) openAppDetails(activity)
    }

    /** Écran du fabricant (ou fiche de l'app si la marque n'en a pas) ; marque l'étape faite. */
    fun openOemSettings(activity: Activity) {
        val oem = detectOem()
        if (oem == null) {
            openAppDetails(activity)
            return
        }
        activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_OEM_DONE, true).apply()
        openOemSettings(activity, oem)
    }

    fun openAppDetails(activity: Activity) {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            .setData(Uri.fromParts("package", activity.packageName, null))
        tryStart(activity, listOf(intent))
    }

    /** Lance le premier intent qui fonctionne (absent ou non exporté = on passe au suivant). */
    private fun tryStart(activity: Activity, intents: List<Intent>): Boolean {
        for (intent in intents) {
            try {
                activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                Log.i(TAG, "Opened ${intent.component ?: intent.action}")
                return true
            } catch (e: Exception) {
                Log.d(TAG, "Not available: ${intent.component ?: intent.action} (${e.javaClass.simpleName})")
            }
        }
        return false
    }

    private fun component(pkg: String, cls: String) =
        Intent().setComponent(ComponentName(pkg, cls))

    private fun oemIntents(context: Context, oem: Oem): List<Intent> = when (oem) {
        Oem.XIAOMI -> listOf(
            component("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            Intent("miui.intent.action.HIDDEN_APPS_CONFIG_ACTIVITY")
                .setComponent(ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"))
                .putExtra("package_name", context.packageName)
                .putExtra("package_label", "CelyaVox"),
        )
        Oem.HONOR -> listOf(
            component("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
        ) + oemIntents(context, Oem.HUAWEI)
        Oem.HUAWEI -> listOf(
            component("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            component("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"),
            component("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity"),
        )
        Oem.OPPO -> listOf(
            component("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            component("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
            component("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity"),
            component("com.oneplus.security", "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"),
            component("com.coloros.oppoguardelf", "com.coloros.powermanager.fuelgaue.PowerUsageModelActivity"),
        )
        Oem.VIVO -> listOf(
            component("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
            component("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            component("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"),
        )
        Oem.SAMSUNG -> listOf(
            component("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
            component("com.samsung.android.lool", "com.samsung.android.sm.ui.battery.BatteryActivity"),
            component("com.samsung.android.sm", "com.samsung.android.sm.ui.battery.BatteryActivity"),
        )
        Oem.ASUS -> listOf(
            component("com.asus.mobilemanager", "com.asus.mobilemanager.autostart.AutoStartActivity"),
            component("com.asus.mobilemanager", "com.asus.mobilemanager.entry.FunctionActivity"),
        )
        Oem.NOKIA -> listOf(
            component("com.evenwell.powersaving.g3", "com.evenwell.powersaving.g3.exception.PowerSaverExceptionActivity"),
        )
        Oem.TRANSSION -> listOf(
            component("com.transsion.phonemaster", "com.cyin.himgr.autostart.AutoStartActivity"),
        )
    }

    private fun oemInstructions(oem: Oem): String = when (oem) {
        Oem.XIAOMI -> "Activez le « Démarrage automatique » de CelyaVox, puis dans " +
            "« Économiseur de batterie », choisissez « Aucune restriction »."
        Oem.HUAWEI, Oem.HONOR -> "Dans « Lancement d'applications », désactivez « Gérer " +
            "automatiquement » pour CelyaVox et laissez activés le lancement automatique, " +
            "le lancement secondaire et l'exécution en arrière-plan."
        Oem.OPPO -> "Autorisez le « Démarrage automatique » de CelyaVox, puis dans la batterie " +
            "de l'application, autorisez l'activité en arrière-plan."
        Oem.VIVO -> "Autorisez CelyaVox à démarrer automatiquement et à fonctionner en " +
            "arrière-plan (« Consommation élevée en arrière-plan »)."
        Oem.SAMSUNG -> "Dans « Limites d'utilisation en arrière-plan », vérifiez que CelyaVox " +
            "n'est ni dans « Applis en veille » ni dans « Applis en veille prolongée »."
        Oem.ASUS -> "Autorisez le « Démarrage automatique » de CelyaVox dans le Gestionnaire mobile."
        Oem.NOKIA -> "Ajoutez CelyaVox aux exceptions de l'économiseur de batterie."
        Oem.TRANSSION -> "Autorisez le « Démarrage automatique » de CelyaVox dans Phone Master."
    }
}
