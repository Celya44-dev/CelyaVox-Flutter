# Configuration du Code Signing dans Xcode - Guide Étape par Étape

## ✅ Étapes pour configurer le Code Signing

### **Étape 1: Ouvrir le projet dans Xcode**

```bash
cd /Users/celya/development/CelyaVox-Flutter
open ios/Runner.xcworkspace
```

⚠️ **IMPORTANT**: Ouvrir `.xcworkspace` (pas `.xcodeproj`)

---

### **Étape 2: Sélectionner le projet Runner**

Dans Xcode, dans le **PROJECT NAVIGATOR** (panneau de gauche):

```
Runner.xcworkspace
├── Runner (← cliquez ICI)
├── Pods
└── ...
```

Cliquez sur **"Runner"** (le dossier bleu)

---

### **Étape 3: Sélectionner le Target Runner**

Une fois **Runner** sélectionné, vous verrez à droite:

```
PROJECT: Runner
├── Info
├── Build Settings
├── Build Phases
├── Build Rules
├── [TARGET: Runner]  ← sélectionnez ceci
└── ...
```

Dans la section **TARGET**, cliquez sur **"Runner"**

---

### **Étape 4: Trouver Signing & Capabilities**

Une fois le TARGET "Runner" sélectionné, vous verrez les onglets en haut:

```
┌─────────────────────────────────────────────────────┐
│ General | Signing & Capabilities | Build Settings │
└─────────────────────────────────────────────────────┘
       ↑
       CLIQUEZ ICI
```

Cliquez sur l'onglet **"Signing & Capabilities"**

---

### **Étape 5: Configurer Automatic Signing**

Une fois dans **Signing & Capabilities**, vous verrez:

```
SIGNING

Automatically manage signing  ☐ (cochez cette case)

Team: None ▼ (sélectionnez votre Apple ID)
Bundle ID: fr.celya.celyavoxFlutter
```

1. ✅ Cochez **"Automatically manage signing"**
2. ✅ Dans le menu déroulant **Team**, sélectionnez votre Apple ID
   - Si vous n'avez pas de Team: cliquez sur "Add an account..."

---

### **Étape 6: Vérifier le Provisioning Profile**

Xcode va créer automatiquement un profil de provisioning. Vous devriez voir:

```
Provisioning Profile: Automatic (fr.celya.celyavoxFlutter)
Signing Certificate: iOS Development
```

---

### **Étape 7: Autoriser le certificat sur l'iPhone**

1. Sur votre iPhone connecté, allez à:
   ```
   Paramètres > Général > VPN et Gestion d'appareil
   ```

2. Vous verrez le certificat de développement
3. Appuyez dessus et cliquez sur **"Approuver"** ou **"Trust"**

---

## 🚀 Maintenant testez le build

```bash
cd /Users/celya/development/CelyaVox-Flutter
flutter run
```

Ou avec le script:
```bash
./run_ios.sh
```

---

## ❌ Si vous ne voyez pas "Signing & Capabilities"

### Cause 1: Vous avez ouvert .xcodeproj au lieu de .xcworkspace

**Solution**: Fermer Xcode et rouvrir:
```bash
open ios/Runner.xcworkspace
```

### Cause 2: Vous avez sélectionné le projet au lieu du target

**Solution**: 
- Cliquez sur **Runner** dans le Navigator (gauche)
- Puis sélectionnez le **TARGET** Runner (pas le projet)

### Cause 3: L'onglet n'apparaît pas

**Solution**: 
1. Cliquez sur **Runner** (projet)
2. Puis **Runner** (target)
3. En haut à gauche, cliquez sur l'icône d'information (ℹ️)

---

## 📱 Troubleshooting

### "No development certificates available"
- Connectez-vous à Xcode avec votre Apple ID:
  ```
  Xcode > Preferences > Accounts
  ```

### "Could not find provisioning profile"
- Relancez Xcode après avoir changé le Team
- Ou relancez le build: `flutter run`

### "Certificate is not trusted on device"
- Sur votre iPhone:
  ```
  Paramètres > Général > VPN et Gestion d'appareil
  ```
- Appuyez sur le certificat et confirmez la confiance

---

## ✅ Vérification finale

Une fois configuré, vous devriez voir dans Xcode:

```
✓ Team: [Votre nom Apple]
✓ Signing Certificate: iOS Development
✓ Provisioning Profile: Automatic (...) 
✓ Bundle ID: fr.celya.celyavoxFlutter
```

**Prêt à lancer !** 🚀

```bash
flutter run
# ou
./run_ios.sh
```
