# Command line and AI assistants

The app contains a command line tool, `masterdl`. The app must be running.

```bash
alias masterdl='"/Applications/Master Downloader.app/Contents/Helpers/masterdl"'
```

Put that line in `~/.zshrc` to keep it.

## Commands

| Command | What it does |
|---|---|
| `add <link>…` | Starts one or more downloads |
| `probe <link>` | Shows what a link is, without downloading |
| `list` | Downloads, newest first |
| `status <id>` | Everything about one download |
| `pause`, `resume`, `retry <id>` | What they say |
| `link <id> <link>` | Gives a stopped download a fresh link. It carries on if the file is the same |
| `move <id> up`, `down`, `next` | Changes the order of waiting downloads |
| `wait <id>` | Waits until it is finished, then prints the file's path |
| `stop <id>` | Ends a live recording and keeps the file |
| `split <id>` | Cuts a finished video into one file for each chapter |
| `transcribe <id or file>` | Makes subtitles from speech |
| `rm <id>…` | Removes from the list. `--delete-files` also deletes the files |
| `networks`, `health` | The networks in use, and whether the app is ready |
| `mcp`, `mcp-config` | For AI assistants, see below |

The short ids come from `masterdl list`. `masterdl help add` shows all options of a command.

## Examples

```bash
# Download and open the folder when done
file=$(masterdl add https://example.com/big.iso --wait) && open -R "$file"

# Sound only
masterdl add https://example.com/talk --audio mp3

# The Hindi sound of a video that has several
masterdl add https://example.com/video --audio-language hi

# Two parts of a video, each with a name
masterdl add https://example.com/video --clip 0:10-0:20=intro --clip 1:00-1:30=demo

# Some entries of a playlist, at 720p
masterdl add https://example.com/playlist --items 1,2,5-8 --quality 720

# Record a live stream for half an hour
masterdl add https://example.com/live --duration 30:00
```

## In scripts

With `--wait`, progress goes to stderr and only the finished paths go to stdout, one per line. `--json` on `probe`, `list`, `status`, `networks` and `health` prints the [API](API.md) answer.

| Exit code | Meaning |
|---|---|
| 0 | Fine |
| 1 | Error |
| 2 | Wrong options |
| 3 | The app is not running |
| 4 | Waited too long |
| 5 | The download failed or was canceled |

| Variable | Meaning |
|---|---|
| `MASTERDL_HOME` | Folder with `api.json`, if not the usual one |
| `MASTERDL_API`, `MASTERDL_TOKEN` | Address and token, instead of `api.json` |
| `NO_COLOR` | No colours |

## AI assistants (MCP)

`masterdl mcp` is an MCP server that works over standard input and output. Add it to Claude Code:

```bash
claude mcp add masterdl -- "/Applications/Master Downloader.app/Contents/Helpers/masterdl" mcp
```

For Claude Desktop, Cursor and others, add this to their MCP settings. `masterdl mcp-config` prints it too.

```json
{
  "mcpServers": {
    "masterdl": {
      "command": "/Applications/Master Downloader.app/Contents/Helpers/masterdl",
      "args": ["mcp"]
    }
  }
}
```

| Tool | What it does |
|---|---|
| `probe_link` | What is this link |
| `download` | Download it, and wait for the file if asked |
| `download_clip` | Only one or more parts of a video |
| `list_downloads`, `get_download` | What is running or finished |
| `wait_for_download` | Wait until it is done |
| `control_download` | Pause, resume, retry, give a new link, change the order, stop a recording, or remove |
| `select_torrent_files` | Which files of a torrent to download |
| `transcribe` | Subtitles and text from speech |
| `list_networks` | The networks in use |

An assistant with these tools can download files to your computer and remove downloads. Keep its permission prompts on.
