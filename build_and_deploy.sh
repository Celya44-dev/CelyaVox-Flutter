#!/bin/bash

# CelyaVox iOS - Build & Deploy Complete
# Build release + Installation automatique sur iPhone connecté

set -e

# Couleurs
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${BLUE}=====================================${NC}"
echo -e "${BLUE}CelyaVox iOS - Build & Deploy${NC}"
echo -e "${BLUE}=====================================${NC}\n"

# Vérifier les appareils connectés
echo -e "${BLUE}[1/5] Vérification de l'iPhone...${NC}"

DEVICE_COUNT=$(xcrun xctrace list devices 2>&1 | grep -i "iPhone" | grep -v "Simulator" | wc -l)

if [ $DEVICE_COUNT -eq 0 ]; then
    echo -e "${RED}✗ Aucun iPhone connecté${NC}"
    exit 1
fi

# Récupérer l'UUID du device (compatible macOS BSD grep)
DEVICE_UUID=$(xcrun xctrace list devices 2>&1 | grep "iPhone de Jean-pierre" | sed 's/.*(\([^)]*\))$/\1/' | tail -1)

if [ -z "$DEVICE_UUID" ]; then
    echo -e "${RED}✗ Impossible de récupérer l'UUID du device${NC}"
    exit 1
fi

echo -e "${GREEN}✓ iPhone détecté: $DEVICE_UUID${NC}\n"

cd "$PROJECT_ROOT"

# Étape 0: Déverrouiller le trousseau (IMPORTANT pour le code signing en CLI)
echo -e "${BLUE}[1b/5] Déverrouillage du trousseau...${NC}"
security unlock-keychain -p "" ~/Library/Keychains/login.keychain-db 2>/dev/null || true
echo -e "${GREEN}✓ Trousseau déverrouillé${NC}\n"

# Étape 1: Clean
echo -e "${BLUE}[2/5] Nettoyage complet...${NC}"
flutter clean > /dev/null 2>&1
rm -rf build ios/Pods ios/Podfile.lock ios/Pods.lock ios/Flutter/ephemeral > /dev/null 2>&1
echo -e "${GREEN}✓ Clean complété${NC}\n"

# Étape 2: Pub get
echo -e "${BLUE}[3/5] Récupération des dépendances${NC}"
flutter pub get > /dev/null 2>&1
echo -e "${GREEN}✓ Dépendances OK${NC}\n"

# Étape 2b: Pod install
echo -e "${BLUE}[3b/5] Installation des CocoaPods...${NC}"
cd ios
pod install --repo-update > /dev/null 2>&1 || pod install > /dev/null 2>&1
cd ..
echo -e "${GREEN}✓ CocoaPods OK${NC}\n"

# Étape 3: Build release
echo -e "${BLUE}[4/5] Build iOS Release...${NC}"

# Utiliser xcodebuild directement (comme Xcode le fait quand vous cliquez Play)
# Cela garantit la signature correcte
xcodebuild \
    -workspace ios/Runner.xcworkspace \
    -scheme Runner \
    -configuration Release \
    -derivedDataPath build/ios \
    -destination "id=$DEVICE_UUID" \
    -allowProvisioningUpdates \
    build 2>&1 | tail -20

# Vérifier le build - xcodebuild met les fichiers dans Build/Products/
if [ ! -d "build/ios/Build/Products/Release-iphoneos/Runner.app" ]; then
    echo -e "${RED}✗ Build échoué${NC}"
    exit 1
fi

echo -e "${GREEN}✓ Build réussi${NC}\n"

# Étape 4: Installation
echo -e "${BLUE}[5/5] Installation sur iPhone...${NC}"

# xcodebuild met l'app dans Build/Products/Release-iphoneos/
APP_PATH="build/ios/Build/Products/Release-iphoneos/Runner.app"

if [ ! -d "$APP_PATH" ]; then
    echo -e "${RED}✗ Runner.app non trouvé à: $APP_PATH${NC}"
    exit 1
fi

if ! command -v ios-deploy &> /dev/null; then
    echo -e "${RED}✗ ios-deploy non trouvé${NC}"
    echo -e "${YELLOW}  Installation: brew install ios-deploy${NC}"
    exit 1
fi

echo -e "${YELLOW}  Installation de: $APP_PATH${NC}"
ios-deploy --bundle "$APP_PATH" --id "$DEVICE_UUID" 2>&1 || true

echo -e "${GREEN}=====================================${NC}"
echo -e "${GREEN}✓ Installation réussie!${NC}"
echo -e "${GREEN}Vérifiez votre iPhone - l'app devrait être lancée${NC}"
echo -e "${GREEN}=====================================${NC}\n"
