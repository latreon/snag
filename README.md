<p align="center">
  <img src="docs/icon.png" width="128" alt="Snag app icon">
</p>

<h1 align="center">Snag</h1>

<p align="center">
  A small native Mac app that saves YouTube videos to your Downloads folder.<br>
  Paste a link, pick a quality, press Download. No websites, no ads, no pop-ups.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="540" alt="Snag showing a video with quality options from 4K to audio only">
</p>

## Features

- **Paste and go.** Copy a YouTube link, open Snag, and it pastes and looks up the video by itself.
- **Every quality YouTube offers.** From 144p up to 4K and 8K, plus audio only as MP3.
- **Real file sizes.** Each quality shows its size before you download.
- **Files that play on a Mac.** Snag picks formats that QuickTime can play.
- **Live progress.** Percent, speed and time left, with a Cancel button.
- **Clean Downloads folder.** Partial files stay in a temp folder. Cancel or quit, and nothing half-done is left behind.
- **Native and light.** One SwiftUI window, a few hundred lines of code, no Electron.
- **Keyboard friendly.** Return looks up the link, then Return again starts the download.

## Download

Get `Snag.dmg` from [GitHub Releases](https://github.com/latreon/snag/releases/latest/download/Snag.dmg) or https://snag-steel-eta.vercel.app. It needs macOS 15 or newer and a Mac with Apple silicon. Everything Snag needs is inside the app, and you don't need Homebrew.

1. Open `Snag.dmg` and drag Snag to Applications.
2. Snag isn't notarized by Apple, and macOS blocks the first open. Open System Settings, go to Privacy & Security, and press **Open Anyway** next to Snag. You can also run:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Snag.app
   ```

The website also has a box for links. Paste a link there, press **Open in Snag**, and the app opens with that link. It uses a `snag://open?url=...` link, and the download still runs on your Mac.

## Build from source

You need:

- macOS 15 Sequoia or newer
- A Mac with Apple silicon (M1 or newer)
- [Homebrew](https://brew.sh)
- Xcode Command Line Tools (`xcode-select --install`)

1. Install the download tools:

   ```sh
   brew install yt-dlp ffmpeg
   ```

   `yt-dlp` does the downloading. `ffmpeg` joins the video and audio into one file and makes MP3s. Homebrew also installs `deno`, which `yt-dlp` needs for YouTube.

2. Clone and build:

   ```sh
   git clone https://github.com/latreon/snag.git
   cd snag
   ./build.sh
   ```

   The app is built to `~/Applications/Snag.app`. Open it from Spotlight, Launchpad or Finder.

To update later, run `git pull` and `./build.sh` again.

To make the DMG for the website, run `./package.sh`. It downloads yt-dlp, ffmpeg and QuickJS into `vendor/`, builds the app with them inside, and writes `Snag.dmg`. The DMG uses QuickJS instead of Deno for YouTube's JavaScript checks, which keeps it near 49 MB.

## How to use

1. Copy a YouTube link. Normal links and `youtu.be` short links both work.
2. Open Snag. It pastes the link for you. You can also paste with the **Paste** button or type it in.
3. Pick a quality. The highest one is selected by default.
4. Press **Download** or Return.
5. When it is done, press **Open** to play it or **Show in Finder** to see the file.

Files are saved to `~/Downloads` with the video title as the file name. Closing the window quits Snag and stops any running download.

## Use it in your browser

Snag also has a web version. It runs on your Mac and works in any browser.

```sh
./serve.sh
```

Open http://localhost:8080, paste a link, pick a quality and press **Download**. The file goes to your browser's downloads.

To use it from your phone or another computer on the same Wi-Fi:

```sh
./serve.sh lan
```

It prints an address like `http://192.168.1.20:8080/?key=…`. Open that on the other device. The key is new each time the server starts, and devices without it get an error. macOS may ask to allow incoming connections for Python. The connection isn't encrypted, so someone on the same Wi-Fi could still read the key. Only use `lan` on networks you trust.

Press Ctrl+C to stop the server. It deletes its temp files on the way out. The web version needs the same tools as the app (`yt-dlp` and `ffmpeg`) and Python 3, which comes with the Xcode Command Line Tools. It doesn't need the Mac app to be built.

## Quality and formats

YouTube stores most videos as separate video and audio streams. Snag downloads the best match for your choice and joins them into one file.

| Choice | Video | Audio | File |
| --- | --- | --- | --- |
| 144p to 1080p | H.264 | AAC | MP4 |
| 1440p, 4K, 8K | AV1 if your Mac can decode it in hardware, otherwise VP9 | AAC | MP4 |
| Audio | none | best available, converted | MP3 |

YouTube has no H.264 above 1080p. Macs with an M3 chip or newer decode AV1 in hardware, and QuickTime plays those files fine. On M1 and M2 Macs, 1440p and 4K come as VP9. Those files play in [IINA](https://iina.io) or [VLC](https://www.videolan.org), but not in QuickTime.

Sizes are estimates from YouTube. In tests they were within 0.3% of the real file.

## Troubleshooting

**"yt-dlp is missing"**
Only source builds can show this. Install it with `brew install yt-dlp`. Snag looks for it inside the app first, then in `/opt/homebrew/bin` and `/usr/local/bin`.

**A download fails that worked before**
YouTube changes often, and `yt-dlp` ships fixes quickly. If you use the DMG, download the newest Snag from the website. If you built from source, update it:

```sh
brew upgrade yt-dlp
```

**"Sign in to confirm your age" or private videos**
Snag doesn't sign in to YouTube. Age-restricted, private and members-only videos don't work.

**A 4K file plays without picture in QuickTime**
Your Mac has no AV1 hardware decoder. See [Quality and formats](#quality-and-formats). Open the file in IINA or VLC, or pick 1080p.

## How it works

Snag is a thin native front end for [yt-dlp](https://github.com/yt-dlp/yt-dlp).

1. **Look up.** Snag runs `yt-dlp -J` on the link and reads the JSON: title, channel, length, thumbnail and every available format.
2. **Pick formats.** For each resolution it ranks the video streams: H.264 first, then AV1 when `VTIsHardwareDecodeSupported` says the Mac can decode it, then the rest. Ties go to the larger file, which is usually the better bitrate. Resolution means the shorter side of the video, the same way `yt-dlp` ranks it, which keeps vertical videos correct.
3. **Download.** Snag runs `yt-dlp` with the chosen format plus the best M4A audio, merged into MP4. A custom progress template prints one line per update, and Snag turns those lines into the progress bar. Video and audio are two downloads, and the bar covers both.
4. **Finish.** Partial files go to a temp folder, and `yt-dlp` moves the final file to Downloads only when it is complete.

Apps opened from Finder get a short `PATH`. Snag puts its own `bin` folder first, then the Homebrew folders. Without that, `yt-dlp` can't find `ffmpeg` and its JavaScript runtime (QuickJS in the DMG, `deno` from Homebrew in source builds).

## Project layout

| File | What it does |
| --- | --- |
| `main.swift` | The whole app: the download model, the `yt-dlp` calls and the SwiftUI views |
| `icon.swift` | Draws the app icon in code and packs it into `AppIcon.icns` |
| `build.sh` | Compiles the app, makes the icon, writes `Info.plist`, signs it and installs it to `~/Applications` |
| `package.sh` | Downloads yt-dlp, ffmpeg and QuickJS, builds the app with them inside and makes `Snag.dmg` |
| `web/server.py` | The web version's server. It uses only the Python standard library and runs `yt-dlp` with the same format rules as the app |
| `web/index.html` | The web version's page |
| `serve.sh` | Starts the web version |
| `docs/` | The landing page and the images for this README |

There is no Xcode project. `build.sh` calls `swiftc` directly, and the app is signed ad hoc for your own Mac.

## Uninstall

Drag Snag from Applications to the Trash. For a source build:

```sh
rm -rf ~/Applications/Snag.app
```

You can also remove the tools if nothing else uses them: `brew uninstall yt-dlp ffmpeg`.

## Please download responsibly

Only download videos you own or have permission to save, and follow YouTube's Terms of Service and the copyright laws where you live. Snag is a personal tool and is not affiliated with YouTube or Google.

## License

[MIT](LICENSE)
