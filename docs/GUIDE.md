# Guide

What each part of Master Downloader does, and what to know before you use it. Steps for setting things up are also in the app, next to each setting.

- [Files](#files)
- [Networks](#networks)
- [Video and audio](#video-and-audio)
- [Torrents](#torrents)
- [Copied links](#copied-links)
- [Rules and actions](#rules-and-actions)
- [Feeds](#feeds)
- [Your phone](#your-phone)
- [Video editors](#video-editors)
- [Shortcuts and Raycast](#shortcuts-and-raycast)
- [Where things are kept](#where-things-are-kept)

## Files

A file is split into parts that download at the same time. If one part gets slow, a faster connection takes over its work. When a server does not allow this, the app uses one connection.

- **A link that ran out.** Many sites give links that stop working after a while. Press **Use a new link** on the download, open the page again, copy the new link and paste it. The app compares the size and a few pieces of the file with what you already have. If they match, it carries on from there. If not, it says so and leaves your download as it was.
- **Order.** Right-click a waiting download to start it next, or to move it up or down.
- **Free space.** The Add window shows how much is free where the file goes, and warns when it will not fit. Some sites do not tell the size before the download starts.
- **Mirrors.** Open a `.meta4` or `.metalink` link, or enter mirrors in the Add window under **Mirrors and proxy**. A mirror is used only if it has a file of the same size and can resume.
- **Checksums.** Enter one when you add a file, such as `sha256:…`. Metalink files bring their own.
- **Proxy.** One for everything in Settings > Networks, or one for a single download. HTTP and SOCKS5 work.
- **Schedule.** Let downloads run only between certain hours, and sleep or shut down the Mac afterwards.

## Networks

If your Mac is on Wi-Fi and Ethernet, or also on a phone's hotspot, one download can use them all. Turn each one on or off in Settings > Networks.

- **Speed limit** for each network, and one for everything.
- **Monthly data cap** for each network, useful for a phone plan. At the cap, the app moves to the other networks. If every network is at its cap, downloads continue, so do not rely on it as a hard stop. It counts file downloads made directly, not video, torrents or anything through a proxy.
- **On battery** you can set a lower speed.

## Video and audio

The app uses yt-dlp, so it works with the sites yt-dlp supports.

- **Clips.** Mark a start and an end in the clip editor. Add more parts and each becomes its own file. **Fast cut** starts at the nearest place the video allows, so it may begin a little early. **Exact cut** cuts where you say, and takes a little longer because it converts the video.
- **Sound language.** Some videos have sound in several languages. Choose one under **Sound in** in the Add window or the clip editor. The language is added to the file's name.
- **Chapters.** Pick chapters as clips, or save one file for each.
- **Live streams.** Record from now or from the beginning, with a time limit if you like. Use **Stop recording** to end it, and the file will play.
- **Subtitles.** Saved inside the video. You can also ask for a translation if the site offers one. Sites limit this, so it sometimes fails. The video is still saved.
- **Sites that need a login.** Use the browser extension, or choose a browser in Settings > Video and clips to read its cookies.

### Subtitles from speech

This runs on your Mac, and nothing is uploaded.

1. Install whisper.cpp: `brew install whisper-cpp`
2. In Settings > Video and clips, press the button that downloads the model (about 142 MB).
3. Right-click a finished video and choose **Transcribe to subtitles**.

The subtitles are saved as a `.srt` file next to the video.

## Torrents

- **Play now.** Plays a video while it downloads, in IINA, VLC or QuickTime Player. It downloads the parts you are about to watch first.
- **Create.** Make a `.torrent` from a file or folder, and share it right away if you like.
- **Seeding** stops at the ratio in Settings > Torrents, 1.0 at first.
- **Blocklist.** Enter the address of a list in the eMule `.dat`, PeerGuardian or plain range format. IPv4 only.
- **Encryption.** Prefer, require or off.
- **Proxy.** Peers and trackers go through your proxy. DHT, local discovery and UPnP do not, so a proxy alone does not hide your address.

**Search** works with indexers that offer the Torznab format, such as your own Jackett or Prowlarr. Add their address and key in Settings > Torrents. None are included.

## Copied links

When you copy a link to a file or video, a card appears in the corner. Choose its place and how long it stays in Settings > Copied links, or turn it off. The app can also start such downloads by itself.

The panel keeps a history of what you copied. It skips password managers. The history stays on your Mac, and you can turn it off.

## Rules and actions

**Rules** decide what happens to a new download from its site, type, extension, size or address. The first rule that fits is used. A rule can choose the folder, quality, format, speed and name, or add the download paused.

**After a download**, for everything or for one rule, the app can rename, unpack, run a script, copy or move the file, or send it to iCloud Drive, another cloud folder or AirDrop. Torrents are never renamed or moved.

- zip and tar files unpack out of the box. For rar and 7z, install `unar` or `7z` with Homebrew.
- Cloud folders are those in Finder's sidebar. If you use rclone, its remotes are listed too.

**Names** can use: `{title}` `{date}` `{time}` `{site}` `{quality}` `{kind}` `{ext}` `{id}` `{n}`. An existing file is never overwritten.

**Scripts** run with `/bin/zsh`, in the file's folder, for at most 10 minutes. They get:

| Variable | Value |
|---|---|
| `MDL_PATH` | The finished file |
| `MDL_TITLE`, `MDL_URL`, `MDL_KIND`, `MDL_SITE` | About the download |

```bash
echo "$MDL_TITLE" >> ~/Desktop/downloads.txt
```

## Feeds

Paste the address of a podcast, an RSS feed, a torrent feed or a video channel. The app checks it at the interval you choose and downloads new entries. Include and exclude filters match the title. Entries that were there when you added the feed are left alone, unless you ask for them.

## Your phone

In Settings > Phone and editors, turn on the phone page and scan the code with your phone. Both must be on the same Wi-Fi. You can add links, and pause, resume or remove downloads.

- It is off until you turn it on, and it answers only devices on your own network that have the key.
- A phone cannot choose where files are saved.
- It is not encrypted. Do not use it on public Wi-Fi.
- If someone else got the link, make a new key. Every phone is then signed out.

## Video editors

Set these up in Settings > Phone and editors. They send finished files to a bin called "Master Downloader".

| Editor | What you get | Needs |
|---|---|---|
| [DaVinci Resolve](../Integrations/resolve/README.md) | A window inside Resolve | Any edition |
| | Send finished files from the app, or automatically | Resolve Studio |
| [Premiere Pro](../Integrations/premiere/README.md) | A panel | Version 25 or newer, and Adobe's UXP Developer Tool |
| [After Effects](../Integrations/aftereffects/README.md) | A panel | Permission for scripts to use the network |

The Premiere Pro and After Effects panels have not been tested in those apps yet. Please report what you find.

## Shortcuts and Raycast

- [Recipes for Apple's Shortcuts app](../Integrations/shortcuts/README.md)
- [Raycast commands](../Integrations/raycast/README.md)
- [Command line](CLI.md)

## Where things are kept

| What | Where |
|---|---|
| Finished files | Your Downloads folder, or the folder in Settings > General |
| Settings, list, feeds, statistics, log | `~/Library/Application Support/Master Downloader` |

The app looks on GitHub for a new version shortly after it starts and then once a day, and tells you when there is one. It does not install it. You can turn this off, or look right away, in Settings > General.

To remove the app, quit it from the menu bar, then delete it and that folder.
