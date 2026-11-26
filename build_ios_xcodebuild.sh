#!/bin/bash

# CelyaVox iOS - Build & Run using xcodebuild (Alternative - plus stable)
# Utilise xcodebuild directement au lieu de flutter run

set -e

# Couleurs
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${BLUE}=====================================${NC}"
echo -e "${BLUE}CelyaVox iOS - Build & Install${NC}"
echo -e "${BLUE}(xcodebuild - Stable)${NC}"
echo -e "${BLUE}=====================================${NC}\n"

# Vérifier les appareils connectés
echo -e "${BLUE}Détection des appareils iOS...${NC}"

DEVICE_COUNT=$(xcrun xctrace list devices 2>&1 | grep -i "iPhone" | grep -v "Simulator" | wc -l)

if [ $DEVICE_COUNT -eq 0 ]; then
    echo -e "${RED}✗ Aucun iPhone physique détecté${NC}"
    echo -e "${YELLOW}  Connectez un iPhone via USB et relancez${NC}"
    exit 1
fi

echo -e "${GREEN}✓ Appareil iOS détecté${NC}\n"

# Afficher les appareils disponibles
echo -e "${BLUE}Appareils disponibles:${NC}"
xcrun xctrace list devices 2>&1 | grep -i "iPhone" | grep -v "Simulator"
echo ""

# Récupérer l'UUID du device (compatible macOS BSD grep)
DEVICE_UUID=$(xcrun xctrace list devices 2>&1 | grep "iPhone de Jean-pierre" | sed 's/.*(\([^)]*\))$/\1/' | tail -1)

if [ -z "$DEVICE_UUID" ]; then
    echo -e "${RED}✗ Impossible de récupérer l'UUID du device${NC}"
    echo -e "${YELLOW}Cherchez manuellement l'UUID dans la liste ci-dessus${NC}"
    exit 1
fi

echo -e "${BLUE}Device UUID: $DEVICE_UUID${NC}\n"

cd "$PROJECT_ROOT"

# Étape 1: Flutter pub get (si nécessaire)
echo -e "${BLUE}[1/3] Préparation des dépendances...${NC}"
flutter pub get > /dev/null 2>&1

# Étape 2: Build avec xcodebuild
echo -e "${BLUE}[2/3] Build iOS Debug...${NC}"
xcodebuild \
    -workspace ios/Runner.xcworkspace \
    -scheme Runner \
    -configuration Debug \
    -derivedDataPath build/ios \
    -destination "id=$DEVICE_UUID" \
    -allowProvisioningUpdates \
    build

if [ $? -ne 0 ]; then
    echo -e "${RED}✗ Erreur lors du build${NC}"
    exit 1
fi

echo -e "${GREEN}✓ Build réussi${NC}\n"

# Étape 3: Installer avec ios-deploy
echo -e "${BLUE}[3/3] Installation sur iPhone...${NC}"

APP_PATH="build/ios/iphoneos/Runner.app"

if [ ! -d "$APP_PATH" ]; then
    APP_PATH="build/ios/Debug-iphoneos/Runner.app"
    if [ ! -d "$APP_PATH" ]; then
        echo -e "${RED}✗ Runner.app non trouvé${NC}"
        exit 1
    fi
fi

if command -v ios-deploy &> /dev/null; then
    ios-deploy --bundle "$APP_PATH" --id "$DEVICE_UUID" --justlaunch
    INSTALL_STATUS=$?
else
    echo -e "${YELLOW}⚠ ios-deploy non trouvé, utilisation de xcodebuild...${NC}"
    xcodebuild \
        -workspace ios/Runner.xcworkspace \
        -scheme Runner \
        -configuration Debug \
        -destination "id=$DEVICE_UUID" \
        install
    INSTALL_STATUS=$?
fi

if [ $INSTALL_STATUS -eq 0 ] || [ $INSTALL_STATUS -eq 1 ]; then
    echo -e "${GREEN}=====================================${NC}"
    echo -e "${GREEN}✓ Installation réussie!${NC}"
    echo -e "${GREEN}Lancer l'app manuellement sur votre iPhone${NC}"
    echo -e "${GREEN}=====================================${NC}\n"
else
    echo -e "${RED}✗ Erreur lors de l'installation${NC}"
    exit 1
fi
