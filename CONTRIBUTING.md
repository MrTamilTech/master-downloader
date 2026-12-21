# Contributing

Bug reports, fixes and ideas are welcome. For anything bigger than a small fix, open an issue first, so nobody does work that will not be merged.

## Set up

You need an Apple silicon Mac, Xcode 27 and Homebrew in `/opt/homebrew` (`Package.swift` uses that path).

```bash
brew install libtorrent-rasterbar ffmpeg deno
swift build
swift test
node --test Extension/chrome/tests/grab.test.mjs
```

`scripts/build-app.sh` makes the real app in `build/`. For Windows, see [Windows/README.md](Windows/README.md).

## Run a test copy

The app keeps its data in `~/Library/Application Support/Master Downloader`. To try your changes without touching your own downloads, give it another folder and other ports:

```bash
export MASTERDL_HOME="$(mktemp -d)"
echo '{"apiPort": 47950, "torrentPort": 47951, "watchClipboard": false}' > "$MASTERDL_HOME/settings.json"
.build/debug/MasterDL --background
```

In another terminal, set the same `MASTERDL_HOME` and use `.build/debug/masterdl-cli` to control it.

## Tests that use the network

`swift test` skips them. Turn them on one at a time:

| Variable | Tests |
|---|---|
| `MASTERDL_NET_TEST=1` | File downloads, mirrors, proxies |
| `MASTERDL_VIDEO_TEST=1` | Video downloads, clips, live streams |
| `MASTERDL_TORRENT_TEST=1` | A torrent of a freely licensed film |

Always set `MASTERDL_HOME` to an empty folder for these.

## What we look for

- **Small and focused.** One change per pull request, with a test when it fixes a bug or adds logic.
- **Light.** The app runs all day. No timers or animations while nothing is visible, and no new dependency without a good reason.
- **Plain words.** Short, simple English in the app and the docs. An error says what happened and what to do.
- **Explained in place.** A feature that needs setup shows its steps right there, with text people can copy.
- **Usable by everyone.** Light and dark mode, keyboard, and VoiceOver labels.
- **Settings in three places.** A new setting goes into `Settings.swift`, its Settings page, and the search list in `SettingsSearch.swift`.
- **API changes** go into [docs/API.md](docs/API.md), and the command line tool and MCP server if they make sense there.

We do not accept features that break copy protection (DRM), hide what the app does, or collect data about people.

By contributing, you agree that your work is under the [MIT licence](LICENSE). If you copy code from another project, say so and check that its licence allows it.

Please follow the [code of conduct](CODE_OF_CONDUCT.md). Report security problems [privately](SECURITY.md), not in an issue.
