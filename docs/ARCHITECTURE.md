# How it works

Master Downloader is a native Mac app in Swift, with a small C++ part for torrents. The Windows app is separate code (Rust and Tauri) that offers the same local API.

## The parts

```text
Browser extension ─┐
masterdl, MCP ─────┤  local API        ┌─ SegmentedDownloader   files
Editor panels ─────┼─ 127.0.0.1 ─┐     │
Phone page ────────┘  (RemoteServer)   ├─ VideoEngine            yt-dlp, ffmpeg
                                 ├─ DownloadManager
Menu bar panel ──┐               │     ├─ TorrentEngine          libtorrent
Corner card ─────┼─ AppModel ────┘     │
Window ──────────┘                     └─ Automation             rules, actions, feeds
```

| Folder | What is in it |
|---|---|
| `Sources/MasterCore` | Everything that downloads, with no user interface |
| `Sources/MasterDL` | The Mac app's interface, in SwiftUI and AppKit |
| `Sources/MasterCLI` | The `masterdl` tool and the MCP server. It only talks to the local API |
| `Sources/CTorrent` | A small C interface around libtorrent |
| `Extension/chrome` | The browser extension. Plain JavaScript, no build step |
| `Integrations` | Panels and scripts for other apps |
| `Windows` | The Windows app |

## From link to file

1. **`LinkResolver`** finds out what a link is. Magnet links and `.torrent` files go to the torrent engine, known video sites to yt-dlp. For anything else it asks the server, and if it gets a web page it lets yt-dlp look for media on it.
2. **`DownloadManager`** owns the list of jobs. It applies rules, decides what may start now (number of downloads, schedule), starts the right engine and saves the list to `jobs.json`. It runs on the main actor, so the interface can read it directly.
3. An engine does the work and reports progress.
4. **`Automation`** runs the actions for finished downloads.

## Files

`SegmentedDownloader` speaks HTTP/1.1 itself (`HTTPConnection`, on Apple's Network framework), because that is how a connection can be tied to one network interface.

- The file is divided into ranges. Each connection takes one. When a connection is free, it takes half of the range that would take longest.
- Near the end, a slow range may be fetched twice, and the first to finish wins. This avoids waiting for one slow connection.
- `NetworkMonitor` lists the usable interfaces. `RateLimiter` and `DataCap` hold back those with a limit.
- Mirrors are extra sources for the same ranges. A source that fails three times is dropped.
- With a proxy, one path is used and connections are not tied to an interface.

## Video

`VideoEngine` runs `yt-dlp` and reads its progress. Clips use yt-dlp's sections, so only the needed part is downloaded. ffmpeg joins, converts and cuts. deno runs the JavaScript some sites need.

The app uses its own copy of yt-dlp, fetched from GitHub on first launch, or one that is already installed. `Features/VideoExtras.swift` has transcription and chapter splitting.

## Torrents

`TorrentEngine` calls libtorrent through `ctorrent.h`, which passes JSON in and out. The session starts when the first torrent is added. **Play now** (`TorrentStream`) is a small server on `127.0.0.1` that gives a video player the bytes it asks for, after telling libtorrent to fetch those pieces first.

The compiler flags in `Package.swift` must match the ones libtorrent was built with (`pkg-config --cflags libtorrent-rasterbar`). If they differ, the app can crash in strange ways. CI checks this.

## The interface

| Folder in `Sources/MasterDL` | What |
|---|---|
| `Main` | The window, adding downloads, `AppModel` |
| `Panel` | Menu bar panel, corner card, clipboard history |
| `Clip` | Clip editor |
| `Settings` | Settings, search in settings, global shortcuts |
| `Features` | Torrent search, feeds, statistics, rules, editors, phone |
| `Kit` | Shared parts and colours |

Each download is a card of its own, in the colour of its kind of file (`FileLook` in `Main/Theme.swift`). The glass, the glowing buttons and the progress bar are in `Kit/Glass.swift`: only windows and bars blur what is behind them, and Core Animation moves the shine of a running bar. Views that are not visible do not update, so the app costs next to nothing in the background.

## Who can control the app

- **Local API** (`APIServer`): only on `127.0.0.1`. It needs the token in `api.json`, or an `Origin` that only a browser extension can have. See [API.md](API.md).
- **Phone page** (`RemoteServer`): off by default. It accepts private network addresses only, needs its own key, passes on only a few API calls, and removes fields that choose where files are written.
- **`masterdl://` links** open a window. They never start a download by themselves.

## Windows

`Windows/src-tauri/src` has three parts: `engine` (files, list, API), `media` (yt-dlp, torrents) and `platform` (windows, tray, clipboard). `Windows/ui` is plain HTML and JavaScript. More in [Windows/ARCHITECTURE.md](../Windows/ARCHITECTURE.md). Torrents use librqbit, with [one change](../Windows/vendor/librqbit/NOTICE-MODIFICATIONS.md) that ties connections to a network.

## Tests

`swift test` covers the core without the network. Live tests are [opt-in](../CONTRIBUTING.md#tests-that-use-the-network).
