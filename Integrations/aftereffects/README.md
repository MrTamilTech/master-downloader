# Master Downloader panel for After Effects

A dockable ScriptUI panel: link, Video, Sound only or Clip (start and end), quality, **Download and import**. **Setup help** shows the steps below in the panel.
It runs the `masterdl` command-line tool inside Master Downloader.app (`--wait`), reads the file path it prints
and imports the file into the open project.

## Install

Easiest: Master Downloader > Settings > Phone and editors > **Install After Effects panel**.

Manual: copy `Master Downloader.jsx` to

    /Applications/Adobe After Effects <version>/Scripts/ScriptUI Panels/

(that folder may need an administrator password), restart After Effects, then Window > **Master Downloader.jsx**.

## Required preference

After Effects > Settings > **Scripting & Expressions** > enable **Allow Scripts to Write Files and Access Network**.
The panel needs it for `system.callSystem`; it tells you if it is off.

## Notes

- Master Downloader.app must be installed in /Applications and running.
- After Effects is busy while the download runs (callSystem blocks). Use short clips, or download in Master Downloader
  first and import normally for big files.
- Sound only is saved as WAV. Clip start/end accept seconds or m:ss.
