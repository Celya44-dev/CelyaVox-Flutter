# PJSIP iOS Integration Guide

## ✅ Compilation Terminée

PJSIP 2.17 a été **compilé avec succès** pour iOS arm64 :

**Bibliothèques compilées:** 11 libs statiques
- **libpjsua2.a** (716K) - API haut-niveau pour PJSIP
- **libpjsip.a** (513K) - Core SIP stack
- **libpjmedia.a** (678K) - Media (audio/codecs)
- **libpjnath.a** (292K) - NAT traversal
- Plus 7 autres libs (lib-util, audiodev, codec, simple, ua, etc)

**Headers:** 298 fichiers .h (complets)

**Emplacements:**
- Libs: `/ios/Runner/PJSIP/lib/`
- Headers: `/ios/Runner/PJSIP/include/`
- Config Xcode: `/ios/Runner/PJSIP/PJSIP.xcconfig`

---

## 🔧 Intégration dans Xcode (Manual)

### Option 1: Via Build Settings

1. Ouvrez `ios/Runner.xcworkspace` dans Xcode
2. Sélectionnez `Runner` → `Build Settings`
3. Cherchez `Header Search Paths`
4. Ajoutez: `$(SRCROOT)/PJSIP/include`
5. Cherchez `Library Search Paths`
6. Ajoutez: `$(SRCROOT)/PJSIP/lib`
7. Cherchez `Other Linker Flags`
8. Ajoutez: `-lpjsua -lpjsip -lpjsip-ua -lpjmedia -lpjnath -lpj -framework CoreAudio`

### Option 2: Via .xcconfig (Automatique)

1. Ouvrez `ios/Runner.xcworkspace` dans Xcode
2. Sélectionnez `Runner` → `Build Settings`
3. Cherchez `Configurations` (en haut)
4. Pour `Debug`, cliquez et sélectionnez `Runner/PJSIP/PJSIP.xcconfig`
5. Faites la même pour `Release`

---

## 📱 Prochaines Étapes

### 1. Builder pour vérifier l'intégration
```bash
cd ios
xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Release build
```

### 2. Implémenter les vrais appels SIP
- Modifier `ios/Runner/VoipMethodChannel.swift`
- Utiliser PJSUA API pour:
  - Créer un compte SIP
  - Enregistrer le compte
  - Émettre et recevoir des appels
  - Gérer l'audio

### 3. Exemple d'utilisation PJSIP

```swift
import Foundation

// Initialize PJSIP
pjua_create()
pjua_init(&settings, &logging_config, &media_config)

// Create account
var acc_config = pjsua_acc_config()
pjsua_acc_config_default(&acc_config)
acc_config.id = PJSUA_NAME_ADDR
acc_config.reg_uri = PJSUA_SIP_URI
acc_config.cred_count = 1
acc_config.cred_info[0].realm = ...."*"
acc_config.cred_info[0].scheme = ...."digest"
acc_config.cred_info[0].username = pj_str("username")
acc_config.cred_info[0].data_type = 0
acc_config.cred_info[0].data = pj_str("password")

pjsua_acc_add(&acc_config, PJ_TRUE, nil)
```

---

## 🛠️ Troubleshooting

### Erreur: "libpjsua.a not found"
- Vérifier: `ls ios/Runner/PJSIP/lib/`
- Relancer: `./ios/pjsip/compile_pjsip.sh`

### Linking errors  
- Vérifier les frameworks: CoreAudio, AVFoundation
- Ajouter `-framework CoreAudio -framework AVFoundation` aux linker flags

### Header not found (pjlib.h)
- Vérifier: `ls ios/Runner/PJSIP/include/pj/`
- Ajouter chemin: `$(SRCROOT)/PJSIP/include`

---

## 📚 Documentation

- [PJSIP Official](https://www.pjsip.org/)
- [PJSUA API](https://trac.pjsip.org/repos/wiki/Modules/pjsua/References)
- [iOS Configuration](https://trac.pjsip.org/repos/wiki/Getting-Started/iPhone)
- [Audio Setup for iOS](https://trac.pjsip.org/repos/wiki/audio_device_api_user_guide)

---

## État Actuel

- ✅ PJSIP compilé pour iOS arm64
- ✅ Libs et headers en place  
- ✅ Config Xcode créée
- ⏳ Intégration Xcode manuelle requise
- ⏳ Implémentation des appels SIP à faire
