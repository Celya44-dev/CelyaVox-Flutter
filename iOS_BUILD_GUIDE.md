# 📱 Build & Installation iOS - Guide d'utilisation

## Trois options disponibles

### **Option 1: `run_ios.sh` - Flutter Run (RECOMMANDÉE)**

Version la plus simple et rapide pour le développement local. Utilise Flutter avec device ID automatique.

```bash
chmod +x run_ios.sh
./run_ios.sh
```

**Avantages:**
- ✅ Mode debug (hot reload/hot restart disponibles)
- ✅ Signature automatique (profil dev Xcode configuré)
- ✅ Device ID automatiquement détecté
- ✅ Meilleur pour itération rapide
- ✅ Plus simple que xcodebuild

**Inconvénients:**
- ⚠️ Nécessite Xcode correctement configuré
- ⚠️ Build plus lent que release
- ⚠️ App plus lourde

**Prérequis:**
- ✅ Xcode avec "Automatically manage signing" activé
- ✅ Apple Team ID configuré dans Xcode
- ✅ iPhone connecté et détecté

---

### **Option 2: `build_ios_xcodebuild.sh` (Alternative - Plus stable)**

Utilise `xcodebuild` directement pour plus de contrôle et de stabilité.

```bash
chmod +x build_ios_xcodebuild.sh
./build_ios_xcodebuild.sh
```

**Avantages:**
- ✅ Plus stable (évite les timeouts)
- ✅ Utilise les certificats Xcode directement
- ✅ Meilleur feedback des erreurs
- ✅ Compatible avec ios-deploy pour installation
- ✅ Flag `-allowProvisioningUpdates` gère les profils automatiquement

**Inconvénients:**
- ⚠️ Plus lent que flutter run
- ⚠️ Pas de hot reload

**À utiliser si:**
- `flutter run` timeout ou échoue
- Vous avez des problèmes de code signing
- Vous voulez plus de contrôle sur le build

---

### **Option 3: `build_and_install_ios.sh` (Build Release)**

Build release signé et installation via `ios-deploy`.

```bash
chmod +x build_and_install_ios.sh
./build_and_install_ios.sh
```

**Avantages:**
- ✅ Build release optimisé
- ✅ App plus légère et rapide
- ✅ Proche de la version App Store
- ✅ Meilleur pour testing final

**Inconvénients:**
- ⚠️ Plus lent (chaque build prend ~30-40s)
- ⚠️ Pas de hot reload
- ⚠️ Requiert ios-deploy (déjà installé)

---

## Préalables

1. **iPhone connecté au Mac via USB**
   ```bash
   # Vérifier la détection
   system_profiler SPUSBDataType | grep -i "iPhone" -A 3
   ```

2. **Trust la connexion sur l'iPhone**
   - Débloquez votre iPhone
   - Appuyez sur "Trust" quand demandé

3. **Xcode & Command Line Tools** (déjà installés)
   ```bash
   xcode-select --print-path
   ```

4. **iOS Deployment Target** = 15.0 (configuré dans `ios/Podfile`)

---

## Commandes rapides manuelles

### Debug build & run
```bash
flutter run --device-id=<udid>
```

### Release build sans signature
```bash
flutter build ios --release --no-codesign
```

### Lister les appareils disponibles
```bash
xcrun xctrace list devices
```

### Obtenir l'UDID d'un appareil
```bash
system_profiler SPUSBDataType 2>/dev/null | grep "iPhone" -A 5 | grep "Serial Number"
```

---

## Troubleshooting

### "Aucun iPhone détecté"
```bash
# Vérifier la connexion
system_profiler SPUSBDataType | grep -i "iPhone"

# Redémarrer les services Xcode
killall -9 com.apple.CoreSimulator.CoreSimulatorService
```

### "Pas de profil de signature disponible"
```bash
# Utiliser les profils dev Xcode automatiques
# Dans Xcode: Signing & Capabilities > Automatically manage signing
```

### Le build échoue avec "iOS" vs "iOS Simulator"
```bash
# C'est une limitation des libs PJSIP
# Utiliser --no-codesign
flutter build ios --release --no-codesign
```

### ios-deploy réinstaller
```bash
brew reinstall ios-deploy
```

---

## CI/CD

Si vous revenez aux **GitHub Actions** pour le CI/CD:
```bash
.github/workflows/ios.yml
```

Le build local reste indépendant et n'interfère pas avec l'automatisation.

---

## Performance

| Métrique | Debug | Release |
|----------|-------|---------|
| **Build time** | 20-25s | 30-40s |
| **App size** | ~40MB | ~37MB |
| **Hot reload** | ✅ Oui | ❌ Non |
| **Performance** | Normal | Optimisée |

---

## Notes importantes

⚠️ **PJSIP et architecture ARM64:**
- PJSIP compilé pour device physique (iphoneos)
- Sur simulateur: utiliser libPJSIP compilée pour iphonesimulator
- Actuellement: testé sur device physique uniquement

⚠️ **Provisioning Profiles:**
- Xcode gère les profils de développement automatiquement
- Pour distribution: configuration manuelle requise

---

## Logs & Debugging

### Afficher les logs en temps réel
```bash
flutter logs
```

### Build verbose
```bash
flutter build ios --release --no-codesign -v
```

### Xcode logs
```bash
# Ouvrir l'organizer Xcode
open /Applications/Xcode.app/Contents/Developer/Applications/Xcode.app/Contents/Applications/Organizer.app
```

---

**Dernière mise à jour:** 2026-10-01  
**Flutter version:** 3.47.5  
**iOS minimum:** 15.0
