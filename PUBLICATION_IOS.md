# Publier CelyaVox sur iPhone (TestFlight et App Store)

Ce guide décrit **toutes les étapes**, du compte Apple jusqu'à la mise en ligne sur l'App Store, avec la chaîne GitHub Actions du projet ([.github/workflows/ios.yml](.github/workflows/ios.yml)).

| Élément | Valeur pour CelyaVox |
|---|---|
| Bundle ID | `fr.celya.celyavoxFlutter` |
| Team ID Apple | `FCNLM32G9C` |
| Workflow | `.github/workflows/ios.yml`, job `release` |

> Les intitulés des sites Apple changent de temps en temps et peuvent être en anglais ou en français selon la langue de ton compte. Les deux libellés sont donnés quand ils diffèrent.

---

## Vue d'ensemble

```
1. developer.apple.com        2. App Store Connect          3. GitHub
   ├─ App ID + Push              ├─ Fiche de l'app             ├─ Secrets
   ├─ Certificat Distribution    └─ Clé API (pour la CI)       └─ Tag v* → build signé
   ├─ Profil App Store                                              │
   └─ Clé APNs (pour le serveur de push)                           ▼
                                                         4. TestFlight → 5. App Store
```

Ordre important : **activer les push sur l'App ID avant de créer le profil**, sinon le profil ne contient pas les push et le build échoue.

---

## 0. Prérequis

- Être membre de l'**Apple Developer Program** (99 €/an) sur l'équipe `FCNLM32G9C`, avec le rôle **Account Holder** ou **Admin**. Certaines étapes (clé API, clés APNs) ne sont pas accessibles avec un rôle inférieur.
- Un Mac avec Xcode et l'app **Trousseau d'accès** (Keychain Access).
- Les droits d'administration sur le dépôt GitHub, pour créer des secrets.

---

## 1. developer.apple.com : identifiants, certificat et profil

Site : <https://developer.apple.com/account> → **Certificates, IDs & Profiles** (Certificats, identifiants et profils).

### 1.1 Vérifier l'App ID et activer les push

1. Menu de gauche **Identifiers**.
2. Cherche `fr.celya.celyavoxFlutter`. Il existe probablement déjà : Xcode le crée en signature automatique, souvent sous un nom du type *XC fr celya celyavoxFlutter*.
   - **S'il n'existe pas :** bouton **+** → **App IDs** → **Continue** → type **App** → **Continue**. Renseigne une *Description* (ex. `CelyaVox`), choisis **Bundle ID : Explicit** et saisis `fr.celya.celyavoxFlutter`.
3. Ouvre l'App ID. Dans la liste **Capabilities**, coche **Push Notifications**.
   - Ne clique pas sur *Configure* à côté : c'est l'ancienne méthode par certificat. On utilisera une clé APNs (étape 1.4).
4. **Save** (puis **Confirm** si une alerte indique que les profils existants deviennent invalides : c'est normal).

### 1.2 Créer le certificat « Apple Distribution »

Ce certificat signe l'app pour l'App Store. Il est valable **1 an**.

**Méthode simple, via Xcode :**

1. Xcode → **Settings…** (⌘,) → onglet **Accounts**.
2. Sélectionne ton Apple ID, puis l'équipe → **Manage Certificates…**
3. Bouton **+** en bas à gauche → **Apple Distribution**.
4. Le certificat et sa clé privée sont installés dans ton trousseau.

**Méthode manuelle, via le site** (si Xcode ne le propose pas) :

1. Ouvre **Trousseau d'accès** → menu **Trousseau d'accès** → **Assistant de certification** → **Demander un certificat à une autorité de certification…**
2. Saisis ton e-mail et un nom, laisse *Adresse e-mail de l'AC* vide, coche **Enregistrée sur le disque** → **Continuer**. Un fichier `.certSigningRequest` est créé.
3. Sur le site : menu **Certificates** → **+** → **Apple Distribution** → **Continue**.
4. Envoie le fichier `.certSigningRequest` → **Continue** → **Download**.
5. Double-clique sur le `.cer` téléchargé pour l'installer dans le trousseau.

**Exporter le certificat en .p12** (obligatoire pour la CI) :

1. **Trousseau d'accès** → trousseau **session** → catégorie **Mes certificats**.
2. Repère **Apple Distribution: … (FCNLM32G9C)**. Déplie-le avec la flèche : une **clé privée** doit apparaître en dessous. Sans clé privée, l'export est impossible : il faut recréer le certificat depuis ce Mac.
3. Clic droit sur le certificat → **Exporter…** → format **Échange d'informations personnelles (.p12)** → nomme-le `celyavox_distribution.p12`.
4. Choisis un **mot de passe** et note-le : il ira dans le secret `IOS_DIST_CERT_PASSWORD`.

> Garde ce `.p12` en lieu sûr (gestionnaire de mots de passe, coffre). Il permet de signer des apps au nom de Celya.

### 1.3 Créer le profil de provisionnement « App Store »

Le profil lie l'App ID, le certificat et les autorisations (push). Il est valable **1 an**.

1. Menu **Profiles** → **+**.
2. Section **Distribution** → **App Store Connect** → **Continue**.
3. **App ID** : `fr.celya.celyavoxFlutter` → **Continue**.
4. **Certificate** : coche le certificat Apple Distribution créé en 1.2. Vérifie la date d'expiration s'il y en a plusieurs → **Continue**.
5. **Provisioning Profile Name** : `CelyaVox AppStore`. Le workflow lit ce nom automatiquement, n'importe quel nom convient → **Generate**.
6. **Download** : fichier `CelyaVox_AppStore.mobileprovision`.

Vérification facultative, pour s'assurer que les push sont bien dans le profil :

```bash
security cms -D -i CelyaVox_AppStore.mobileprovision | grep -A1 aps-environment
# doit afficher : <string>production</string>
```

### 1.4 Créer la clé APNs (pour le serveur de push, pas pour la CI)

Cette clé sert au serveur `wake_app.php` pour envoyer les push VoIP aux iPhone. Une seule clé suffit pour toutes les apps de l'équipe, en sandbox comme en production, et elle n'expire pas.

1. Menu **Keys** → **+**.
2. **Key Name** : `CelyaVox APNs`.
3. Coche **Apple Push Notifications service (APNs)** → **Configure**. Si le choix est proposé : environnement **Sandbox & Production**, accès **Team Scoped (All Topics)** → **Save**.
4. **Continue** → **Register**.
5. **Download** : fichier `AuthKey_XXXXXXXXXX.p8`. **Le téléchargement n'est possible qu'une fois.**
6. Note la **Key ID** (10 caractères) affichée sur la page.

À transmettre au serveur de push : le fichier `.p8`, la **Key ID**, le **Team ID** `FCNLM32G9C` et le topic `fr.celya.celyavoxFlutter.voip`.

---

## 2. App Store Connect : fiche de l'app et clé API

Site : <https://appstoreconnect.apple.com>

### 2.1 Créer la fiche de l'app

1. **Apps** (Apps) → bouton **+** → **Nouvelle app** (New App).
2. Remplis :
   - **Plateformes** : iOS.
   - **Nom** : nom affiché sur l'App Store, ex. `CelyaVox`. Il doit être unique sur tout l'App Store ; s'il est pris, ajoute un complément (ex. `CelyaVox Téléphonie`).
   - **Langue principale** : Français.
   - **Identifiant de lot** (Bundle ID) : choisis `fr.celya.celyavoxFlutter` dans la liste. S'il n'apparaît pas, l'étape 1.1 n'est pas faite.
   - **UGS** (SKU) : identifiant interne libre, ex. `celyavox-ios`.
   - **Accès utilisateur** : Accès complet.
3. **Créer**.

### 2.2 Créer la clé API pour GitHub Actions

Cette clé permet à la CI d'envoyer les builds sur TestFlight sans identifiant ni mot de passe Apple.

Site : **App Store Connect** (pas developer.apple.com). Lien direct : <https://appstoreconnect.apple.com/access/integrations/api>

1. **Utilisateurs et accès** (Users and Access) → onglet **Intégrations** (Integrations) → **App Store Connect API** → **Clés d'équipe** (Team Keys).
2. La première fois, l'Account Holder doit cliquer sur **Demander l'accès** (Request Access) et accepter les conditions.
3. Bouton **+** (ou **Générer une clé API**) :
   - **Nom** : `GitHub Actions`.
   - **Accès** : **App Manager**.
4. **Générer**.
5. Sur la ligne de la clé, clique sur **Télécharger la clé API** : fichier `AuthKey_YYYYYYYYYY.p8`. **Téléchargeable une seule fois.**
6. Note :
   - la **Key ID** de la ligne (secret `APPSTORE_API_KEY_ID`) ;
   - l'**Issuer ID** affiché en haut de la liste des clés (secret `APPSTORE_API_ISSUER_ID`).

> Ne confonds pas avec la clé APNs de l'étape 1.4 : ce sont deux fichiers `AuthKey_….p8` différents, sur deux sites différents.

---

## 3. GitHub : secrets et variables

Dépôt GitHub → **Settings** → **Secrets and variables** → **Actions**.

### 3.1 Secrets (onglet *Secrets* → *New repository secret*)

Convertis d'abord les fichiers en base64. Chaque commande copie le résultat dans le presse-papiers ; colle-le ensuite comme valeur du secret.

```bash
base64 -i celyavox_distribution.p12 | pbcopy        # → IOS_DIST_CERT_P12_BASE64
base64 -i CelyaVox_AppStore.mobileprovision | pbcopy # → IOS_PROVISION_PROFILE_BASE64
base64 -i AuthKey_YYYYYYYYYY.p8 | pbcopy             # → APPSTORE_API_KEY_P8_BASE64
```

| Secret | Valeur |
|---|---|
| `IOS_DIST_CERT_P12_BASE64` | le `.p12` en base64 (étape 1.2) |
| `IOS_DIST_CERT_PASSWORD` | mot de passe du `.p12` |
| `IOS_PROVISION_PROFILE_BASE64` | le profil en base64 (étape 1.3) |
| `APPSTORE_API_KEY_ID` | Key ID de la clé API (étape 2.2) |
| `APPSTORE_API_ISSUER_ID` | Issuer ID (étape 2.2) |
| `APPSTORE_API_KEY_P8_BASE64` | la clé API `.p8` en base64 (étape 2.2) |

Alternative en ligne de commande, avec `gh` :

```bash
base64 -i celyavox_distribution.p12 | gh secret set IOS_DIST_CERT_P12_BASE64
gh secret set IOS_DIST_CERT_PASSWORD          # demande la valeur
base64 -i CelyaVox_AppStore.mobileprovision | gh secret set IOS_PROVISION_PROFILE_BASE64
gh secret set APPSTORE_API_KEY_ID --body "YYYYYYYYYY"
gh secret set APPSTORE_API_ISSUER_ID --body "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
base64 -i AuthKey_YYYYYYYYYY.p8 | gh secret set APPSTORE_API_KEY_P8_BASE64
```

### 3.2 Variables (onglet *Variables* → *New repository variable*)

| Variable | Valeur | Obligatoire |
|---|---|---|
| `SUPPORT_EMAIL` | `appliemobile@celya.fr` | conseillé (utilisé aussi par Android) |
| `IOS_BUILD_NUMBER_OFFSET` | ex. `100` | seulement si des builds ont déjà été envoyés avec des numéros plus grands que le numéro de run GitHub |

---

## 4. Préparer le projet avant le premier envoi

1. **Version** : dans `pubspec.yaml`, la ligne `version: 0.3.0` donne la version affichée sur l'App Store. Le numéro de build est fixé automatiquement par la CI.
2. **Déclaration de chiffrement** : sans réglage, App Store Connect pose la question à chaque build (« Missing Compliance »). Si l'app n'utilise que du chiffrement standard (TLS, SRTP), on peut ajouter dans `ios/Runner/Info.plist` :
   ```xml
   <key>ITSAppUsesNonExemptEncryption</key>
   <false/>
   ```
   C'est une déclaration légale : à valider en interne avant de l'ajouter.
3. **Permissions** : l'Info.plist déclare caméra, micro, contacts, réseau local, photothèque, calendrier et reconnaissance vocale. Apple refuse souvent les permissions non utilisées : retire celles dont l'app ne se sert pas. Garde les textes explicatifs précis, ex. « Le micro est utilisé pendant les appels ».
4. **Manifeste de confidentialité** (`PrivacyInfo.xcprivacy`) : il n'y en a pas dans `ios/Runner`. Apple l'exige pour certaines API (ex. `UserDefaults`). Si l'envoi ou la revue le signale, il faudra l'ajouter.
5. **Commit et push** de tous les changements sur `main`.

---

## 5. Lancer un build signé

**Méthode recommandée, par tag :**

```bash
git tag v0.3.0
git push origin v0.3.0
```

**Méthode manuelle :** GitHub → onglet **Actions** → workflow **iOS Build** → **Run workflow**. La case *Envoyer le build sur TestFlight* est cochée par défaut ; décoche-la pour obtenir seulement le `.ipa` en artefact.

Le job `release` :

1. vérifie que tous les secrets sont présents ;
2. installe le certificat et le profil, et contrôle que le profil correspond au bundle et contient les push ;
3. construit le `.ipa` signé (`flutter build ipa`) ;
4. le dépose en artefact du run (avec les dSYMs) ;
5. l'envoie sur App Store Connect (`xcrun altool`) ;
6. supprime le trousseau et les clés, même en cas d'échec.

Durée : environ 15 à 25 minutes.

---

## 6. TestFlight : tester avant publication

1. Après l'envoi, Apple **traite** le build pendant 5 à 30 minutes. Un e-mail arrive quand c'est fini.
2. App Store Connect → ton app → onglet **TestFlight**.
3. Si le build affiche **Conformité manquante** (Missing Compliance) : clique dessus et réponds au questionnaire sur le chiffrement (voir étape 4.2).
4. **Testeurs internes** (jusqu'à 100 personnes de l'équipe App Store Connect, sans validation Apple) :
   - section **Tests internes** → **+** pour créer un groupe (ex. `Celya`) ;
   - ajoute les testeurs : ce doivent être des utilisateurs déclarés dans *Utilisateurs et accès* ;
   - ajoute le build au groupe.
5. **Testeurs externes** (jusqu'à 10 000, par e-mail ou lien public) : la première version passe une **vérification bêta** d'Apple d'environ 24 h.
6. Sur l'iPhone : installe l'app **TestFlight** depuis l'App Store, accepte l'invitation reçue par e-mail, puis **Installer**.

> Les builds TestFlight utilisent l'environnement APNs **production**. Le serveur de push doit donc appeler `api.push.apple.com`, pas le serveur sandbox utilisé par les builds lancés depuis Xcode.

---

## 7. Soumettre à l'App Store

App Store Connect → ton app → onglet **Distribution** (ou **App Store** selon l'interface) → version **1.0 Préparation pour soumission**.

### 7.1 Fiche de la version

- **Captures d'écran** : obligatoires pour l'iPhone 6,9" (1320 × 2868 px). Les autres tailles peuvent être générées à partir de celles-ci. Un simulateur iPhone 16 Pro Max / 17 Pro Max permet de les produire (⌘S dans le simulateur).
- **Texte promotionnel**, **Description**, **Mots-clés** (100 caractères au total).
- **URL d'assistance** : obligatoire, ex. une page celya.fr.
- **Build** : clique **+** et choisis le build envoyé par la CI.
- **Copyright** : ex. `2026 Celya`.

### 7.2 Informations générales de l'app (menu de gauche)

- **Informations sur l'app** : catégorie (ex. *Business* / *Productivité*), **URL de la politique de confidentialité** (obligatoire).
- **Confidentialité de l'app** : questionnaire sur les données collectées (identifiants, contacts, audio…). Il doit correspondre à ce que fait réellement l'app.
- **Classification par âge** : questionnaire à remplir.
- **Prix et disponibilité** : gratuit ; pays de distribution.
  - ⚠️ **Retire la Chine continentale** : Apple refuse en Chine les apps qui utilisent **CallKit**, ce qui est le cas de CelyaVox.

### 7.3 Informations pour la vérification (App Review)

C'est le point le plus sensible pour une app de téléphonie :

- **Coordonnées** : nom, téléphone et e-mail joignables pendant la revue.
- **Compte de démonstration** : l'équipe Apple doit pouvoir **se provisionner et passer un appel**. Fournis :
  - un **QR code de provisioning de démo** (en pièce jointe) ou des identifiants de test ;
  - un **numéro à appeler** pour tester (ex. une messagerie ou un écho) ;
  - dans les **Notes**, un pas-à-pas : « Ouvrir l'app → scanner le QR joint → composer le 600 → … ».
- Explique dans les notes l'usage des **push VoIP** et de **CallKit** (réception des appels entrants de la téléphonie d'entreprise Celya).

### 7.4 Envoyer

1. **Publication de la version** : manuelle (tu cliques sur *Publier* après validation) ou automatique.
2. **Ajouter pour vérification** → **Soumettre**.
3. Délai habituel : 24 à 48 h. En cas de refus, Apple explique le motif dans le **Resolution Center** ; on corrige, on renvoie un build (nouveau tag) et on resoumet.

---

## 8. Entretien annuel

| Élément | Durée de validité | Que faire à l'expiration |
|---|---|---|
| Certificat Apple Distribution | 1 an | Refaire 1.2, puis 1.3 (le profil référence le certificat), puis mettre à jour les 3 secrets `IOS_DIST_*` / `IOS_PROVISION_*` |
| Profil App Store | 1 an | Refaire 1.3 → secret `IOS_PROVISION_PROFILE_BASE64` |
| Clé API App Store Connect | n'expire pas | à révoquer et remplacer en cas de fuite |
| Clé APNs | n'expire pas | idem |
| Adhésion Apple Developer | 1 an | renouveler, sinon l'app disparaît de l'App Store |

Une app déjà publiée **n'est pas affectée** par l'expiration du certificat ou du profil : seuls les nouveaux builds le sont.

---

## 9. Dépannage

| Message d'erreur dans le job `release` | Cause | Solution |
|---|---|---|
| `Secret manquant: …` | secret non créé ou mal nommé | étape 3.1 |
| `Profil incorrect: Le profil est pour …` | profil d'un autre App ID | refaire 1.3 avec `fr.celya.celyavoxFlutter` |
| `Profil sans push` | profil créé avant l'activation des push | 1.1 (cocher Push Notifications), puis **regénérer** le profil (1.3) |
| `security: SecKeychainItemImport: MAC verification failed` | mauvais mot de passe `.p12` | secret `IOS_DIST_CERT_PASSWORD` |
| `No signing certificate "iOS Distribution" found` / `doesn't include signing certificate` | le `.p12` n'est pas le certificat choisi dans le profil, ou export sans clé privée | réexporter le bon certificat **avec sa clé privée**, ou regénérer le profil avec ce certificat |
| `Provisioning profile … doesn't support the Push Notifications capability` | profil sans push | comme « Profil sans push » |
| altool `401` / `NOT_AUTHORIZED` | Key ID, Issuer ID ou fichier `.p8` incorrect, ou clé révoquée | étape 2.2 |
| altool `The bundle version must be higher than the previously uploaded version` | numéro de build déjà utilisé | augmenter la variable `IOS_BUILD_NUMBER_OFFSET` |
| altool `No suitable application records were found` | fiche App Store Connect absente | étape 2.1 |
| E-mail « ITMS-91053: Missing API declaration » | manifeste de confidentialité absent | ajouter `PrivacyInfo.xcprivacy` (étape 4.4) |

Pour tester sans envoyer sur TestFlight : **Run workflow** en décochant la case, puis télécharge le `.ipa` dans les artefacts du run.
