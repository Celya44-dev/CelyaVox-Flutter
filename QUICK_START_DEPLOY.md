# 🚀 Quick Start - Build & Deploy iOS

## Le plus simple possible

### **Une seule commande pour tout faire :**

```bash
make deploy
```

Ou directement :

```bash
./build_and_deploy.sh
```

**C'est tout !** Ça va :
1. ✅ Nettoyer les anciens builds
2. ✅ Récupérer les dépendances
3. ✅ Builder en release
4. ✅ Installer sur votre iPhone
5. ✅ Lancer l'app automatiquement

---

## Options alternatives

### Build release uniquement (sans installer)
```bash
make ios-release
```
Crée : `build/ios/iphoneos/Runner.app`

### Créer un .ipa
```bash
make ios-release && make ios-ipa
```
Crée : `app.ipa`

### Flutter run avec hot reload (développement)
```bash
./run_ios.sh
# ou
make ios-run
```

---

## Prérequis

- ✅ iPhone connecté via USB
- ✅ Developer Mode activé sur l'iPhone
- ✅ Xcode configuré
- ✅ ios-deploy installé (via `brew install ios-deploy`)

---

## Troubleshooting

### "Aucun iPhone connecté"
```bash
# Vérifier la détection
xcrun xctrace list devices
```

### "errSecInternalComponent"
Ça arrive rarement avec le script - relancez juste :
```bash
make deploy
```

### ios-deploy non trouvé
```bash
brew install ios-deploy
```

---

## Résumé des fichiers

| Fichier | Utilité |
|---------|---------|
| `build_and_deploy.sh` | ⭐ Build + Deploy complet |
| `make deploy` | Alias facile du script |
| `run_ios.sh` | Flutter run avec device ID |
| `build_ios_xcodebuild.sh` | xcodebuild direct |

---

**Vous êtes prêt ! Lancez :**

```bash
make deploy
```

🎯
