# Master Downloader for DaVinci Resolve

- `Master Downloader.py`: Workspace > Scripts > Master Downloader (window with link, mode, quality, Download & Import).
  Install with Master Downloader > Settings > Phone and editors > DaVinci Resolve > **Install the script**, or copy it to
  `~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/` and reopen the Scripts menu
  (restart Resolve if it is not listed). Works in Free and Studio.
- `send_to_resolve.py`: used by the app for "Send to DaVinci Resolve" and auto-import. Needs Resolve Studio with
  Preferences > System > General > External scripting using: **Local**.
  `python3 send_to_resolve.py status` prints the Resolve version and current project (read-only).

Files go into a bin called "Master Downloader" in the current project's media pool.
