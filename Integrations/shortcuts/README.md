# Master Downloader in Shortcuts.app

These recipes use the `masterdl` tool inside the app.

There are no ready-made "Download" actions in Shortcuts yet. The app contains the code for them (`Sources/MasterDL/Features/RemoteIntents.swift`), but Shortcuts only finds such actions in apps built as an Xcode project.

## Recipes: "Run Shell Script"

In Shortcuts add the action **Run Shell Script** (Shell: `/bin/zsh`, Input: *Shortcut Input* → **as arguments**, or use `$1`). Master Downloader must be running.

CLI path used below: `/Applications/Master Downloader.app/Contents/Helpers/masterdl`

### Download a link
```zsh
"/Applications/Master Downloader.app/Contents/Helpers/masterdl" add "$1"
```
Combine with "Get URLs from Input" or "Get Clipboard" → pass the result as `$1`.

### Download audio (MP3)
```zsh
"/Applications/Master Downloader.app/Contents/Helpers/masterdl" add "$1" --audio mp3
```

### Clip a video (start, end)
Use "Ask for Input" twice (Text), then pass link, start, end as `$1 $2 $3`:
```zsh
"/Applications/Master Downloader.app/Contents/Helpers/masterdl" add "$1" --clip "$2-$3"
```
Times are `1:20`, `1:02:03` or seconds.

### Download and get the file back
Waits until it is finished and prints the saved path (add "Get File" / "Open File" after it):
```zsh
"/Applications/Master Downloader.app/Contents/Helpers/masterdl" add "$1" --wait
```

### List active downloads
```zsh
export NO_COLOR=1
M="/Applications/Master Downloader.app/Contents/Helpers/masterdl"
"$M" list --status downloading
"$M" list --status paused
```
Add "Show Result" or "Show Notification" afterwards.

### Pause / resume everything
```zsh
export NO_COLOR=1
M="/Applications/Master Downloader.app/Contents/Helpers/masterdl"
for st in downloading queued; do
  "$M" list --status $st --limit 500 | awk 'NR>1{print $1}' | while read id; do "$M" pause "$id"; done
done
```
Resume: the same with `--status paused` and `"$M" resume "$id"`.

## Recipe without the CLI: the `masterdl://` URL scheme

The app registers `masterdl://`. These open the app's own windows (a person still confirms):

- `masterdl://add?url=<percent-encoded link>` opens the Add window for that link
- `masterdl://clip?url=<percent-encoded link>&t=75` opens the clip editor at 75 seconds

In Shortcuts: **URL Encode** the link (Text → "URL Encode"), build `masterdl://add?url=<encoded>` and run **Open URLs**.
For a fully automatic download use the shell recipes above, or `curl` against the local API (token in `~/Library/Application Support/Master Downloader/api.json`, see the local API documentation, `docs/API.md`).

## Tips
- Share Sheet shortcut: set "Accept: URLs" in the shortcut's details, then the recipes above get the link as `$1`.
- Keep the quotes around `"$1"`: links contain `&` and `?`.
