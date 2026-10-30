#!/bin/zsh
# Builds a Snag.dmg that works without Homebrew: yt-dlp, ffmpeg and deno ship inside the app.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p vendor/bin
# The folder build of yt-dlp starts in a fraction of a second. The single-file build unpacks itself on every run.
curl -fL -o vendor/yt-dlp.zip https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos.zip
rm -rf vendor/bin/_internal && unzip -oq vendor/yt-dlp.zip -d vendor/bin && mv vendor/bin/yt-dlp_macos vendor/bin/yt-dlp && rm vendor/yt-dlp.zip
curl -fL -o vendor/bin/ffmpeg https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64
curl -fL -o vendor/ffmpeg.LICENSE https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/darwin-arm64.LICENSE
curl -fL -o vendor/deno.zip https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip
unzip -oq vendor/deno.zip -d vendor/bin && rm vendor/deno.zip
chmod +x vendor/bin/yt-dlp vendor/bin/ffmpeg vendor/bin/deno

./build.sh

STAGE=$(mktemp -d)
cp -R "$HOME/Applications/Snag.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f Snag.dmg
hdiutil create -volname Snag -srcfolder "$STAGE" -format ULMO -o Snag.dmg -quiet
rm -rf "$STAGE"
echo "Built $(pwd)/Snag.dmg"
