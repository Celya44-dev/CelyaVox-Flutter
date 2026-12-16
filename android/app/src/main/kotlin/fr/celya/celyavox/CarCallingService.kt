package fr.celya.celyavox

import android.content.Intent
import android.content.pm.ApplicationInfo
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.model.Action
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Template
import androidx.car.app.validation.HostValidator

/**
 * Déclare CelyaVox à Android Auto comme appli d'appels (catégorie CALLING).
 *
 * Sans ce service, Android Auto ignore les appels de l'app, même déclarés à Android
 * (TelecomCalls) : ils ne s'affichent pas sur l'écran de la voiture. Avec lui, l'écran
 * d'appel d'Android Auto (Répondre, Refuser, Raccrocher, Micro) prend le relais pendant
 * les appels ; cet écran-ci n'est affiché que si l'on ouvre CelyaVox dans la voiture.
 */
class CarCallingService : CarAppService() {

    override fun createHostValidator(): HostValidator {
        val debuggable = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        return if (debuggable) {
            HostValidator.ALLOW_ALL_HOSTS_VALIDATOR
        } else {
            // Hôtes officiels (Android Auto, Android Automotive), liste fournie par la bibliothèque.
            HostValidator.Builder(applicationContext)
                .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
                .build()
        }
    }

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen = CarHomeScreen(carContext)
    }
}

/** Écran d'accueil de CelyaVox dans la voiture. */
private class CarHomeScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template =
        MessageTemplate.Builder(
            "Les appels CelyaVox, entrants et sortants, s'affichent automatiquement sur cet écran."
        )
            .setTitle("CelyaVox")
            .setHeaderAction(Action.APP_ICON)
            .build()
}
