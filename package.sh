#!/bin/zsh
# Builds a Snag.dmg that works without Homebrew: yt-dlp, ffmpeg and QuickJS ship inside the app.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p vendor/bin

# Each file must match its pinned SHA-256, so a changed or swapped download stops the build.
# To update a tool, change its URL and set the hash from: curl -fL <url> | shasum -a 256
fetch() {
  curl -fL -o "$1" "$2"
  echo "$3  $1" | shasum -a 256 -c - || { rm -f "$1"; exit 1; }
}

YT_DLP=2026.11.23
# The folder build of yt-dlp starts in a fraction of a second. The single-file build unpacks itself on every run.
fetch vendor/yt-dlp.zip https://github.com/yt-dlp/yt-dlp/releases/download/$YT_DLP/yt-dlp_macos.zip 43fc87fc581f64b48c366ce20b9cacb9c2949cc1ac4b9eca56fe25ac52dbb63b
rm -rf vendor/bin/_internal && unzip -oq vendor/yt-dlp.zip -d vendor/bin && mv vendor/bin/yt-dlp_macos vendor/bin/yt-dlp && rm vendor/yt-dlp.zip
# The zip holds four copies of the Python library. Links to one copy make the DMG about 10 MB smaller.
PYTHON=vendor/bin/_internal/Python.framework
VERSION=$(ls "$PYTHON/Versions" | grep -v Current)
rm -rf "$PYTHON/Python" "$PYTHON/Versions/Current" vendor/bin/_internal/Python
ln -s "$VERSION" "$PYTHON/Versions/Current"
ln -s Versions/Current/Python "$PYTHON/Python"
ln -s Python.framework/Versions/Current/Python vendor/bin/_internal/Python
fetch vendor/bin/ffmpeg https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64 a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584
fetch vendor/ffmpeg.LICENSE https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/darwin-arm64.LICENSE cb48bf09a11f5fb576cddb0431c8f5ed0a60157a9ec942adffc13907cbe083f2
# QuickJS solves the YouTube challenges like Deno does, at about 1 MB instead of 80 MB.
rm -f vendor/bin/deno
fetch vendor/bin/qjs https://github.com/quickjs-ng/quickjs/releases/download/v0.17.0/qjs-darwin-arm64 8be3ddfe3397d2e692e4e1e8972ee9d032a0a580505d2f8b4ea528cf1b651c11
fetch vendor/qjs.LICENSE https://raw.githubusercontent.com/quickjs-ng/quickjs/v0.17.0/LICENSE 96f73f9d2a16c21a36b418f06073be26e7d6d5e7c1bc99756b21a4f2c74ef171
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
