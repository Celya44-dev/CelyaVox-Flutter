mkdir -p "$HOME/TelToChrome.app/Contents/MacOS"

cat > "$HOME/TelToChrome.app/Contents/MacOS/TelToChrome" <<'EOF'
#!/bin/bash

for url in "$@"; do
    open -a "Google Chrome" "$url"
done
EOF

chmod +x "$HOME/TelToChrome.app/Contents/MacOS/TelToChrome"

cat > "$HOME/TelToChrome.app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>fr</string>
    <key>CFBundleDisplayName</key>
    <string>TelToChrome</string>
    <key>CFBundleExecutable</key>
    <string>TelToChrome</string>
    <key>CFBundleIdentifier</key>
    <string>fr.local.TelToChrome</string>
    <key>CFBundleName</key>
    <string>TelToChrome</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>

    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>Telephone</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>tel</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF
