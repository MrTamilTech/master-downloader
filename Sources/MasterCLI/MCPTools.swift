import Foundation

// MARK: - Plumbing

struct ToolOutput {
    var text: String
    var isError: Bool = false

    var json: JSON {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    /// Summary line(s) followed by compact JSON.
    static func ok(_ summary: String, _ data: JSON? = nil) -> ToolOutput {
        ToolOutput(text: data.map { summary + "\n" + $0.serialized() } ?? summary)
    }

    static func fail(_ summary: String, _ data: JSON? = nil) -> ToolOutput {
        ToolOutput(text: data.map { summary + "\n" + $0.serialized() } ?? summary, isError: true)
    }
}

struct ToolContext {
    let server: MCPServer
    let progressToken: JSON?
}

/// Lenient accessors for tool arguments (models sometimes send numbers as strings and vice versa).
struct ToolArgs {
    let raw: [String: JSON]
    init(_ raw: [String: JSON]) { self.raw = raw }

    func present(_ k: String) -> JSON? {
        guard let v = raw[k], !v.isNull else { return nil }
        if let s = v.string, s.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        return v
    }

    func string(_ k: String) -> String? {
        guard let v = present(k) else { return nil }
        if let s = v.text { return s }
        if case .number(let d) = v { return JSON.format(number: d) }
        return nil
    }

    func required(_ k: String) throws -> String {
        guard let s = string(k) else { throw CLIError.usage("Missing required argument \"\(k)\"") }
        return s
    }

    func bool(_ k: String, default d: Bool) throws -> Bool {
        guard let v = present(k) else { return d }
        guard let b = v.bool else { throw CLIError.usage("\"\(k)\" must be true or false") }
        return b
    }

    func int(_ k: String) throws -> Int? {
        guard let v = present(k) else { return nil }
        guard let i = v.int else { throw CLIError.usage("\"\(k)\" must be an integer") }
        return i
    }

    func intArray(_ k: String) throws -> [Int]? {
        guard let v = present(k) else { return nil }
        if let a = v.array {
            let ints = a.compactMap { $0.int }
            guard ints.count == a.count else { throw CLIError.usage("\"\(k)\" must be an array of integers") }
            return ints
        }
        if let s = v.string, let list = CLI.parseIndexList(s) { return list }  // "1,2,5-8"
        throw CLIError.usage("\"\(k)\" must be an array of integers")
    }

    func time(_ k: String) throws -> Double? {
        guard let v = present(k) else { return nil }
        guard let t = Parse.timestamp(v) else {
            throw CLIError.usage("\"\(k)\" must be seconds (e.g. 75.5) or a timestamp like \"1:15\" / \"1:02:03.5\" — got \(v.serialized())")
        }
        return t
    }

    func oneOf(_ k: String, _ allowed: [String]) throws -> String? {
        guard let s = string(k)?.lowercased() else { return nil }
        guard allowed.contains(s) else { throw CLIError.usage("\"\(k)\" must be one of: \(allowed.joined(separator: ", "))") }
        return s
    }
}

struct MCPTool {
    let name: String
    let title: String
    let description: String
    let properties: [String: JSON]
    let required: [String]
    let annotations: JSON
    let handler: (ToolArgs, ToolContext) async throws -> ToolOutput

    var definition: JSON {
        [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": [
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
                "additionalProperties": false,
            ],
            "annotations": annotations,
        ]
    }
}

// MARK: - Schema helpers

private func str(_ description: String, enum values: [String]? = nil, default def: JSON? = nil) -> JSON {
    var o: [String: JSON] = ["type": "string", "description": .string(description)]
    if let values { o["enum"] = .array(values.map { .string($0) }) }
    if let def { o["default"] = def }
    return .object(o)
}

private func int(_ description: String, min: Int? = nil, max: Int? = nil, default def: Int? = nil) -> JSON {
    var o: [String: JSON] = ["type": "integer", "description": .string(description)]
    if let min { o["minimum"] = .number(Double(min)) }
    if let max { o["maximum"] = .number(Double(max)) }
    if let def { o["default"] = .number(Double(def)) }
    return .object(o)
}

private func bool(_ description: String, default def: Bool) -> JSON {
    ["type": "boolean", "description": .string(description), "default": .bool(def)]
}

private func intArray(_ description: String) -> JSON {
    ["type": "array", "items": ["type": "integer"], "description": .string(description)]
}

private func annotations(_ title: String, readOnly: Bool, destructive: Bool = false, idempotent: Bool = false, openWorld: Bool = true) -> JSON {
    ["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive),
     "idempotentHint": .bool(idempotent), "openWorldHint": .bool(openWorld)]
}

private let idProp = str("Download id from download/list_downloads. The 8-character short id (any unique prefix) also works.")
private let timeHelp = "Seconds (\"75\", \"75.5\" or a number) or a timestamp \"m:ss\" / \"h:mm:ss\" (\"1:15\", \"1:02:03.5\")."
private let statuses = ["queued", "probing", "choosing", "downloading", "paused", "processing", "seeding", "completed", "failed", "scheduled", "canceled"]

// MARK: - Tools

enum MCPTools {
    static let instructions = """
    Master Downloader is the user's download manager on this Mac (files, YouTube & 1000+ video sites via yt-dlp, playlists, \
    torrents/magnets, multi-network acceleration). Typical flow: probe_link to see what a link is → download (or \
    download_clip for just a part of a video) with wait=true to get the absolute path of the saved file → use that \
    path in other tools (ffmpeg, editors…). Without wait, track jobs with wait_for_download / get_download. \
    Times accept seconds or "m:ss"/"h:mm:ss". If a tool says Master Downloader isn't running, ask the user to open Master Downloader.app.
    """

    static let all: [MCPTool] = [probeLink, download, downloadClip, listDownloads, getDownload, waitForDownload,
                                 controlDownload, selectTorrentFiles, listNetworks, transcribe]

    static func invoke(_ tool: MCPTool, _ args: ToolArgs, _ ctx: ToolContext) async -> ToolOutput {
        do {
            return try await tool.handler(args, ctx)
        } catch let e as CLIError {
            switch e {
            case .notRunning:
                return .fail("\(CLIError.notRunningText). Ask the user to launch Master Downloader, then retry.")
            case .api(let status, let message, _):
                return .fail("Master Downloader error (HTTP \(status)): \(message)")
            default:
                return .fail("Error: \(e.description)")
            }
        } catch is CancellationError {
            return .fail("Cancelled.")
        } catch {
            return .fail("Error: \(error.localizedDescription)")
        }
    }

    // MARK: probe_link

    static let probeLink = MCPTool(
        name: "probe_link", title: "Inspect a link",
        description: """
        Inspect a link WITHOUT downloading it. Returns what it is — "file" (direct download), "media" (video/audio page: \
        YouTube, Vimeo, X, Instagram, TikTok and 1000+ sites), "playlist" or "torrent" — plus title, site, duration (s), \
        available video qualities (heights, e.g. [2160,1080,720]), size, chapters (useful for choosing clip ranges), \
        playlist entries (their `index` is what download.playlist_items takes) and torrent files (their order/index is \
        what torrent_files / select_torrent_files take). Use before download when you need to choose options.
        """,
        properties: ["url": str("http(s) URL, magnet: link or .torrent URL.")],
        required: ["url"],
        annotations: annotations("Inspect a link", readOnly: true, idempotent: true)
    ) { args, ctx in
        let url = try args.required("url")
        let (info, _) = try await ctx.server.api().probe(url)
        return .ok(Summaries.linkInfo(info), Compact.linkInfo(info))
    }

    // MARK: download

    static let download = MCPTool(
        name: "download", title: "Download a link",
        description: """
        Download a link with Master Downloader: direct files, videos/audio from YouTube and 1000+ sites, whole playlists, \
        magnets/.torrents. Returns the job id right away, or with wait=true blocks until done and returns the absolute \
        path of the saved file (ready for ffmpeg/editing tools). Options: max quality, audio-only extraction, a clip \
        range (only that part of the video is fetched), destination folder/filename, playlist entries, torrent file \
        priorities. If the link is already in Master Downloader the existing download is returned (set allow_duplicate=true to \
        fetch it again). For "just this part of a video" prefer download_clip.
        """,
        properties: [
            "url": str("http(s) URL, magnet: link or .torrent URL."),
            "kind": str("What to treat the link as. auto (default) decides from the link; audio = extract the audio track only.",
                        enum: Parse.kinds, default: "auto"),
            "quality": str("Maximum video height: best (default), 2160, 1440, 1080, 720, 480 or 360. \"1080p\"/\"4k\" also accepted."),
            "container": str("Video container.", enum: Parse.containers),
            "audio_format": str("Audio file format; implies kind=audio.", enum: Parse.audioFormats),
            "audio_language": str("Language code of the sound for a video that has several (see probe_link audioLanguages), e.g. \"en\", \"hi\". Default: the original."),
            "clip_start": str("Start of the part to download. " + timeHelp + " Omit for the beginning."),
            "clip_end": str("End of the part to download. " + timeHelp + " Omit for the end."),
            "precise": bool("Frame-accurate clip cut (re-encodes, slower). false = fast cut that may snap to nearby keyframes.", default: false),
            "split_chapters": bool("Also save one file per chapter (whole videos with chapters).", default: false),
            "translate_subs": str("YouTube auto-translated subtitles in this language code (e.g. \"ta\", \"es\"): saved as .srt next to the video."),
            "folder": str("Destination folder, absolute path (~ allowed). Default: Master Downloader's download folder."),
            "filename": str("Output file name including extension. Default: derived from the title."),
            "playlist_items": intArray("Playlist only: 1-based entry indexes to download (see probe_link entries[].index). Default: all."),
            "torrent_files": intArray("Torrent only: one priority per file in probe_link torrentFiles order. 0 = skip, 1 = low, 4 = normal, 7 = high."),
            "allow_duplicate": bool("Download again even if this link is already in Master Downloader.", default: false),
            "wait": bool("Block until the download finishes and return the final file path.", default: false),
            "timeout_seconds": int("With wait=true: maximum seconds to wait (default 600). On timeout the download keeps going; call wait_for_download.",
                                   min: 1, max: 86400, default: 600),
        ],
        required: ["url"],
        annotations: annotations("Download a link", readOnly: false)
    ) { args, ctx in
        var body: [String: JSON] = ["url": .string(try args.required("url"))]
        if let k = try args.oneOf("kind", Parse.kinds) { body["kind"] = .string(k) }
        if let f = try args.oneOf("audio_format", Parse.audioFormats) {
            body["audio_format"] = .string(f)
            if body["kind"] == nil || body["kind"] == "auto" { body["kind"] = "audio" }
        }
        if let q = args.present("quality") {
            guard let nq = Parse.quality(q) else { throw CLIError.usage("\"quality\" must be best, 2160, 1440, 1080, 720, 480 or 360") }
            body["quality"] = .string(nq)
        }
        if let c = try args.oneOf("container", Parse.containers) { body["container"] = .string(c) }
        if let l = args.string("audio_language") { body["audio_language"] = .string(l) }
        let start = try args.time("clip_start"), end = try args.time("clip_end")
        if let s = start, let e = end, e <= s { throw CLIError.usage("clip_end (\(Fmt.clock(e))) must be after clip_start (\(Fmt.clock(s)))") }
        if let start { body["clip_start"] = .number(start) }
        if let end { body["clip_end"] = .number(end) }
        if args.present("precise") != nil { body["precise"] = .bool(try args.bool("precise", default: false)) }
        if args.present("split_chapters") != nil { body["split_chapters"] = .bool(try args.bool("split_chapters", default: false)) }
        if let t = args.string("translate_subs") { body["translate_subs"] = .string(t.lowercased()) }
        if let folder = args.string("folder") { body["folder"] = .string(CLI.absolutePath(folder)) }
        if let name = args.string("filename") { body["filename"] = .string(name) }
        if let items = try args.intArray("playlist_items") { body["playlist_items"] = .array(items.map { .number(Double($0)) }) }
        if let files = try args.intArray("torrent_files") { body["torrent_files"] = .array(files.map { .number(Double($0)) }) }
        // A clip is its own output, so an earlier download of the same link must not block it.
        if try args.bool("allow_duplicate", default: false) || start != nil || end != nil { body["allow_duplicate"] = true }
        return try await startDownload(body, wait: try args.bool("wait", default: false),
                                       timeout: try args.int("timeout_seconds") ?? 600, ctx: ctx)
    }

    // MARK: download_clip

    static let downloadClip = MCPTool(
        name: "download_clip", title: "Download part of a video",
        description: """
        Download only a section of a video (YouTube or any site Master Downloader supports) — e.g. a quote, b-roll or highlight \
        for an edit. Only that time range is fetched and cut into its own file. By default waits and returns the \
        absolute path of the clip. start/end accept seconds or "m:ss"/"h:mm:ss" timestamps. For SEVERAL parts of the same \
        video pass `clips` instead: they are cut in one pass into one file each, and every path is returned. \
        Use probe_link first if you need the duration or chapters to pick the ranges.
        """,
        properties: [
            "url": str("Video page URL."),
            "start": str("Clip start (single clip). " + timeHelp),
            "end": str("Clip end (single clip; must be after start). " + timeHelp),
            "clips": ["type": "array", "description": "Several parts of the same video, downloaded in one job (one file each, same order). Use instead of start/end.",
                      "items": ["type": "object", "properties": ["start": str("Clip start. " + timeHelp), "end": str("Clip end. " + timeHelp),
                                                                  "label": str("Optional name, used in the file name.")],
                                "required": ["start", "end"]]],
            "quality": str("Maximum video height: best (default), 2160, 1440, 1080, 720, 480 or 360."),
            "audio_only": bool("Extract only the audio of that range.", default: false),
            "audio_format": str("Audio format when audio_only=true (default: Master Downloader setting).", enum: Parse.audioFormats),
            "precise": bool("Frame-accurate cut (re-encodes). Set false for a faster keyframe-aligned cut.", default: true),
            "folder": str("Destination folder, absolute path (~ allowed). Default: Master Downloader's download folder."),
            "filename": str("Output file name including extension."),
            "wait": bool("Block until the clip is saved and return its path.", default: true),
            "timeout_seconds": int("Maximum seconds to wait (default 600).", min: 1, max: 86400, default: 600),
        ],
        required: ["url"],
        annotations: annotations("Download part of a video", readOnly: false)
    ) { args, ctx in
        let url = try args.required("url")
        var body: [String: JSON] = ["url": .string(url), "precise": .bool(try args.bool("precise", default: true))]
        if let list = args.present("clips")?.array, !list.isEmpty {
            var out: [JSON] = []
            for (i, c) in list.enumerated() {
                guard let s = Parse.timestamp(c["start"]), let e = Parse.timestamp(c["end"]), e > s else {
                    throw CLIError.usage("clips[\(i)] needs a start and an end after it (seconds or \"m:ss\")")
                }
                var o: [String: JSON] = ["start": .number(s), "end": .number(e)]
                if let l = c["label"]?.text, !l.isEmpty { o["label"] = .string(l) }
                out.append(.object(o))
            }
            body["clips"] = .array(out)
        } else {
            guard let start = try args.time("start") else { throw CLIError.usage("Give start and end, or a clips array") }
            guard let end = try args.time("end") else { throw CLIError.usage("Missing required argument \"end\"") }
            guard end > start else { throw CLIError.usage("end (\(Fmt.clock(end))) must be after start (\(Fmt.clock(start)))") }
            body["clip_start"] = .number(start)
            body["clip_end"] = .number(end)
        }
        if try args.bool("audio_only", default: false) || args.present("audio_format") != nil {
            body["kind"] = "audio"
            if let f = try args.oneOf("audio_format", Parse.audioFormats) { body["audio_format"] = .string(f) }
        } else {
            body["kind"] = "video"
        }
        if let q = args.present("quality") {
            guard let nq = Parse.quality(q) else { throw CLIError.usage("\"quality\" must be best, 2160, 1440, 1080, 720, 480 or 360") }
            body["quality"] = .string(nq)
        }
        if let folder = args.string("folder") { body["folder"] = .string(CLI.absolutePath(folder)) }
        if let name = args.string("filename") { body["filename"] = .string(name) }
        // A clip of a link that's already in the list is a different output, so don't let duplicate detection block it.
        body["allow_duplicate"] = true
        return try await startDownload(body, wait: try args.bool("wait", default: true),
                                       timeout: try args.int("timeout_seconds") ?? 600, ctx: ctx)
    }

    static func startDownload(_ body: [String: JSON], wait: Bool, timeout: Int, ctx: ToolContext) async throws -> ToolOutput {
        let api = try ctx.server.api()
        let r = try await api.add(body)
        let id = r.job["id"]?.string ?? "?"
        var notes: [String] = []
        if r.duplicate {
            notes.append("This link is already in Master Downloader (status: \(r.job["status"]?.string ?? "?")) — returning the existing download; pass allow_duplicate=true to download it again.")
        }
        if r.count > 1 {
            notes.append("Playlist: queued \(r.count) downloads; first job id \(id)." + (wait ? " wait applies to the first entry only — use list_downloads for the rest." : ""))
        }
        guard wait else {
            let head = r.duplicate ? "" : "Queued download \(id) (\(r.job["kind"]?.string ?? "auto")): \(Fmt.title(r.job)). "
            let tail = "Track it with wait_for_download or get_download."
            return .ok((notes + [head + tail]).joined(separator: "\n"), Compact.job(r.job))
        }
        var out = try await waitForJob(api, id: id, timeout: timeout, ctx: ctx)
        if !notes.isEmpty { out.text = notes.joined(separator: "\n") + "\n" + out.text }
        return out
    }

    static func waitForJob(_ api: LocalAPI, id: String, timeout: Int, ctx: ToolContext) async throws -> ToolOutput {
        let started = Date()
        var lastProgress = -1.0
        let token = ctx.progressToken
        let result = try await api.waitUntilFinished(id, timeout: Double(max(1, timeout)), chunk: token == nil ? 30 : 5) { job in
            guard let token else { return }
            var p = (Fmt.progressFraction(job) ?? 0) * 100
            if p <= lastProgress { p = lastProgress + 0.01 }  // progress must strictly increase
            p = min(p, 99.99)
            lastProgress = p
            ctx.server.notify("notifications/progress", [
                "progressToken": token, "progress": .number((p * 100).rounded() / 100), "total": 100,
                "message": .string("\(Fmt.statusLine(job)) — \(Fmt.title(job))"),
            ])
        }
        let job = result.job
        let status = job["status"]?.string ?? "unknown"
        let elapsed = Int(Date().timeIntervalSince(started))
        if result.timedOut {
            return .ok("Still \(Fmt.statusLine(job)) after waiting \(elapsed)s. The download continues in Master Downloader; call wait_for_download with id \"\(id)\" to keep waiting.", Compact.job(job))
        }
        switch status {
        case "completed":
            if let all = job["outputPaths"]?.array?.compactMap({ $0.string }), all.count > 1 {
                return .ok("Download complete, \(all.count) files:\n" + all.joined(separator: "\n"), Compact.job(job))
            }
            let path = CLI.outputPath(job)
            let size = job["totalBytes"]?.double.flatMap { $0 > 0 ? " (\(Fmt.bytes($0)))" : nil } ?? ""
            return .ok(path.map { "Download complete: \($0)\(size)" } ?? "Download complete (Master Downloader reported no output path).", Compact.job(job))
        case "seeding":
            return .ok("Torrent downloaded (now seeding): \(CLI.outputPath(job) ?? "path unknown")", Compact.job(job))
        default:
            return .fail("Download \(status)\(job["error"]?.text.map { ": \($0)" } ?? "."). Use control_download action=retry to try again.", Compact.job(job))
        }
    }

    // MARK: list / get / wait

    static let listDownloads = MCPTool(
        name: "list_downloads", title: "List downloads",
        description: "List downloads in Master Downloader, newest first: id, status, progress (0–1), speed (bytes/s), title, and the saved path for completed ones. Optionally filter by status.",
        properties: [
            "status": str("Only downloads with this status.", enum: statuses),
            "limit": int("Maximum number of downloads to return (default 20).", min: 1, max: 500, default: 20),
        ],
        required: [],
        annotations: annotations("List downloads", readOnly: true, idempotent: true, openWorld: false)
    ) { args, ctx in
        let status = try args.oneOf("status", statuses)
        let limit = try args.int("limit") ?? 20
        let (jobs, _) = try await ctx.server.api().jobs(status: status, limit: max(1, limit))
        if jobs.isEmpty { return .ok(status.map { "No \($0) downloads." } ?? "No downloads.", .array([])) }
        var counts: [String: Int] = [:]
        for j in jobs { counts[j["status"]?.string ?? "?", default: 0] += 1 }
        let breakdown = counts.sorted { $0.value > $1.value }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        return .ok("\(jobs.count) download\(jobs.count == 1 ? "" : "s") (\(breakdown)):", .array(jobs.map(Compact.listItem)))
    }

    static let getDownload = MCPTool(
        name: "get_download", title: "Get download details",
        description: "Current state of one download: status, progress, bytes, speed, ETA, output path (when finished), error message, torrent peers.",
        properties: ["id": idProp],
        required: ["id"],
        annotations: annotations("Get download details", readOnly: true, idempotent: true, openWorld: false)
    ) { args, ctx in
        let api = try ctx.server.api()
        let id = try await api.resolveID(try args.required("id"))
        let (job, _) = try await api.job(id)
        var summary = "\(Fmt.title(job)): \(Fmt.statusLine(job))"
        if let p = CLI.outputPath(job), ["completed", "seeding"].contains(job["status"]?.string ?? "") { summary += " — \(p)" }
        return .ok(summary, Compact.job(job, full: true))
    }

    static let waitForDownload = MCPTool(
        name: "wait_for_download", title: "Wait for a download",
        description: "Block until a download is completed, failed or canceled (a torrent counts as done once seeding) and return the final file path. On timeout the download keeps running and you can call this again.",
        properties: [
            "id": idProp,
            "timeout_seconds": int("Maximum seconds to wait (default 600).", min: 1, max: 86400, default: 600),
        ],
        required: ["id"],
        annotations: annotations("Wait for a download", readOnly: true, idempotent: true, openWorld: false)
    ) { args, ctx in
        let api = try ctx.server.api()
        let id = try await api.resolveID(try args.required("id"))
        return try await waitForJob(api, id: id, timeout: try args.int("timeout_seconds") ?? 600, ctx: ctx)
    }

    // MARK: control

    static let controlDownload = MCPTool(
        name: "control_download", title: "Pause / resume / retry / move / remove",
        description: "Pause, resume, retry (after failure) or remove a download. new_link gives a stopped file download a fresh link (its old one ran out): it is checked to be the same file, then the download carries on from where it stopped. start_next, move_up and move_down change the place of a download that waits in line. remove only takes it off Master Downloader's list unless delete_files=true, which also deletes the downloaded file(s) from disk.",
        properties: [
            "id": idProp,
            "action": str("What to do.", enum: Parse.actions),
            "url": str("With action=new_link: the fresh link to the same file."),
            "delete_files": bool("With action=remove: also delete the downloaded files from disk.", default: false),
        ],
        required: ["id", "action"],
        annotations: annotations("Control a download", readOnly: false, destructive: true, openWorld: false)
    ) { args, ctx in
        let api = try ctx.server.api()
        guard let action = try args.oneOf("action", Parse.actions) else { throw CLIError.usage("Missing required argument \"action\"") }
        let id = try await api.resolveID(try args.required("id"))
        if action == "remove" {
            let del = try args.bool("delete_files", default: false)
            try await api.remove(id, deleteFiles: del)
            return .ok("Removed download \(id)\(del ? " and deleted its files" : " (files kept on disk)").")
        }
        if action == "new_link" {
            let job = try await api.control(id, "link", body: ["url": .string(try args.required("url"))], timeout: 240)
            return .ok("The new link works: \(Fmt.title(job)) is now \(job["status"]?.string ?? "?").", Compact.job(job))
        }
        if let to = ["start_next": "next", "move_up": "up", "move_down": "down"][action] {
            let job = try await api.control(id, "move", body: ["to": .string(to)])
            return .ok("Moved \(Fmt.title(job)) in the line.", Compact.job(job))
        }
        let job = try await api.control(id, action)
        let verb = ["pause": "Paused", "resume": "Resumed", "retry": "Retrying", "stop": "Stopped recording"][action]!
        return .ok("\(verb) \(Fmt.title(job)) — now \(job["status"]?.string ?? "?").", Compact.job(job))
    }

    static let selectTorrentFiles = MCPTool(
        name: "select_torrent_files", title: "Choose torrent files",
        description: "Choose which files of a torrent download to fetch by setting one priority per file (same order as the job's / probe_link's torrentFiles): 0 = skip, 1 = low, 4 = normal, 7 = high. Example: [0,4,4] skips the first file.",
        properties: [
            "id": idProp,
            "priorities": intArray("One priority per torrent file, in file order (0 = skip, 1 = low, 4 = normal, 7 = high)."),
        ],
        required: ["id", "priorities"],
        annotations: annotations("Choose torrent files", readOnly: false, idempotent: true, openWorld: false)
    ) { args, ctx in
        let api = try ctx.server.api()
        guard let pr = try args.intArray("priorities"), !pr.isEmpty else { throw CLIError.usage("\"priorities\" must be a non-empty array of integers") }
        guard pr.allSatisfy({ (0...7).contains($0) }) else { throw CLIError.usage("priorities must be between 0 and 7") }
        let id = try await api.resolveID(try args.required("id"))
        let job = try await api.setFilePriorities(id, pr)
        let skipped = pr.filter { $0 == 0 }.count
        return .ok("Updated \(pr.count) file priorities (\(pr.count - skipped) selected, \(skipped) skipped).", Compact.job(job))
    }

    // MARK: transcribe

    static let transcribe = MCPTool(
        name: "transcribe", title: "Transcribe to subtitles",
        description: """
        Offline speech-to-text (Whisper, on the user's Mac, nothing is uploaded). Give either `id` (a finished download) or \
        `path` (any local audio/video file). Writes <name>.srt next to the media and returns its path plus the plain text. \
        Takes about as long as a fraction of the media's duration. Needs whisper-cli and a model (the user sets this up in \
        Master Downloader → Settings → Video and clips).
        """,
        properties: [
            "id": idProp,
            "path": str("Absolute path of a local audio/video file (use instead of id)."),
            "language": str("Spoken language: auto (default), en, ta, hi… (whisper language codes)."),
        ],
        required: [],
        annotations: annotations("Transcribe to subtitles", readOnly: false, idempotent: true, openWorld: false)
    ) { args, ctx in
        let api = try ctx.server.api()
        let lang = args.string("language").flatMap { $0.lowercased() == "auto" ? nil : $0.lowercased() }
        var srt: String
        if let path = args.string("path") {
            let p = CLI.absolutePath(path)
            guard FileManager.default.fileExists(atPath: p) else { throw CLIError.usage("No such file: \(p)") }
            srt = try await api.transcribeFile(p, language: lang)
        } else {
            let id = try await api.resolveID(try args.required("id"))
            let job = try await api.transcribeJob(id, language: lang, wait: true)
            guard job["transcribeStatus"]?.string == "done", let p = job["transcriptPath"]?.text else {
                throw CLIError.message(job["transcribeStatus"]?.text ?? "Transcription failed")
            }
            srt = p
        }
        let raw = (try? String(contentsOfFile: srt, encoding: .utf8)) ?? ""
        let text = raw.components(separatedBy: "\n").filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && Int(t) == nil && !t.contains("-->")
        }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let shown = text.count > 6000 ? String(text.prefix(6000)) + " … (truncated; the full text is in the .srt)" : text
        return .ok("Subtitles saved: \(srt)\n\(shown)", ["srt": .string(srt)])
    }

    static let listNetworks = MCPTool(
        name: "list_networks", title: "List networks",
        description: "Network interfaces Master Downloader can use. Master Downloader can bond several networks (Wi-Fi, Ethernet, iPhone hotspot…) to speed up a single download; `enabled` says whether each is used.",
        properties: [:],
        required: [],
        annotations: annotations("List networks", readOnly: true, idempotent: true, openWorld: false)
    ) { _, ctx in
        let (nets, _) = try await ctx.server.api().networks()
        let enabled = nets.filter { $0["enabled"]?.bool == true }
        let names = enabled.map { "\($0["displayName"]?.text ?? $0["name"]?.string ?? "?") (\($0["name"]?.string ?? "?"))" }
        let summary = "\(nets.count) network interface\(nets.count == 1 ? "" : "s"), \(enabled.count) enabled" + (names.isEmpty ? "." : ": " + names.joined(separator: ", "))
        return .ok(summary, .array(nets.map { $0.droppingNulls() }))
    }
}

// MARK: - Compact representations (agents read these; keep them small)

enum Compact {
    static let jobKeys = ["id", "status", "kind", "title", "site", "url", "outputPath", "folder", "filename",
                          "progress", "downloadedBytes", "totalBytes", "speed", "eta", "error", "peers", "seeds",
                          "outputPaths", "transcriptPath", "subtitlePaths", "transcribeStatus"]

    static func job(_ job: JSON, full: Bool = false) -> JSON {
        guard let o = job.object else { return job }
        var r: [String: JSON] = [:]
        for k in jobKeys { if let v = o[k], !v.isNull { r[k] = v } }
        for (k, v) in o where k.lowercased().contains("clip") && !v.isNull { r[k] = v }
        if full {
            for (k, v) in o where r[k] == nil && !v.isNull && k != "thumbnail" { r[k] = v }
        }
        round(&r)
        if job["kind"]?.string != "torrent" { r["peers"] = nil; r["seeds"] = nil }
        if job["status"]?.string == "completed" { r["speed"] = nil; r["eta"] = nil }
        if r["outputPath"] != nil { r["folder"] = nil; r["filename"] = nil }
        return .object(r)
    }

    static func listItem(_ job: JSON) -> JSON {
        guard let o = job.object else { return job }
        var r: [String: JSON] = [:]
        for k in ["id", "status", "title", "progress", "kind"] { if let v = o[k], !v.isNull { r[k] = v } }
        if r["title"] == nil { r["title"] = .string(Fmt.title(job)) }
        let status = job["status"]?.string ?? ""
        if ["downloading", "seeding"].contains(status), let s = o["speed"], !s.isNull { r["speed"] = s }
        if status == "failed", let e = o["error"], !e.isNull { r["error"] = e }
        if ["completed", "seeding"].contains(status), let p = CLI.outputPath(job) { r["outputPath"] = .string(p) }
        round(&r)
        return .object(r)
    }

    private static func round(_ r: inout [String: JSON]) {
        if let p = r["progress"]?.double { r["progress"] = .number((p * 1000).rounded() / 1000) }
        if let s = r["speed"]?.double { r["speed"] = .number(s.rounded()) }
        if let e = r["eta"]?.double { r["eta"] = .number(e.rounded()) }
    }

    static func linkInfo(_ info: JSON) -> JSON {
        guard var o = info.object else { return info }
        o["thumbnail"] = nil
        if let entries = o["entries"]?.array, entries.count > 100 {
            o["entries"] = .array(Array(entries.prefix(100)))
            o["entries_truncated"] = .number(Double(entries.count - 100))
        }
        if let files = o["torrentFiles"]?.array, files.count > 300 {
            o["torrentFiles"] = .array(Array(files.prefix(300)))
            o["torrentFiles_truncated"] = .number(Double(files.count - 300))
        }
        return JSON.object(o).droppingNulls()
    }
}

enum Summaries {
    static func linkInfo(_ info: JSON) -> String {
        let kind = info["kind"]?.string ?? "unknown"
        let label = ["media": "Video/audio", "file": "File", "playlist": "Playlist", "torrent": "Torrent"][kind] ?? kind.capitalized
        var parts: [String] = []
        if let site = info["site"]?.text { parts.append(site) }
        if let d = info["duration"]?.double, d > 0 { parts.append(Fmt.duration(d)) }
        if let s = info["size"]?.double, s > 0 { parts.append(Fmt.bytes(s)) }
        if let q = info["qualities"]?.array, !q.isEmpty {
            parts.append("qualities " + q.compactMap { $0.int.map(String.init) ?? $0.string }.joined(separator: "/"))
        }
        if let e = info["entries"]?.array, !e.isEmpty { parts.append("\(e.count) entries") }
        if let f = info["torrentFiles"]?.array, !f.isEmpty { parts.append("\(f.count) files") }
        if let c = info["chapters"]?.array, !c.isEmpty { parts.append("\(c.count) chapters") }
        let title = info["title"]?.text ?? info["filename"]?.text ?? "(untitled)"
        return "\(label): \"\(title)\"" + (parts.isEmpty ? "" : " — " + parts.joined(separator: ", "))
    }
}
