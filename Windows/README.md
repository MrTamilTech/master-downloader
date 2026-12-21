# Master Downloader for Windows

Downloads files, videos from 1000+ sites, clips, playlists and torrents. It can use several networks at once, such as a cable and Wi-Fi.

## Using it

- **Install or update:** run the setup file from the Releases page. It installs for your user only and needs no administrator. If Master Downloader is already there, it is replaced, and your settings and list stay.
- **First start:** the app downloads yt-dlp and ffmpeg (about 160 MB) from their projects. Videos need both.
- **Add a download:** paste a link in the box at the bottom and press Enter. **Add** lets you choose quality, audio only, clips, playlist videos and the folder first. You can also drop links and `.torrent` files on the window.
- **See more:** click a download to open it in place: the speed of each network, the files of a torrent, and everything you can do with it. Right-click shows the same actions.
- **Find and filter:** type in the same box to search. **Show** filters by state or kind.
- **A link that ran out:** press **New link** on the failed download and paste a fresh one. If it is the same file, the download carries on from where it stopped.
- **Order:** open or right-click a waiting download to start it next, or to move it up or down.
- **Sound language and free space:** **Add** shows both. The language appears when a video has more than one.
- **New versions:** the app tells you when one is out. It looks on GitHub when it starts and once a day. Settings, About turns this off.
- **Copied links:** copy a link in any app and a small card appears at the bottom right of the screen. It goes away by itself and never takes the focus.
- **Tray:** click the tray icon for a panel with what is running, what just finished and the links you copied. Right-click it for the menu. Closing the window keeps downloads going.
- **Shortcut:** `Ctrl+Alt+D` in any app adds a link. Pressed twice quickly, it opens the tray panel.
- **Chrome and Edge:** Settings, Browser has the steps, with the addresses and the folder ready to copy. The extension comes with the app.
- **Your data:** `%APPDATA%\Master Downloader` holds settings, the list and yt-dlp. The local address for the extension and your own scripts is `http://127.0.0.1:47913`.

## Developing

You can build everything on a Mac. `ARCHITECTURE.md` explains how the code is put together.

```bash
cd Windows/src-tauri
cargo check                                              # Mac
cargo test
cargo xwin check --target x86_64-pc-windows-msvc         # Windows
MASTERDL_HOME=/tmp/mdl cargo run                         # run on the Mac with its own data folder
MASTERDL_HOME=/tmp/mdl MASTERDL_MOCK=1 cargo run         # pages with fake data (=light or =dark sets the theme)
../scripts/build-windows.sh                              # installer, in Windows/dist/
```

- `build-windows.sh` needs `brew install makensis`, `cargo install cargo-xwin tauri-cli` and `rustup target add x86_64-pc-windows-msvc`. It runs `scripts/fetch-tools.sh` first when `tools/bin` is empty.
- **Pages in a browser:** open `ui/index.html`, `add.html`, `settings.html`, `panel.html` or `card.html`. `mock.js` stands in for the backend. Useful: `?theme=dark`, `index.html?empty=1`, `settings.html#browser`, `card.html?mode=flash`, `add.html?add=<link>&action=clip`.
- **Test hook:** start with `MASTERDL_TEST_CTL=<file>` and write one of these lines to the file: `main`, `hide main`, `add [url]`, `clip <url>`, `settings [section]`, `panel`, `hide panel`, `card link <url>`, `card flash`, `hide card`, `quit`.
