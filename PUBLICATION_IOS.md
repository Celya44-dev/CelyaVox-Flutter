# Publier CelyaVox sur iPhone (Ad Hoc, TestFlight et App Store)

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
   ├─ App ID + Push              └─ Fiche de l'app             ├─ Secrets
   ├─ Certificat Distribution                                  └─ Push sur main → 2 .ipa signés
   ├─ iPhone(s) de test                                              │
   ├─ Profil App Store                          ┌────────────────────┴───────────────┐
   ├─ Profil Ad Hoc                             ▼                                    ▼
   └─ Clé APNs (serveur de push)       ipa-adhoc : installé à la main     ipa-appstore : envoyé à la main
                                       sur l'iPhone (devicectl)           (Transporter) → TestFlight / App Store
```

**Pourquoi deux .ipa ?** Un `.ipa` signé pour l'App Store **ne peut pas** être installé directement sur un iPhone : il ne passe que par TestFlight ou l'App Store. Pour installer en ligne de commande, il faut un `.ipa` **Ad Hoc**, dont le profil liste les iPhone autorisés.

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
   - Ne clique pas sur *Configure* à côté : c'est l'ancienne méthode par certificat. On utilisera une clé APNs (étape 1.6).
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

### 1.3 Enregistrer les iPhone de test

Seuls les iPhone enregistrés ici pourront installer le `.ipa` Ad Hoc (100 iPhone maximum par an).

1. Récupère l'**UDID** de l'iPhone, branché au Mac :
   ```bash
   xcrun devicectl list devices
   ```
   Colonne *Identifier* (ex. `00008120-00144D360222201E`). Il est aussi visible dans Xcode → **Window** → **Devices and Simulators**.
2. Sur developer.apple.com → **Certificates, IDs & Profiles** (Certificats, identifiants et profils) → menu de gauche **Devices** (Appareils) → **+**.
   Lien direct : <https://developer.apple.com/account/resources/devices/list>. Si le menu ou le bouton **+** n'apparaît pas, vérifie l'équipe sélectionnée en haut à droite et ton rôle (Admin ou Account Holder requis).
3. **Platform** : iOS. **Device Name** : ex. `iPhone JP`. **Device ID (UDID)** : colle l'UDID → **Continue** → **Register**.

> Un iPhone branché à Xcode en signature automatique est souvent déjà enregistré : vérifie d'abord la liste.

### 1.4 Créer le profil de provisionnement « App Store »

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

### 1.5 Créer le profil de provisionnement « Ad Hoc »

Ce profil permet d'installer l'app à la main sur les iPhone enregistrés en 1.3. Il est valable **1 an**.

1. Menu **Profiles** → **+**.
2. Section **Distribution** → **Ad Hoc** → **Continue**.
3. **App ID** : `fr.celya.celyavoxFlutter` → **Continue**.
4. **Certificate** : le **même** certificat Apple Distribution qu'en 1.4 → **Continue**.
5. **Devices** : coche les iPhone de test (ou *Select All*) → **Continue**.
6. **Provisioning Profile Name** : `CelyaVox AdHoc` → **Generate** → **Download**.

> **Ajout d'un iPhone plus tard :** enregistre-le (1.3), puis ouvre ce profil → **Edit** → coche le nouvel iPhone → **Save** → **Download**, et mets à jour le secret `IOS_ADHOC_PROFILE_BASE64`. Un profil n'inclut jamais automatiquement les nouveaux appareils.

### 1.6 Créer la clé APNs (pour le serveur de push, pas pour la CI)

Cette clé sert au serveur `wake_app.php` pour envoyer les push VoIP aux iPhone. Une seule clé suffit pour toutes les apps de l'équipe, en sandbox comme en production, et elle n'expire pas.

1. Menu **Keys** → **+**.
2. **Key Name** : `CelyaVox APNs`.
3. Coche **Apple Push Notifications service (APNs)** → **Configure**. Si le choix est proposé : environnement **Sandbox & Production**, accès **Team Scoped (All Topics)** → **Save**.
4. **Continue** → **Register**.
5. **Download** : fichier `AuthKey_XXXXXXXXXX.p8`. **Le téléchargement n'est possible qu'une fois.**
6. Note la **Key ID** (10 caractères) affichée sur la page.

> Ne confonds pas cette clé APNs avec une clé API App Store Connect : ce sont deux fichiers `AuthKey_….p8` différents, créés sur deux sites différents.

À transmettre au serveur de push : le fichier `.p8`, la **Key ID**, le **Team ID** `FCNLM32G9C` et le topic `fr.celya.celyavoxFlutter.voip`.

---

## 2. App Store Connect : fiche de l'app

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

---

## 3. GitHub : secrets et variables

Dépôt GitHub → **Settings** → **Secrets and variables** → **Actions**.

### 3.1 Secrets (onglet *Secrets* → *New repository secret*)

Convertis d'abord les fichiers en base64. Chaque commande copie le résultat dans le presse-papiers ; colle-le ensuite comme valeur du secret.

```bash
base64 -i celyavox_distribution.p12 | pbcopy          # → IOS_DIST_CERT_P12_BASE64
base64 -i CelyaVox_AppStore.mobileprovision | pbcopy   # → IOS_PROVISION_PROFILE_BASE64
base64 -i CelyaVox_AdHoc.mobileprovision | pbcopy      # → IOS_ADHOC_PROFILE_BASE64
```

| Secret | Valeur | Obligatoire |
|---|---|---|
| `IOS_DIST_CERT_P12_BASE64` | le `.p12` en base64 (étape 1.2) | oui |
| `IOS_DIST_CERT_PASSWORD` | mot de passe du `.p12` | oui |
| `IOS_PROVISION_PROFILE_BASE64` | le profil App Store en base64 (étape 1.4) | oui |
| `IOS_ADHOC_PROFILE_BASE64` | le profil Ad Hoc en base64 (étape 1.5) | pour avoir l'`.ipa` installable à la main |

Alternative en ligne de commande, avec `gh` (à installer : `brew install gh`, puis `gh auth login`) :

```bash
base64 -i celyavox_distribution.p12 | gh secret set IOS_DIST_CERT_P12_BASE64
gh secret set IOS_DIST_CERT_PASSWORD          # demande la valeur
base64 -i CelyaVox_AppStore.mobileprovision | gh secret set IOS_PROVISION_PROFILE_BASE64
base64 -i CelyaVox_AdHoc.mobileprovision | gh secret set IOS_ADHOC_PROFILE_BASE64
```

### 3.2 Variables (onglet *Variables* → *New repository variable*)

| Variable | Valeur | Obligatoire |
|---|---|---|
| `SUPPORT_EMAIL` | `appliemobile@celya.fr` | conseillé (utilisé aussi par Android) |
| `IOS_BUILD_NUMBER_OFFSET` | ex. `100` | seulement si des builds ont déjà été envoyés avec des numéros plus grands que le numéro de run GitHub |

---

## 4. Préparer le projet avant le premier envoi

1. **Version** : dans `pubspec.yaml`, la ligne `version: 0.3.0` donne la version affichée sur l'App Store. Le numéro de build est fixé automatiquement par la CI (numéro du run GitHub).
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

## 5. Obtenir les .ipa signés

Le job `release` se lance **à chaque push sur `main`**, sur un tag `v*`, ou à la main (GitHub → **Actions** → **iOS Build** → **Run workflow**). Les pull requests ne lancent qu'un build de vérification non signé.

Ce qu'il fait :

1. vérifie que les secrets sont présents ;
2. installe le certificat et les profils, et contrôle qu'ils correspondent au bundle et contiennent les push ;
3. construit l'`.ipa` **App Store** (`flutter build ipa`) ;
4. re-signe la même archive en **Ad Hoc** (`xcodebuild -exportArchive`) ;
5. dépose les deux fichiers en artefacts du run ;
6. supprime le trousseau et les profils, même en cas d'échec.

Durée : environ 15 à 25 minutes. Rien n'est envoyé à Apple automatiquement.

**Récupérer les fichiers :** page du run → section **Artifacts** en bas :

| Artefact | Contenu | Usage |
|---|---|---|
| `ipa-adhoc-<n°>` | `.ipa` Ad Hoc | installation à la main sur un iPhone enregistré (étape 6) |
| `ipa-appstore-<n°>` | `.ipa` App Store + dSYMs | envoi à la main sur App Store Connect (étape 7) |

Chaque artefact est un `.zip` : décompresse-le pour obtenir l'`.ipa`.

---

## 6. Installer l'.ipa Ad Hoc sur un iPhone

1. Branche l'iPhone au Mac et déverrouille-le. La première fois, accepte **Faire confiance à cet ordinateur**.
2. Active le **Mode développeur** si iOS le demande : **Réglages** → **Confidentialité et sécurité** → **Mode développeur**.
3. Installe :
   ```bash
   unzip ipa-adhoc-<n°>.zip -d ipa-adhoc
   xcrun devicectl device install app --device 00008120-00144D360222201E ipa-adhoc/*.ipa
   ```

Si l'installation échoue avec *« l'intégrité n'a pas pu être vérifiée »*, l'iPhone ne fait pas partie du profil Ad Hoc : voir l'étape 1.5 (*Ajout d'un iPhone plus tard*).

> L'`.ipa` **App Store** ne s'installe pas de cette façon : c'est normal, il est réservé à TestFlight et à l'App Store.
>
> Comme les builds App Store, un build Ad Hoc reçoit ses push VoIP par l'environnement APNs **production** (`api.push.apple.com`).

---

## 7. Envoyer l'.ipa App Store sur App Store Connect

Avec l'app **Transporter** d'Apple (gratuite, sur le Mac App Store) :

1. Installe **Transporter** et connecte-toi avec ton Apple ID (celui de l'équipe Celya).
2. Glisse le fichier `.ipa` de l'artefact `ipa-appstore-<n°>` dans la fenêtre → **Livrer** (Deliver).
3. Transporter vérifie le fichier puis l'envoie. Les erreurs éventuelles (numéro de build déjà utilisé, manifeste manquant…) s'affichent directement : voir l'étape 11.

Alternative en ligne de commande, avec un **mot de passe pour app** (à créer sur <https://account.apple.com> → *Connexion et sécurité* → *Mots de passe pour app*) :

```bash
xcrun altool --upload-app --type ios --file CelyaVox.ipa \
  --username ton.apple.id@celya.fr --password "xxxx-xxxx-xxxx-xxxx"
```

Le build apparaît ensuite dans App Store Connect, onglet **TestFlight**, après le traitement par Apple.

---

## 8. TestFlight : tester avant publication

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

## 9. Soumettre à l'App Store

App Store Connect → ton app → onglet **Distribution** (ou **App Store** selon l'interface) → version **1.0 Préparation pour soumission**.

### 9.1 Fiche de la version

- **Captures d'écran** : obligatoires pour l'iPhone 6,9" (1320 × 2868 px). Les autres tailles peuvent être générées à partir de celles-ci. Un simulateur iPhone 16 Pro Max / 17 Pro Max permet de les produire (⌘S dans le simulateur).
- **Texte promotionnel**, **Description**, **Mots-clés** (100 caractères au total).
- **URL d'assistance** : obligatoire, ex. une page celya.fr.
- **Build** : clique **+** et choisis le build envoyé par la CI.
- **Copyright** : ex. `2026 Celya`.

### 9.2 Informations générales de l'app (menu de gauche)

- **Informations sur l'app** : catégorie (ex. *Business* / *Productivité*), **URL de la politique de confidentialité** (obligatoire).
- **Confidentialité de l'app** : questionnaire sur les données collectées (identifiants, contacts, audio…). Il doit correspondre à ce que fait réellement l'app.
- **Classification par âge** : questionnaire à remplir.
- **Prix et disponibilité** : gratuit ; pays de distribution.
  - ⚠️ **Retire la Chine continentale** : Apple refuse en Chine les apps qui utilisent **CallKit**, ce qui est le cas de CelyaVox.

### 9.3 Informations pour la vérification (App Review)

C'est le point le plus sensible pour une app de téléphonie :

- **Coordonnées** : nom, téléphone et e-mail joignables pendant la revue.
- **Compte de démonstration** : l'équipe Apple doit pouvoir **se provisionner et passer un appel**. Fournis :
  - un **QR code de provisioning de démo** (en pièce jointe) ou des identifiants de test ;
  - un **numéro à appeler** pour tester (ex. une messagerie ou un écho) ;
  - dans les **Notes**, un pas-à-pas : « Ouvrir l'app → scanner le QR joint → composer le 600 → … ».
- Explique dans les notes l'usage des **push VoIP** et de **CallKit** (réception des appels entrants de la téléphonie d'entreprise Celya).

### 9.4 Envoyer

1. **Publication de la version** : manuelle (tu cliques sur *Publier* après validation) ou automatique.
2. **Ajouter pour vérification** → **Soumettre**.
3. Délai habituel : 24 à 48 h. En cas de refus, Apple explique le motif dans le **Resolution Center** ; on corrige, on renvoie un build (nouveau tag) et on resoumet.

---

## 10. Entretien annuel

| Élément | Durée de validité | Que faire à l'expiration |
|---|---|---|
| Certificat Apple Distribution | 1 an | Refaire 1.2, puis 1.4 et 1.5 (les profils référencent le certificat), puis mettre à jour les 4 secrets `IOS_*` |
| Profil App Store | 1 an | Refaire 1.4 → secret `IOS_PROVISION_PROFILE_BASE64` |
| Profil Ad Hoc | 1 an | Refaire 1.5 → secret `IOS_ADHOC_PROFILE_BASE64` |
| Clé APNs | n'expire pas | à révoquer et remplacer en cas de fuite |
| Adhésion Apple Developer | 1 an | renouveler, sinon l'app disparaît de l'App Store |

Une app déjà publiée sur l'App Store **n'est pas affectée** par l'expiration du certificat ou des profils : seuls les nouveaux builds le sont. En revanche, une app installée en **Ad Hoc** cesse de s'ouvrir quand son profil expire.

---

## 11. Dépannage

**Dans le job `release` de GitHub Actions :**

| Message d'erreur | Cause | Solution |
|---|---|---|
| `Secret manquant: …` | secret non créé ou mal nommé | étape 3.1 |
| `Profil Ad Hoc absent` (avertissement) | secret `IOS_ADHOC_PROFILE_BASE64` non défini | étapes 1.5 et 3.1 ; sans lui, seul `ipa-appstore` est produit |
| `Profil … incorrect: Le profil est pour …` | profil d'un autre App ID | refaire 1.4 / 1.5 avec `fr.celya.celyavoxFlutter` |
| `Profil … sans push` | profil créé avant l'activation des push | 1.1 (cocher Push Notifications), puis **regénérer** le profil (1.4 / 1.5) |
| `security: SecKeychainItemImport: MAC verification failed` | mauvais mot de passe `.p12` | secret `IOS_DIST_CERT_PASSWORD` |
| `No signing certificate "iOS Distribution" found` / `doesn't include signing certificate` | le `.p12` n'est pas le certificat choisi dans le profil, ou export sans clé privée | réexporter le bon certificat **avec sa clé privée**, ou regénérer les profils avec ce certificat |
| `Provisioning profile … doesn't support the Push Notifications capability` | profil sans push | comme « Profil sans push » |

**À l'installation ou à l'envoi :**

| Message d'erreur | Cause | Solution |
|---|---|---|
| devicectl : *l'intégrité n'a pas pu être vérifiée* / `No code signature found` | `.ipa` App Store ou non signé, ou iPhone absent du profil Ad Hoc | utiliser l'artefact `ipa-adhoc` ; ajouter l'iPhone (1.3 puis 1.5) |
| Transporter : *The bundle version must be higher than the previously uploaded version* | numéro de build déjà utilisé | augmenter la variable `IOS_BUILD_NUMBER_OFFSET`, relancer le workflow |
| Transporter : *No suitable application records were found* | fiche App Store Connect absente | étape 2.1 |
| E-mail « ITMS-91053: Missing API declaration » | manifeste de confidentialité absent | ajouter `PrivacyInfo.xcprivacy` (étape 4.4) |
