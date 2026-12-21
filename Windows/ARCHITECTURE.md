# How Master Downloader for Windows is built

Tauri v2: a Rust backend and plain HTML, CSS and JavaScript pages. No framework, no bundler, no build step for the pages.

| Path | What |
|---|---|
| `src-tauri/src/model.rs` | shared types: `Job`, `AddRequest`, `Settings`, `Event`; `data_dir()` and `api_port()` |
| `src-tauri/src/engine/` | the list of downloads, the file downloader, networks, file types, storage, the local API |
| `src-tauri/src/media/` | yt-dlp, ffmpeg and torrents |
| `src-tauri/src/platform/mod.rs` | start-up, windows, tray, shortcut, start with Windows, notifications |
| `src-tauri/src/platform/surfaces.rs` | the tray panel and the corner card |
| `src-tauri/src/platform/push.rs` | sends changes to the pages, at most once a second, only to windows on screen |
| `src-tauri/src/platform/commands.rs` | the commands the pages call |
| `src-tauri/src/platform/clipboard.rs` | clipboard read and write, and the watcher for copied links |
| `ui/` | `index` (main window), `add`, `settings`, `panel`, `card`; `common.js` and `style.css` are shared; `mock.js` is fake data for a browser |

## Rules

- It must compile and run on macOS too, for development. Windows-only code goes behind `#[cfg(windows)]` with a fallback.
- Titles, links and error texts come from outside. Pages put them in as text (`h()` in `common.js`), never as HTML.
- A window that is not on screen does no work: no timers, no events, no animations. Nothing in a page polls faster than once a second.
- Never hard-code the data folder or the port. Use `model::data_dir()` and `model::api_port()`.
- Child processes on Windows need `CREATE_NO_WINDOW`, or a console flashes.
- Create windows off the main thread (see `background()` in `platform/mod.rs`). WebView2 can deadlock otherwise.
- The content security policy blocks `style="..."` attributes. Set styles from JavaScript or use a class.
- Text is short, plain English.

## How the windows work

- **Main:** hidden when closed. After two minutes out of sight it is released to give its memory back, and built again when it is needed. When Windows starts the app without a window, it is not built at all.
- **Add** and **Settings:** created when opened, gone when closed.
- **Panel:** frameless, above the tray. Opens on a tray click or a double press of the shortcut and closes when it loses focus.
- **Card:** frameless, at the bottom right. Shown with `SW_SHOWNOACTIVATE`, so it never takes the focus from the app in use. The page measures itself and calls `card_fit` (the panel: `panel_fit`); only then does Rust place and show the window.
- **Events to a page:** `md-event` (`jobs`, `removed`, `settings`), `wake` (the window is back, load the list again), and one or two per window, such as `panel-open`, `card`, `add-prefill`, `settings-go`.
- **Shortcut:** one press waits 380 ms for a second one. Once opens the window with Add, twice opens the panel.
- **Quitting:** closing windows never ends the app. Only Quit in the tray does, or closing the main window when "Keep running when the window is closed" is off.
- The setting for the corner card is stored under its old name, `island`, so settings from version 2 keep working.
