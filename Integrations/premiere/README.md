# Master Downloader panel for Premiere Pro (UXP)

A dockable panel: paste a link, choose Video, Sound only or Clip (In and Out) and quality, press **Download and import**.
The file is downloaded by Master Downloader.app (must be running) and imported into the active project, in a bin
named "Master Downloader". Optional: also insert it into the active sequence at the playhead.

Needs Premiere Pro 25.0 or newer (UXP plugins).

## Load it (development)

1. Install **UXP Developer Tool** from Creative Cloud (Apps > All apps > Developer tools).
2. Open Premiere Pro. In UXP Developer Tool: **Add Plugin...** and pick this folder's `manifest.json`.
3. Click **Load** (or Load & Watch). Premiere: Window > Extensions (UXP) > Master Downloader.

## Package it

In UXP Developer Tool: the plugin's **...** menu > **Package** creates `com.masterdownloader.premiere.ccx`.
Double-click the `.ccx` to install it with Creative Cloud (unsigned/personal packages may need
"Allow unsigned" in UXP Developer Tool settings).

## API token (one-time)

The panel shows these steps until it is connected. Two ways, both stored in the panel's localStorage:

- **Paste**: in Master Downloader, Settings > Phone and editors > "Copy API token", paste it in step 2 of the panel and press Save.
  This is the most reliable option.
- **Choose api.json**: pick `~/Library/Application Support/Master Downloader/api.json` in the file dialog
  (press Cmd+Shift+G to type the path). The panel reads only the token from it.

## Notes

- The manifest allows network access to `http://127.0.0.1:47913` only. If you changed the API port in
  Master Downloader, edit `requiredPermissions.network.domains` and `BASE` in `index.js` to match.
- Bin creation and the sequence insert use the Premiere UXP transaction API; if a call is not available in your
  Premiere version the panel falls back to importing at the project root.
