package fr.celya.celyavox

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * Résumés de qualité des derniers appels (écran « État de l'application »).
 * Stockés uniquement sur le téléphone, jamais envoyés au serveur.
 * Enregistré côté natif pour couvrir aussi les appels reçus par push sans Flutter.
 */
object CallQualityStore {
    private const val TAG = "CallQualityStore"
    private const val PREFS = "celyavox_call_quality"
    private const val KEY = "history"
    private const val MAX_CALLS = 10

    /** En dessous, RTCP n'a pas le temps de produire des statistiques fiables. */
    private const val MIN_DURATION_SEC = 10

    /** [json] : objet produit par on_stream_destroyed (voip_engine.cpp). */
    @Synchronized
    fun add(context: Context, json: String) {
        try {
            val entry = JSONObject(json)
            if (entry.optLong("durationSec", 0) < MIN_DURATION_SEC) {
                Log.i(TAG, "Call too short for quality stats; ignored")
                return
            }
            entry.put("endedAt", System.currentTimeMillis())
            entry.put("network", currentTransport(context))
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val old = JSONArray(prefs.getString(KEY, "[]"))
            val updated = JSONArray().put(entry)
            for (i in 0 until minOf(old.length(), MAX_CALLS - 1)) {
                updated.put(old.get(i))
            }
            prefs.edit().putString(KEY, updated.toString()).apply()
        } catch (e: Exception) {
            Log.w(TAG, "Cannot store call quality: ${e.message}")
        }
    }

    /** Les derniers appels, du plus récent au plus ancien, en JSON (lu par Flutter). */
    fun list(context: Context): List<String> {
        return try {
            val array = JSONArray(
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "[]")
            )
            (0 until array.length()).map { array.getJSONObject(it).toString() }
        } catch (e: Exception) {
            emptyList()
        }
    }

    private fun currentTransport(context: Context): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return "unknown"
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager?
        val caps = cm?.getNetworkCapabilities(cm.activeNetwork) ?: return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
    }
}
