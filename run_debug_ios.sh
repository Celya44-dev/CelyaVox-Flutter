#!/bin/bash

set -e

echo "🔓 Déverrouillage du trousseau..."
security unlock-keychain ~/Library/Keychains/login.keychain-db

echo ""
echo "🚀 Lancement de flutter run avec logs détaillés..."
echo "Les logs seront sauvegardés dans flutter_console.txt"
echo ""

#cd /Users/celya/development/CelyaVox-Flutter && flutter clean && rm -rf ios/Pods ios/Podfile.lock && flutter pub get

flutter run -vvvv 2>&1 | tee full_logs.txt
