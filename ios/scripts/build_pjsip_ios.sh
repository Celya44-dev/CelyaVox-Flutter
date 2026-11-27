#!/bin/bash
#
# Recompile PJSIP 2.17 pour iOS (iPhone arm64, iOS 15+) à partir de ../pjproject-2.17
# et installe le résultat dans ios/Runner/PJSIP :
#   - lib/libpjproject.a  (toutes les bibliothèques PJSIP fusionnées)
#   - include/            (en-têtes, avec config_site.h)
#
# Configuration : G.711 uniquement, UDP, sans vidéo, sans TLS/SRTP
# (voir pjsip_config_site_ios.h). Même version de PJSIP qu'Android.
#
# Usage : ios/scripts/build_pjsip_ios.sh   (nécessite Xcode)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(dirname "$SCRIPT_DIR")"
REPO_DIR="$(dirname "$IOS_DIR")"
PJ_SRC="$REPO_DIR/pjproject-2.17"
DEST="$IOS_DIR/Runner/PJSIP"
MIN_IOS_VERSION="15.0"

WORK="$(mktemp -d -t pjsip-ios)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Copie des sources dans $WORK"
rsync -a --exclude .git "$PJ_SRC/" "$WORK/src/"
cp "$SCRIPT_DIR/pjsip_config_site_ios.h" "$WORK/src/pjlib/include/pj/config_site.h"

echo "==> Configuration"
cd "$WORK/src"
ARCH="-arch arm64" MIN_IOS="-miphoneos-version-min=$MIN_IOS_VERSION" ./configure-iphone \
    --prefix="$WORK/out" \
    --disable-video --disable-ssl --disable-darwin-ssl --disable-libsrtp \
    --disable-opus --disable-openh264 --disable-vpx --disable-ffmpeg --disable-sdl \
    --disable-libyuv --disable-libwebrtc --disable-silk --disable-bcg729 --disable-lyra \
    --disable-opencore-amr --disable-gsm-codec --disable-ilbc-codec --disable-g722-codec \
    --disable-g7221-codec --disable-speex-codec --disable-l16-codec --disable-upnp \
    --disable-pjsua2

echo "==> Compilation"
make -j"$(sysctl -n hw.ncpu)" lib
make install

echo "==> Fusion des bibliothèques"
LIBS=$(find "$WORK/src" -name "*.a" ! -name "*videodev*")
xcrun libtool -static -o "$WORK/libpjproject.a" $LIBS 2>/dev/null

echo "==> Installation dans $DEST"
rm -rf "$DEST/lib" "$DEST/include"
mkdir -p "$DEST/lib"
cp "$WORK/libpjproject.a" "$DEST/lib/"
cp -R "$WORK/out/include" "$DEST/include"
# Pas de C++ (pjsua2) : l'app utilise l'API C pjsua via PJSIPWrapper.mm
rm -rf "$DEST/include/pjsua2" "$DEST/include/pjsua2.hpp" \
       "$DEST/include/pj++" "$DEST/include/pjlib++.hpp"

lipo -info "$DEST/lib/libpjproject.a"
echo "==> Terminé. Les en-têtes nécessitent -DPJ_AUTOCONF=1 (déjà réglé dans le projet Xcode)."
