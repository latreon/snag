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
cp -R "$HOME/Applications/Snag.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f Snag.dmg
hdiutil create -volname Snag -srcfolder "$STAGE" -format ULMO -o Snag.dmg -quiet
rm -rf "$STAGE"
echo "Built $(pwd)/Snag.dmg"
