#!/bin/sh
# Phase "Run Script" d'Xcode : injecte les --dart-define définis dans
# config/app_config.json (SUPPORT_EMAIL, ...) puis lance le build Flutter.
# Permet de builder directement avec ▶︎ / Archive dans Xcode, sans étape
# préalable en ligne de commande.

CONFIG="${SRCROOT}/../config/app_config.json"

if [ -f "$CONFIG" ]; then
  # JSON plat { "CLE": "valeur" } -> lignes CLE=valeur (osascript JS : dispo sur tout macOS)
  PAIRS=$(/usr/bin/osascript -l JavaScript -e '
    function run(argv) {
      ObjC.import("Foundation");
      const raw = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);
      const obj = JSON.parse(ObjC.unwrap(raw));
      return Object.keys(obj).map(function (k) { return k + "=" + obj[k]; }).join("\n");
    }' "$CONFIG")
  if [ $? -ne 0 ]; then
    echo "error: Lecture impossible de $CONFIG" >&2
    exit 1
  fi

  EXTRA=""
  OLDIFS=$IFS
  IFS='
'
  for pair in $PAIRS; do
    enc=$(printf '%s' "$pair" | /usr/bin/base64)
    EXTRA="${EXTRA:+$EXTRA,}$enc"
  done
  IFS=$OLDIFS

  # Les valeurs du fichier viennent après celles éventuellement passées par
  # `flutter run --dart-define=...` : en cas de doublon, le fichier gagne.
  export DART_DEFINES="${DART_DEFINES:+$DART_DEFINES,}$EXTRA"
  echo "Dart defines injectés depuis config/app_config.json"
else
  echo "warning: $CONFIG introuvable, SUPPORT_EMAIL non défini"
fi

exec /bin/sh "$FLUTTER_ROOT/packages/flutter_tools/bin/xcode_backend.sh" build
