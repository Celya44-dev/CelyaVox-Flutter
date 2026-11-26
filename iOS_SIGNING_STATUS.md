# ✅ iOS Build Configuration - Statut Mise à Jour

**Date**: 2026-10-01  
**Status**: ✅ Code Signing Configuré

## Changements appliqués

### 1. **run_ios.sh amélioré**
- ✅ Ajout du device ID automatique (`-d "$DEVICE_UUID"`)
- ✅ Extraction intelligente de l'UUID du device
- ✅ Messages d'erreur clairs
- ✅ Compatible avec Xcode "Automatically manage signing"

### 2. **Nouveau script: build_ios_xcodebuild.sh**
- ✅ Alternative stable utilisant xcodebuild directement
- ✅ Flag `-allowProvisioningUpdates` pour gérer les profils
- ✅ Installation via ios-deploy ou xcodebuild
- ✅ Meilleur feedback des erreurs
- ✅ À utiliser si flutter run timeout

### 3. **Configuration Xcode vérifiée**
```
DEVELOPMENT_TEAM = FCNLM32G9C
CODE_SIGN_IDENTITY = iPhone Developer
PRODUCT_BUNDLE_IDENTIFIER = fr.celya.celyavoxFlutter
CODE_SIGNING_ALLOWED = YES
```

---

## 🚀 Commandes rapides

| Commande | Utilisation |
|----------|-----------|
| `./run_ios.sh` | Flutter run avec device ID (recommandé) |
| `./build_ios_xcodebuild.sh` | xcodebuild direct (si timeout) |
| `./build_and_install_ios.sh` | Build release + installation |
| `make ios-run` | Alias pour flutter run |
| `make ios-release` | Build release (app.ipa) |

---

## ✅ Prérequis vérifiés

- ✅ Xcode 27.0 installé
- ✅ iOS 15.0+ sur l'iPhone
- ✅ Team ID configuré: FCNLM32G9C
- ✅ "Automatically manage signing" activé dans Xcode
- ✅ ios-deploy installé (v1.12.2)
- ✅ CocoaPods installés (v1.17.0)
- ✅ Flutter 3.47.5

---

## Troubleshooting

### Erreur: "Process timed out"
**Solution**: Utiliser `./build_ios_xcodebuild.sh` à la place de `./run_ios.sh`

### Erreur: "No valid code signing certificates"
**Solution**: Vérifier que Xcode a "Automatically manage signing" activé et que le Team ID est sélectionné

### Erreur: "Device not found"
**Solution**: Assurer que l'iPhone est connecté et que l'UUID est correct dans les logs

---

## Détails techniques

### run_ios.sh
```bash
flutter run -v -d "$DEVICE_UUID"
```
- Utilise Flutter CLI avec device ID spécifique
- Device ID extrait automatiquement avec xcrun
- Hérite des certificats Xcode

### build_ios_xcodebuild.sh
```bash
xcodebuild \
    -workspace ios/Runner.xcworkspace \
    -scheme Runner \
    -configuration Debug \
    -destination "id=$DEVICE_UUID" \
    -allowProvisioningUpdates \
    build
```
- Utilise xcodebuild directement
- Flag `-allowProvisioningUpdates` gère profils automatiquement
- Installation via ios-deploy

---

**Prêt !** Essayez maintenant :
```bash
./run_ios.sh
```

Si problème, utilisez :
```bash
./build_ios_xcodebuild.sh
```
