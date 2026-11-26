# Intégration PJSIP pour iOS

## État actuel

Vous avez actuellement un **stub implémentation** du channel VoIP qui :
- ✅ Évite le crash "MissingPluginException" 
- ✅ Retourne des réponses simulées
- ❌ N'effectue pas de vrais appels SIP

## Deux approches pour vraie PJSIP

### Approche 1: CocoaPods pré-compilé (Recommandé ⭐)

Utilisez un pod PJSIP déjà compilé:

```ruby
# ios/Podfile
target 'Runner' do
  # ... autres pods ...
  
  # Option A: Pod maintenu et testé
  pod 'pjsip-ios', '~> 2.17'
  
  # Option B: Pod avec support maximal
  pod 'pjsip-ios', :git => 'https://github.com/chriswindy/PJSIP-iOS.git'
end
```

Puis:
```bash
cd ios
pod install --repo-update
```

**Avantages:**
- ✅ Déjà compilé et testé
- ✅ Support ARM64 + ARM64e
- ✅ Intégration facile
- ✅ Maintenance gérée

**Temps:** ~5 minutes

---

### Approche 2: Compilation manuelle (Avancé)

Compiler PJSIP soi-même pour iOS.

**Prérequis:**
- Xcode 15+
- macOS 13+
- Autotools: `brew install autoconf automake libtool`

**Compilation:**
```bash
cd ios/pjsip
chmod +x build_pjsip_ios.sh
./build_pjsip_ios.sh
```

Le script va:
1. Télécharger PJSIP 2.17
2. Compiler pour arm64 + arm64e
3. Créer des binaires universels
4. Placer les libs en `ios/Runner/PJSIP/lib/`

**Temps:** ~30-45 minutes

---

## Ensuite: Implémenter les vraies méthodes VoIP

Une fois PJSIP intégré, il faut implémenter les vrais appels SIP dans `ios/Runner/VoipMethodChannel.swift`:

```swift
private func handleRegisterProvisioned(result: @escaping FlutterResult) {
    // Utiliser PJSIP via wrapper Objective-C ou bridging
    // 1. Créer un compte SIP avec les credentials de provisioning
    // 2. Enregistrer le compte SIP
    // 3. Écouter les appels entrants
}
```

**Note:** Cela nécessite aussi créer un wrapper Objective-C++/Swift pour interagir avec les APIs C de PJSIP.

---

## Prochaines étapes recommandées

1. **Utiliser le pod CocoaPods** (5 min)
   ```bash
   # Ajouter à Podfile et faire pod install
   ```

2. **Tester le channel** 
   ```bash
   make deploy
   ```

3. **Implémenter les vraies méthodes** (À faire une fois PJSIP disponible)

4. **Tester avec un vrai serveur SIP**

---

## Ressources

- [PJSIP Official](https://www.pjsip.org/)
- [PJSIP iOS Pod](https://github.com/chriswindy/PJSIP-iOS)
- [PJSIP 2.17 Documentation](https://trac.pjsip.org/repos/wiki/Getting-Started/iPhone)

---

## État du code actuel

**Fichiers créés/modifiés:**
- ✅ `ios/Runner/VoipMethodChannel.swift` - Stub implémentation
- ✅ `ios/Runner/AppDelegate.swift` - Intégration du channel
- ✅ `ios/pjsip/build_pjsip_ios.sh` - Script compilation (optionnel)
- ✅ `ios/pjsip/config_site.h` - Config PJSIP pour iOS

**Crash résolu:**
- ❌ "MissingPluginException" → ✅ Maintenant retourne des stubs

**Prochaine étape:**
Intégrer un pod PJSIP réel et implémenter les vrais appels.
