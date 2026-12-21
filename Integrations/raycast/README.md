# Master Downloader for Raycast

Six Raycast Script Commands. They call the `masterdl` command-line tool inside the app, so Master Downloader must be running.

| Script | What it does |
|---|---|
| `download-clipboard.sh` | Downloads the link on the clipboard (file, video, playlist, magnet) |
| `download-mp3.sh` | Downloads only the audio (MP3) of the video link on the clipboard |
| `clip-clipboard.sh` | Downloads only part of the clipboard video. Arguments: start, end (`1:20`, `2:05`, or seconds) |
| `list-downloads.sh` | Shows running, queued and paused downloads |
| `pause-all.sh` | Pauses everything that is running or queued |
| `resume-all.sh` | Resumes every paused download |

## Install

1. Raycast → Settings → Extensions → **Script Commands** → **Add Directory**, choose this `Integrations/raycast` folder.
2. Search for "Master Downloader" in Raycast. Optionally give each command a hotkey.

The scripts use `/Applications/Master Downloader.app/Contents/Helpers/masterdl`. If the app lives somewhere else, set `MASTERDL_CLI` to the path of its `masterdl` helper (for example in your shell profile, or edit the `MDL=` line at the top of each script).

## Notes

- The scripts only read the clipboard; they never write to it.
- `list-downloads`, `pause-all` and `resume-all` parse the plain output of `masterdl list`, so they need no extra tools.
- Exit codes follow `masterdl`: if the app is not running you will see "Master Downloader isn't running" in Raycast.
