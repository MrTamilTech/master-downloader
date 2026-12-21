<p align="center"><img src="docs/logo.png" width="96" alt=""></p>

# Master Downloader

A free download manager that lives in the menu bar. It downloads files over several connections and several networks at once, saves video and audio from [sites supported by yt-dlp](https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md), cuts out just the part you need, and handles torrents.

![The main window](docs/images/main-window.png)

It is for people who download a lot and want one quiet app for it: video editors collecting clips, people on slow or shared connections, and anyone who wants to script downloads or hand them to an AI assistant.

It runs on Macs with Apple silicon. A Windows version is in this repository too. It is a beta.

## What it does

**Files**
- Splits a file over many connections, and over several networks at once (Wi-Fi, Ethernet, a phone's hotspot) to add up their speed
- Pause and resume, also after a restart, when the server allows it
- When a link runs out, give the download a fresh one. It checks that the file is the same and carries on
- Decide which waiting download starts next
- Shows the free space before you start, and warns when it is not enough
- Mirrors through Metalink files, checksums, speed limits, a schedule, and a monthly data cap for each network

**Video and audio**
- Quality, format, sound language, subtitles, whole playlists or only the entries you pick
- Clip editor: save one or more parts of a video without keeping the rest
- Split a video by its chapters, record live streams, save only the sound
- Turn speech into subtitles on your own computer with Whisper (you install whisper.cpp, the app helps with the rest)

**Torrents**
- Choose files, play a video while it downloads, create torrents, use a blocklist
- Search the torrent indexers you add yourself. None are included

**Around it**
- Copy a link and a small card in the corner offers to download it
- A browser extension for Chrome and other Chromium browsers
- Rules, actions after a download, and feeds (RSS, podcasts)
- A page for your phone on the same Wi-Fi, off until you turn it on
- Panels for DaVinci Resolve, Premiere Pro and After Effects
- A command line tool, a local API and an MCP server for AI assistants

The [guide](docs/GUIDE.md) explains each of these.

| | |
|---|---|
| ![The panel under the menu bar icon](docs/images/menu-panel.png) | ![The card that appears when you copy a link](docs/images/link-card.png) |
| ![The clip editor](docs/images/clip-editor.png) | ![Settings](docs/images/settings.png) |

The video in the pictures is [Sintel](https://durian.blender.org), © copyright Blender Foundation, CC BY 3.0.

## Install on a Mac

You need a Mac with Apple silicon (M1 or newer). The app's own code runs on macOS 15 or newer, but a ready-made build also contains libraries made for the macOS version it was built on. The release notes say which version that is.

**New install or update, the short way.** Open Terminal, paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/MrTamilTech/master-downloader/main/scripts/install-mac.sh | bash
```

It downloads the newest release, checks it, and puts it in Applications. An older Master Downloader is replaced. Your settings, list and unfinished downloads stay. You can [read the script](scripts/install-mac.sh) first.

**By hand:**

1. Quit Master Downloader if you have it: menu bar icon, then **Quit**.
2. Download the `-mac.zip` from this repository's **Releases** page and open it.
3. Drag **Master Downloader** into your Applications folder. If macOS asks, choose **Replace**, not Keep Both.
4. Open it. macOS says it could not check the app for malicious software, because the app is not notarized by Apple. Click **Done**.
5. Open **System Settings > Privacy & Security** and scroll down to **Security**. Next to the message about Master Downloader, click **Open Anyway**. If the button is not there, do step 4 again.
6. Click **Open Anyway** again and enter your password. You only do this once for each version you install.

Only do this for a copy you downloaded from this repository. If you would rather not, [build it yourself](#build-it-yourself): an app you built on your own Mac opens normally.

The first time it runs, the app downloads yt-dlp. Everything else it needs is inside.

## Install on Windows (beta)

Download the `-windows-setup.exe` from the **Releases** page and run it. Windows may say it protected your PC, because the app is not signed: click **More info**, then **Run anyway**. If Master Downloader is already installed, this updates it and keeps your settings and list.

## First steps

1. Click the icon in the menu bar. Paste a link and press Return.
2. Or copy a link in any app. A card appears in the corner: download it, cut a clip, or save only the sound.
3. Finished files are listed in the panel. Click one to open it, or drag it into another app.
4. **Open window** shows everything, with torrent search, feeds and statistics.

Closing the window keeps the app in the menu bar. To stop it, choose Quit from the menu bar icon.

Shortcuts that work everywhere: <kbd>⌥⌘D</kbd> shows the panel, <kbd>⌥⌘V</kbd> downloads the link you copied. You can change them in Settings > Shortcuts.

## Browser extension

The extension adds a button on videos, right-click items, and can hand Chrome's own downloads to the app. It is not in the Chrome Web Store, so you load it from the app:

1. In Master Downloader, open **Settings > Browser and AI** and follow the steps there. They open the extension's folder for you.
2. In Chrome, open `chrome://extensions` and turn on **Developer mode**.
3. Click **Load unpacked** and choose that folder.

It also works in Edge, Brave, Arc and other Chromium browsers. It needs access to all sites, and to cookies so that downloads that need your login work. It sends them only to the app on your computer.

## AI assistants, command line and API

Master Downloader has an MCP server, so an AI assistant can download things for you. For Claude Code:

```bash
claude mcp add masterdl -- "/Applications/Master Downloader.app/Contents/Helpers/masterdl" mcp
```

For other assistants, `masterdl mcp-config` prints what to paste. The same tool works in the terminal:

```bash
alias masterdl='"/Applications/Master Downloader.app/Contents/Helpers/masterdl"'
masterdl add https://example.com/file.zip --wait
masterdl add https://example.com/video --clip 1:20-2:05
masterdl list
```

More: [command line and MCP](docs/CLI.md), [local API](docs/API.md).

## Privacy

Everything stays on your computer. There is no account, no telemetry, no analytics and no server of ours. Your downloads, settings and copied links are stored in `~/Library/Application Support/Master Downloader`.

This is everything the app connects to without being asked each time:

| Connects to | When | Turn it off |
|---|---|---|
| github.com | To download yt-dlp on first launch, then once a day at most, at launch, to update it | Settings > Video and clips, for the updates |
| github.com | To see whether a newer version of the app is out: shortly after it starts, then once a day | Settings > General, on Windows Settings > About |
| The site of a link you copy | To show its title and size on the card in the corner | Settings > Copied links |
| The site of a video you download | To show its small picture in the list | On the Mac, not done while a proxy is set |
| Your feeds | At the interval you set | Remove the feed |
| Trackers, peers and public DHT servers | While you have unfinished or seeding torrents | Settings > Torrents |
| Your blocklist's address | Once a day, only if you entered one | Settings > Torrents |

Everything else happens because you asked: downloading a link, loading a preview, testing a proxy (this contacts apple.com), or getting the Whisper model (from huggingface.co). With SponsorBlock on, which it is not by default, yt-dlp asks the SponsorBlock service about the video.

In a torrent, other people can see your IP address. That is how torrents work.

The app looks at the clipboard to notice links and to keep a history of what you copied, on your computer only. It skips what password managers mark as secret. You can turn both off.

## Use it responsibly

- Download only what you have the right to: your own work, public domain and openly licensed material, or anything you have permission for.
- Follow the terms of the sites you use. Some do not allow downloading.
- Master Downloader does not break copy protection (DRM), and we do not accept changes that add this.

You are responsible for what you download.

## Known limits

- Apple silicon only. No Intel Macs.
- The app is not notarized, so macOS asks you to confirm it once.
- The app tells you when a new version is out, but does not install it. You do that yourself.
- The Windows app is a beta. It is built on a Mac and tested on GitHub's Windows machines, and has had little use on people's own PCs. It has fewer features: see [Windows](Windows/README.md).
- Sites change. When one stops working, an update of yt-dlp usually fixes it.
- Several networks at once only help when one network is the bottleneck, not the server.

## Build it yourself

You need an Apple silicon Mac, Xcode 27 and [Homebrew](https://brew.sh) in `/opt/homebrew`.

```bash
brew install libtorrent-rasterbar ffmpeg deno
git clone <this repository's address> master-downloader
cd master-downloader
scripts/build-app.sh
open "build/Master Downloader.app"
```

`scripts/build-app.sh --install` also replaces the copy in `/Applications`. For development and tests, see [CONTRIBUTING.md](CONTRIBUTING.md). For how it works inside, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Credits

Master Downloader stands on other people's work: [yt-dlp](https://github.com/yt-dlp/yt-dlp), [FFmpeg](https://ffmpeg.org), [libtorrent](https://www.libtorrent.org), [Deno](https://deno.com), and on Windows [librqbit](https://github.com/ikatson/rqbit) and [Tauri](https://tauri.app).

Inspired by other download managers, including Plexo (MIT).

## Licence

[MIT](LICENSE). The app includes software under other licences, such as a GPL build of ffmpeg: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Its source code is attached to every release.
