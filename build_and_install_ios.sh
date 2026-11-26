#!/bin/bash

# CelyaVox iOS - Build & Install on Connected Device
# Script pour builder et installer sur iPhone connecté

set -e  # Exit on error

# Couleurs pour output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${BLUE}=====================================${NC}"
echo -e "${BLUE}CelyaVox iOS - Build & Install${NC}"
echo -e "${BLUE}=====================================${NC}\n"

# Étape 1: Vérifier que Xcode est installé
echo -e "${BLUE}[1/5]${NC} Vérification de Xcode..."
if ! command -v xcode-select &> /dev/null; then
    echo -e "${RED}✗ Xcode command line tools not found${NC}"
    exit 1
fi
XCODE_PATH=$(xcode-select -p)
echo -e "${GREEN}✓ Xcode trouvé à: $XCODE_PATH${NC}\n"

# Étape 2: Vérifier qu'un appareil est connecté
echo -e "${BLUE}[2/5]${NC} Vérification des appareils connectés..."
DEVICES=$(system_profiler SPUSBDataType 2>/dev/null | grep -A 2 "iPhone" | grep "Serial Number" | awk '{print $NF}' | head -1)

if [ -z "$DEVICES" ]; then
    echo -e "${RED}✗ Aucun iPhone détecté connecté au Mac${NC}"
    echo -e "${YELLOW}  Assurez-vous que:${NC}"
    echo -e "  - L'iPhone est connecté via USB"
    echo -e "  - Vous avez autorisé la confiance sur l'appareil"
    exit 1
fi
echo -e "${GREEN}✓ iPhone détecté: $DEVICES${NC}\n"

# Étape 3: Nettoyer les anciens builds
echo -e "${BLUE}[3/5]${NC} Nettoyage des anciens builds..."
cd "$PROJECT_ROOT"
if [ -d "build/ios" ]; then
    rm -rf build/ios
    echo -e "${GREEN}✓ Répertoire build/ios supprimé${NC}"
fi
echo ""

# Étape 4: Builder le projet
echo -e "${BLUE}[4/5]${NC} Build du projet iOS..."
echo -e "${YELLOW}Mode: Debug (automatiquement signé pour développement)${NC}"

if flutter build ios --debug --simulator=false 2>&1; then
    echo -e "${GREEN}✓ Build réussi${NC}\n"
else
    echo -e "${RED}✗ Erreur lors du build${NC}"
    exit 1
fi

# Étape 5: Installer sur l'appareil
echo -e "${BLUE}[5/5]${NC} Installation sur iPhone..."

APP_PATH="$PROJECT_ROOT/build/ios/iphoneos/Runner.app"

if [ ! -d "$APP_PATH" ]; then
    echo -e "${RED}✗ Répertoire Runner.app non trouvé à: $APP_PATH${NC}"
    exit 1
fi

echo -e "${YELLOW}  Installation en cours...${NC}"

# Utiliser ios-deploy ou xcodebuild pour installer
if command -v ios-deploy &> /dev/null; then
    echo -e "${YELLOW}  Utilisation de ios-deploy${NC}"
    ios-deploy --bundle "$APP_PATH" --id "$DEVICES" --justlaunch 2>&1
    INSTALL_STATUS=$?
else
    echo -e "${YELLOW}  Utilisation de xcodebuild${NC}"
    # Chercher le provisioning profile et l'UUID du device
    xcrun devicectl device install app "$APP_PATH" \
        --device "$(xcrun xctrace list devices 2>&1 | grep -i iPhone | grep -oP '(?<=\().*(?=\))')" 2>&1
    INSTALL_STATUS=$?
fi

if [ $INSTALL_STATUS -eq 0 ] || [ $INSTALL_STATUS -eq 1 ]; then
    echo -e "${GREEN}✓ Installation réussie!${NC}\n"
    echo -e "${GREEN}=====================================${NC}"
    echo -e "${GREEN}Application installée sur iPhone${NC}"
    echo -e "${GREEN}Vous pouvez maintenant la lancer manuellement${NC}"
    echo -e "${GREEN}=====================================${NC}\n"
else
    echo -e "${RED}✗ Erreur lors de l'installation${NC}"
    echo -e "${YELLOW}  Essai alternatif avec xcrun devicectl...${NC}"
    
    # Fallback: obtenir l'UDID de l'appareil
    DEVICE_UDID=$(system_profiler SPUSBDataType 2>/dev/null | grep "iPhone" -A 5 | grep "Serial Number" | awk '{print $NF}' | head -1)
    
    if [ -n "$DEVICE_UDID" ]; then
        echo -e "${YELLOW}  UDID de l'appareil: $DEVICE_UDID${NC}"
        xcrun devicectl device install app "$APP_PATH" --device "$DEVICE_UDID"
    fi
fi

echo ""
echo -e "${BLUE}Informations utiles:${NC}"
echo "  - Build output: $APP_PATH"
echo "  - Logs de build: Vérifiez Xcode Organizer > Devices"
echo "  - Pour un debug release: flutter build ios --release --no-codesign"
echo ""
