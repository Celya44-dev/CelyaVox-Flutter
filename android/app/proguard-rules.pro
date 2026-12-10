# Règles R8 (réduction + obscurcissement du code Java/Kotlin en release).
# Les règles par défaut d'Android (proguard-android-optimize.txt) conservent déjà
# les classes ayant des méthodes natives et le nom de ces méthodes (JNI).
# Les classes déclarées dans AndroidManifest.xml (activités, services, receivers)
# sont conservées automatiquement.

# --- PJSIP (code natif C++) -------------------------------------------------
# voip_engine.cpp appelle des méthodes Kotlin PAR LEUR NOM (GetStaticMethodID /
# GetMethodID) sur la classe PjsipEngine : elles ne doivent être ni supprimées
# ni renommées.
-keep class fr.celya.celyavox.PjsipEngine { *; }
-keep class fr.celya.celyavox.PjsipEngine$Companion { *; }

# --- Réflexion ----------------------------------------------------------------
# HealthMethodChannel charge GoogleApiAvailability par son nom (Class.forName)
# et appelle getInstance / isGooglePlayServicesAvailable.
-keep class com.google.android.gms.common.GoogleApiAvailability {
    public static *** getInstance();
    public int isGooglePlayServicesAvailable(android.content.Context);
}

# --- Classes référencées mais absentes de l'APK -------------------------------
# Flutter fait référence à Play Core (composants différés), non utilisé ici.
-dontwarn com.google.android.play.core.**
# Tink (androidx.security:security-crypto) : annotations de compilation seulement.
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn com.google.api.client.**
-dontwarn org.joda.time.**

# --- Traces de plantage lisibles ----------------------------------------------
# Garde fichier et ligne dans les traces ; le fichier mapping.txt (à envoyer à la
# Play Console) permet de retrouver les noms d'origine.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
