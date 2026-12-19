#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/Snag.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15 main.swift -o "$APP/Contents/MacOS/Snag"
swift icon.swift "$APP/Contents/Resources/AppIcon.icns"
# package.sh downloads yt-dlp, ffmpeg and QuickJS into vendor/bin. Without them the app uses Homebrew.
[[ -d vendor/bin ]] && cp -R vendor/bin "$APP/Contents/Resources/bin" && cp vendor/ffmpeg.LICENSE vendor/qjs.LICENSE "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Snag</string>
    <key>CFBundleDisplayName</key><string>Snag</string>
    <key>CFBundleIdentifier</key><string>io.github.latreon.snag</string>
    <key>CFBundleExecutable</key><string>Snag</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>Snag link</string>
            <key>CFBundleURLSchemes</key><array><string>snag</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built $APP"
