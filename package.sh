#!/bin/zsh
# Builds a Snag.dmg that works without Homebrew: yt-dlp, ffmpeg and QuickJS ship inside the app.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p vendor/bin
# The folder build of yt-dlp starts in a fraction of a second. The single-file build unpacks itself on every run.
curl -fL -o vendor/yt-dlp.zip https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos.zip
rm -rf vendor/bin/_internal && unzip -oq vendor/yt-dlp.zip -d vendor/bin && mv vendor/bin/yt-dlp_macos vendor/bin/yt-dlp && rm vendor/yt-dlp.zip
# The zip holds four copies of the Python library. Links to one copy make the DMG about 10 MB smaller.
PYTHON=vendor/bin/_internal/Python.framework
VERSION=$(ls "$PYTHON/Versions" | grep -v Current)
rm -rf "$PYTHON/Python" "$PYTHON/Versions/Current" vendor/bin/_internal/Python
ln -s "$VERSION" "$PYTHON/Versions/Current"
ln -s Versions/Current/Python "$PYTHON/Python"
ln -s Python.framework/Versions/Current/Python vendor/bin/_internal/Python
curl -fL -o vendor/bin/ffmpeg https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64
curl -fL -o vendor/ffmpeg.LICENSE https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/darwin-arm64.LICENSE
# QuickJS solves the YouTube challenges like Deno does, at about 1 MB instead of 80 MB.
rm -f vendor/bin/deno
curl -fL -o vendor/bin/qjs https://github.com/quickjs-ng/quickjs/releases/download/v0.17.0/qjs-darwin-arm64
curl -fL -o vendor/qjs.LICENSE https://raw.githubusercontent.com/quickjs-ng/quickjs/v0.17.0/LICENSE
printf -- '--no-js-runtimes\n--js-runtimes quickjs\n' > vendor/bin/yt-dlp.conf
chmod +x vendor/bin/yt-dlp vendor/bin/ffmpeg vendor/bin/qjs

./build.sh

STAGE=$(mktemp -d)
RW_DMG=$(mktemp -u).dmg
MOUNT_DIR=""
cleanup() {
    [[ -n "$MOUNT_DIR" ]] && hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null || true
    rm -rf "$STAGE" "$RW_DMG"
}
trap cleanup EXIT

cp -R "$HOME/Applications/Snag.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p "$STAGE/.background"
swift dmg_bg.swift "$STAGE/.background/background.png"

hdiutil create -volname Snag -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW_DMG" -quiet
MOUNT_DIR=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | awk '/\/Volumes\/Snag/ { sub(/^.*\t/, ""); print; exit }')

osascript <<OSA
tell application "Finder"
    tell disk "Snag"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 840, 548}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.png"
        set position of item "Snag.app" of container window to {190, 182}
        set position of item "Applications" of container window to {450, 182}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA

sync
hdiutil detach "$MOUNT_DIR" -quiet
MOUNT_DIR=""
rm -f Snag.dmg
hdiutil convert "$RW_DMG" -format ULMO -o Snag.dmg -quiet
echo "Built $(pwd)/Snag.dmg"
