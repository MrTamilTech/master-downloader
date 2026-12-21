# Local API

The app runs a small HTTP server that only programs on the same computer can reach. The browser extension, the command line tool and the editor panels all use it.

## Connect

- Address: `http://127.0.0.1:47913`. If that port is taken, the app tries the next three.
- The port in use and the token are in `~/Library/Application Support/Master Downloader/api.json`, which only you can read:

```json
{"port": 47913, "token": "<64 characters>", "version": "3.2.0", "pid": 1234}
```

Send the token with each request:

```bash
cd ~/Library/"Application Support/Master Downloader"
TOKEN=$(plutil -extract token raw api.json)
PORT=$(plutil -extract port raw api.json)
curl -s -H "X-MasterDL-Token: $TOKEN" "http://127.0.0.1:$PORT/jobs?limit=5"
curl -s -H "X-MasterDL-Token: $TOKEN" "http://127.0.0.1:$PORT/add" -d '{"url":"https://example.com/file.zip"}'
```

`GET /health` works without a token. Browser extensions are recognised by their `Origin` and need no token, except for `/transcribe` and `/torrent/stream`. Any other `Origin`, such as a web page, gets 403.

Errors come back as `{"error": "what went wrong"}`:

| Status | Meaning |
|---|---|
| 400 | The request was wrong, or the action failed |
| 401 | The token is missing or wrong |
| 403 | The request came from a web page |
| 404 | No such address |
| 409 | This link is already in the list. `job` holds the existing one |

## Requests

`{id}` is a download's id, or its first characters if they match only one download.

| | Address | What it does |
|---|---|---|
| GET | `/health` | Is the app running, and are its tools ready |
| GET | `/networks` | The networks the app can use |
| GET | `/sites` | Sites where the extension shows its video button |
| POST | `/probe` | `{"url"}`: what a link is, without downloading. Returns [link details](#link-details) |
| POST | `/add` | Starts a download. [Fields](#add-a-download). Returns `{"job"}` |
| POST | `/open` | `{"url", "action", "start_at", "title", "referrer", "cookies"}`: opens the app with the link. `action` is `add`, `options` or `clip` |
| GET | `/jobs` | `?status=downloading&limit=50`: downloads, newest first. Returns `{"jobs"}`. 200 at most if you give no limit |
| GET | `/jobs/{id}` | One download, as `{"job"}` |
| GET | `/jobs/{id}/wait` | `?timeout=600`: answers when the download is finished, failed, canceled or seeding, or after the timeout (3600 at most). Returns `{"job", "timed_out"}` |
| POST | `/jobs/{id}/pause`, `/resume`, `/retry` | Returns `{"job"}` |
| POST | `/jobs/{id}/link` | `{"url"}`: a fresh link for a file download that is stopped or waiting. It carries on only if the link leads to the same file; otherwise 400, and nothing changes. Returns `{"job"}` |
| POST | `/jobs/{id}/move` | `{"to": "next"}`, `up` or `down`: the place of a waiting download in the queue. Returns `{"job"}` |
| POST | `/jobs/{id}/stop` | Ends a live recording and keeps the file |
| POST | `/jobs/{id}/files` | `{"priorities": [0, 4, 4]}`: which files of a torrent to download. 0 skips a file, 7 is first |
| POST | `/jobs/{id}/split_chapters` | Cuts a finished video into one file for each chapter |
| POST | `/jobs/{id}/transcribe` | `{"language", "wait"}`: makes subtitles from speech. Without `wait`, read the job until `transcribeStatus` is `done` |
| DELETE | `/jobs/{id}` | `?delete_files=1` also deletes the files |
| POST | `/transcribe` | `{"path", "language"}`: subtitles for any file on this computer. Answers when done, with `{"srt", "path"}` |
| POST | `/torrent/stream` | `{"id", "file"}`: a local address (`{"url"}`) that plays a file of a torrent while it downloads. `file` is its index |
| GET | `/remote` | Is the page for your phone on, and on which port |

The Windows app has `/health`, `/sites`, `/networks`, `/probe`, `/add`, `/open` and `/jobs` with wait, pause, resume, retry, link, move and delete.

## Add a download

Only `url` is required. What you leave out comes from the app's settings.

| Field | Value |
|---|---|
| `url` | A web address or a magnet link |
| `kind` | `auto`, `file`, `video`, `audio` or `torrent`. `auto` decides from the link |
| `folder`, `filename` | Where to save it, and the name |
| `start` | `false` adds it without starting |
| `schedule_at` | When to start, such as `2026-12-24T01:00:00Z` |
| `allow_duplicate` | `true` adds a link that is already in the list |
| `checksum` | Such as `sha256:…`, checked at the end |
| `headers`, `cookies`, `referrer` | Sent to the site. `headers` is an object, `cookies` a string such as `a=b; c=d` |
| `source` | Who is asking: `browser`, `mcp`, `cli` or `api` |

Video and audio:

| Field | Value |
|---|---|
| `quality` | `best`, or the height: `2160`, `1440`, `1080`, `720`, `480`, `360` |
| `container` | `mp4`, `mkv`, `webm` or `any` |
| `audio_format` | `mp3`, `m4a`, `opus`, `wav` or `flac` |
| `audio_language` | A code from `audioLanguages`, such as `hi` or `es-419`. Without it, or when the video does not have it, the usual sound is used |
| `clips` | `[{"start": "1:20", "end": "2:05", "label": "intro"}]`: one file for each. Times are seconds or `m:ss` |
| `clip_start`, `clip_end` | The same for a single part |
| `precise` | `true` cuts exactly at those times, which is slower |
| `split_chapters` | `true` also saves one file for each chapter |
| `subtitles` | `true` adds subtitles |
| `translate_subs` | A language code, for subtitles the site can translate |
| `sponsorblock` | `true` removes sponsored parts |
| `live_from_start`, `live_duration` | For live streams: record from the beginning, and for how long |
| `playlist_items` | `[1, 2, 5]`: which entries to take |

Torrents: `torrent_files` takes a priority for each file, as in `/jobs/{id}/files`.

## A download

Dates are ISO 8601. The most useful fields:

```json
{
  "id": "0B5C…", "url": "https://…", "kind": "video", "status": "downloading",
  "title": "…", "filename": "…", "folder": "/Users/me/Downloads",
  "outputPath": null, "progress": 0.36,
  "totalBytes": 1230000, "downloadedBytes": 450000, "speed": 1234.5, "eta": 12.0,
  "error": null, "site": "…", "thumbnail": "https://…",
  "peers": 3, "seeds": 10,
  "networks": {"en0": {"bytes": 450000, "speed": 1234.5, "streams": 4}}
}
```

- `status`: `queued`, `probing`, `choosing`, `downloading`, `paused`, `processing`, `seeding`, `completed`, `failed`, `scheduled` or `canceled`.
- `outputPath` is the finished file. With more than one, `outputPaths` has them all.
- `subtitlePaths`, `transcriptPath` and `transcribeStatus` are there when they apply.
- Cookies and headers are never included.

## Link details

```json
{
  "kind": "media", "url": "https://…", "title": "…", "filename": "…", "size": 123,
  "thumbnail": "https://…", "duration": 19.0, "site": "…", "qualities": [1080, 720],
  "audioLanguages": [{"code": "en", "original": true}, {"code": "hi", "original": false}],
  "chapters": [{"title": "…", "start": 0, "end": 30}],
  "entries": [{"index": 1, "title": "…", "url": "…", "duration": 60}],
  "torrentFiles": [{"index": 0, "path": "a/b.mp4", "size": 1}]
}
```

`kind` is `file`, `media`, `playlist` or `torrent`. Fields that do not apply are left out.

## Open the app from a link

These show a window where a person confirms:

- `masterdl://add?url=<encoded link>`
- `masterdl://clip?url=<encoded link>&t=75` starts at 75 seconds
