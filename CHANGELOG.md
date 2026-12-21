# Changelog

Versions follow [semantic versioning](https://semver.org).

## 3.2.0

- A link that ran out no longer means starting over: **Use a new link** checks that the new link leads to the same file, then carries on from where it stopped
- The app tells you when a new version is out, with the steps to update. It never installs anything by itself, and you can turn the check off
- Videos with sound in several languages: choose which one you want
- Waiting downloads can be moved up, down, or to the front with **Start next**
- The Add window shows how much space is free, and warns when a download will not fit
- Resuming is safer: a file that changed on the server is noticed by its date too, not only by its size and tag
- Command line, API and MCP: `link`, `move` and the sound language

## 3.1.0

- New look on Mac and Windows: frosted glass, a colour for each kind of file, and progress bars that glow
- Every download is a card of its own, with its folder on it. Click the folder to show it
- Remove is on every card, and Select removes several at once. It says what happens to the files
- Mac: buttons to show one kind of file, and Select in the menu bar panel too
- Mac: bars can use one colour for all, in Settings, Look

## 3.0.0

The first public release.

- New design: a panel in the menu bar, a small card for copied links, and a single window with one column
- Every feature that needs setting up now explains its steps in place
- File downloads over several connections and networks, with mirrors, checksums, limits and schedules
- Video and audio from sites supported by yt-dlp, with clips, chapters, subtitles, playlists and live recording
- Torrents: file choice, play while downloading, creation, blocklist and search of your own indexers
- Rules, actions after a download, feeds and statistics
- Browser extension 3.0.0, a page for your phone, and panels for three video editors
- Command line tool, local API and MCP server
- Windows version (beta)
