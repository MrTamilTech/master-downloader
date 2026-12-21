import Foundation

enum Help {
    static var main: String {
        let b = Style.bold
        return """
        \(b("masterdl")) \(CLIInfo.version) — control Master Downloader, the macOS download manager, from the terminal or an AI agent.
        Talks to the running Master Downloader app over its local API (127.0.0.1 only).

        \(b("USAGE"))
          masterdl <command> [arguments] [options]
          masterdl <command> --help          details for one command

        \(b("DOWNLOAD"))
          add <url>...                Queue files, videos, playlists, magnets or .torrent links
            --audio [FORMAT]            Audio only; FORMAT = mp3 | m4a | opus | wav | flac
            --quality Q                 Max video height: best, 2160 (4k), 1440, 1080, 720, 480, 360
            --audio-language L          Sound in language L (en, hi, es-419…) when the video has several
            --clip START-END            Only a part of a video: 1:20-2:05, 90-125.5, 1:02:03-1:04:00, 5:00-
            --clip A-B --clip C-D       Repeat for several clips from one video (one pass, one file each)
            --precise | --fast          Frame-accurate cut (re-encodes, slower) | instant keyframe cut
            --split-chapters            Also save one file per chapter
            --subs-translate LANG       YouTube auto-translated subtitles (.srt), e.g. ta
            --folder DIR                Save into DIR instead of Master Downloader's download folder
            --name FILE                 Output file name
            --paused                    Add without starting
            --wait                      Block until finished, then print the final file path
          transcribe <id|file>        Offline subtitles (.srt) with Whisper; --language auto|en|ta
          stop <id>                   Finish a live recording (the file stays playable)
          probe <url>                 What is behind a link: type, title, duration, qualities, files
            --json                      Raw API response

        \(b("MANAGE"))
          list                        Downloads, newest first (short id, status, %, speed, title)
            --status S                  queued, downloading, paused, processing, seeding, completed, failed, …
            --limit N                   Maximum rows (default 50)
            --json                      Raw API response
          status <id>                 Everything about one download (--json for raw)
          pause <id>                  Pause a download
          resume <id>                 Resume a paused download
          retry <id>                  Retry a failed download
          link <id> <url>             Fresh link for a stopped download; carries on if it is the same file
          move <id> up|down|next      Change the order of downloads that wait
          rm <id>                     Remove from the list (files are kept)
            --delete-files              …and delete the downloaded files too
          wait <id>                   Block until a download finishes; prints its path
            --timeout SECS              Give up after SECS seconds (default 600)
          networks                    Network interfaces Master Downloader can spread downloads across
          health                      Check that Master Downloader is running and its tools are installed

        \(b("AI AGENTS (MCP)"))
          mcp                         Run the Model Context Protocol server on stdin/stdout
          mcp-config                  Show how to add Master Downloader to Claude Code, Claude Desktop, Antigravity, Cursor…

        <id> can be the 8-character short id from `masterdl list` (any unique prefix) or the full id.

        \(b("EXAMPLES"))
          masterdl add https://youtu.be/aqz-KE-bpKQ --quality 1080
          masterdl add https://youtu.be/aqz-KE-bpKQ --clip 1:20-2:05 --wait
          masterdl add "https://www.youtube.com/playlist?list=…" --audio mp3 --folder ~/Music/Mix
          masterdl add "magnet:?xt=urn:btih:…" --paused
          masterdl probe https://vimeo.com/76979871
          file=$(masterdl add "$URL" --clip 0:30-0:45 --wait) && open -R "$file"
          masterdl list --status downloading
          masterdl wait 3f2a9c1e --timeout 120 && echo done

        \(b("ENVIRONMENT"))
          MASTERDL_HOME    Folder containing api.json (default ~/Library/Application Support/Master Downloader)
          MASTERDL_API     API base URL, e.g. http://127.0.0.1:47913 (overrides api.json)
          MASTERDL_TOKEN   API token sent as X-MasterDL-Token (overrides api.json)
          NO_COLOR       Disable colours

        \(b("EXIT STATUS"))
          0 ok · 1 error · 2 bad usage · 3 Master Downloader not running · 4 wait timed out · 5 download failed/canceled
        """
    }

    static let commands: [String: String] = [
        "add": """
        masterdl add <url>... [options]

        Queue one or more downloads. Master Downloader decides what each link is (direct file, video page on
        YouTube & 1000+ other sites, playlist, magnet/.torrent) unless you force it with --kind.

        Options
          --audio [FORMAT]     Extract audio only. FORMAT: mp3 | m4a | opus | wav | flac (default: app setting)
          --quality Q          Max video height: best | 2160 (4k) | 1440 | 1080 | 720 | 480 | 360  ("1080p" works too)
          --audio-language L   Sound in this language (en, hi, es-419…) when the video has several; `masterdl probe` lists them.
                               Default: the original
          --container C        Video container: mp4 | mkv | webm | any
          --clip START-END     Download only this part. Times: seconds (90, 90.5), m:ss (1:30), h:mm:ss (1:02:03),
                               or 1h2m3s. Open ends allowed: "5:00-" (to the end), "-0:30" (from the start)
                               Repeat --clip for several parts of the same video: each becomes its own file, all
                               in one download. Add =NAME for a file name: --clip 0:10-0:20=intro --clip 1:00-1:30=demo
          --precise            Cut exactly at the clip times (re-encodes, slower)
          --fast               Instant cut at the nearest keyframes (a little early or late)
          --split-chapters     Also save one file per chapter (whole videos)
          --subs-translate L   YouTube's auto-translated captions in language L (ta, hi, es…), saved as .srt next to the video
          --live-from-start    Live streams: record from the beginning instead of from now
          --duration T         Live streams: stop after T (seconds or m:ss); otherwise `masterdl stop <id>`
          --kind K             Force auto | file | video | audio | torrent
          --folder DIR         Destination folder (created if needed); ~ and relative paths are expanded
          --name FILE          Output file name (single URL only)
          --items LIST         Playlist entries to take, e.g. 1,2,5-8
          --paused             Add to the list without starting
          --force              Add even if this link is already in Master Downloader
          --wait               Wait for completion and print the final path on stdout (progress goes to stderr)
          --timeout SECS       With --wait: give up after SECS (default: wait forever); exit status 4

        Examples
          masterdl add https://youtu.be/aqz-KE-bpKQ
          masterdl add https://youtu.be/aqz-KE-bpKQ --audio m4a --clip 1:20-2:05 --wait
          masterdl add https://example.com/big.iso --folder ~/ISOs --name ubuntu.iso
          masterdl add url1 url2 url3 --quality 720
        """,
        "transcribe": """
        masterdl transcribe <id|file> [--language auto|en|ta]

        Offline speech-to-text with Whisper (runs on this Mac). <id> is a finished download; a file path works too.
        Writes <name>.srt next to the media and prints its path. Needs whisper-cli and a model (Settings → Video and clips).

          --language L   auto (default), en, ta, … (whisper language code)
        """,
        "stop": "masterdl stop <id>\n\nFinish a live recording now. The file is closed properly so it plays; the download completes.",
        "split": "masterdl split <id>\n\nCut a finished video into one file per chapter (no re-encoding), next to the original. Prints the new files.",
        "probe": """
        masterdl probe <url> [--json]

        Ask Master Downloader what a link is without downloading: file / media / playlist / torrent, title, site,
        duration, available qualities, size, chapters, playlist entries and torrent file list.

          --json   Print the raw LinkInfo JSON from the API
        """,
        "list": """
        masterdl list [--status S] [--limit N] [--json]

        Downloads, newest first: short id, status, progress, speed and title.

          --status S   Only this status: queued | probing | choosing | downloading | paused | processing |
                       seeding | completed | failed | scheduled | canceled
          --limit N    Maximum number of rows (default 50)
          --json       Raw API response
        """,
        "status": """
        masterdl status <id> [--json]

        Everything about one download: status, progress, speed, ETA, size, where it is saved, errors.
        <id> may be the short id from `masterdl list`.
        """,
        "pause": "masterdl pause <id>\n\nPause a download (resume it later with `masterdl resume <id>`).",
        "resume": "masterdl resume <id>\n\nResume a paused (or scheduled) download.",
        "retry": "masterdl retry <id>\n\nRetry a failed or canceled download.",
        "link": """
        masterdl link <id> <new-url>

        Give a stopped file download a fresh link, for example when the old one ran out. Master Downloader compares the
        size and a few pieces with what is already on disk. If it is the same file the download carries on from where it
        stopped; if not, nothing changes.
        """,
        "move": "masterdl move <id> up|down|next\n\nChange the place of a download that waits in line. next = it starts as soon as there is room.",
        "rm": """
        masterdl rm <id>... [--delete-files]

        Remove downloads from Master Downloader's list. Downloaded files stay on disk unless --delete-files is given.
        """,
        "wait": """
        masterdl wait <id> [--timeout SECS]

        Block until the download is completed, failed or canceled (a torrent counts as done once it is
        seeding). Prints the final file path on stdout; progress is shown on stderr when it's a terminal.

          --timeout SECS   Give up after SECS seconds (default 600; 0 = forever). Exit status 4 on timeout,
                           5 if the download failed or was canceled.
        """,
        "networks": """
        masterdl networks [--json]

        Network interfaces Master Downloader can use. Master Downloader can split one download across several networks
        (e.g. Wi-Fi + Ethernet + iPhone hotspot) to add their bandwidth together.
        """,
        "health": "masterdl health [--json]\n\nCheck that the Master Downloader app is running and that yt-dlp / ffmpeg are available.",
        "mcp": """
        masterdl mcp

        Run the Master Downloader MCP (Model Context Protocol) server over stdio so AI agents — Claude Code, Claude Desktop,
        Antigravity, Cursor, … — can probe links, download files/videos/clips/torrents and manage the queue.
        Speaks newline-delimited JSON-RPC 2.0 on stdin/stdout; logs go to stderr. Master Downloader.app must be running.

        Tools: probe_link, download, download_clip, list_downloads, get_download, wait_for_download,
               control_download, select_torrent_files, list_networks

        Run `masterdl mcp-config` for copy-paste setup snippets.
        """,
        "mcp-config": """
        masterdl mcp-config [--json]

        Print how to register the Master Downloader MCP server with Claude Code, Claude Desktop, Antigravity and
        other MCP clients. --json prints only the generic `mcpServers` JSON block.
        """,
    ]
}
