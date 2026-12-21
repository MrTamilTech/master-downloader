import Foundation

enum ExitCode {
    static let ok: Int32 = 0
    static let error: Int32 = 1
    static let usage: Int32 = 2
    static let notRunning: Int32 = 3
    static let timedOut: Int32 = 4
    static let failed: Int32 = 5
}

enum CLI {
    static let aliases: [String: String] = [
        "ls": "list", "info": "status", "show": "status", "get": "add", "download": "add",
        "remove": "rm", "delete": "rm", "del": "rm", "nets": "networks", "network": "networks",
        "ping": "health", "mcp-server": "mcp", "serve": "mcp", "subtitles": "transcribe", "transcript": "transcribe",
    ]

    static func run(_ argv: [String]) async -> Int32 {
        guard var command = argv.first else {
            Out.line(Help.main)
            return ExitCode.ok
        }
        var rest = Array(argv.dropFirst())
        switch command {
        case "-h", "--help", "help":
            if let topic = rest.first.map({ aliases[$0] ?? $0 }), let text = Help.commands[topic] {
                Out.line(text)
            } else {
                Out.line(Help.main)
            }
            return ExitCode.ok
        case "-v", "--version", "version":
            Out.line("masterdl \(CLIInfo.version)")
            return ExitCode.ok
        default:
            break
        }
        command = aliases[command] ?? command
        guard Help.commands[command] != nil else {
            Out.err("masterdl: unknown command '\(command)'. Run `masterdl --help` for the list of commands.")
            return ExitCode.usage
        }
        if rest.contains("--help") || rest.contains("-h") {
            Out.line(Help.commands[command]!)
            return ExitCode.ok
        }
        if command == "mcp" { return await MCPServer().run() }
        if command == "mcp-config" { return mcpConfig(rest) }

        do {
            let api = try LocalAPI.connect(source: "cli")
            switch command {
            case "add": return try await add(api, &rest)
            case "probe": return try await probe(api, rest)
            case "list": return try await list(api, rest)
            case "status": return try await status(api, rest)
            case "pause", "resume", "retry": return try await control(api, command, rest)
            case "link": return try await newLink(api, rest)
            case "move": return try await move(api, rest)
            case "stop": return try await stopRecording(api, rest)
            case "transcribe": return try await transcribe(api, rest)
            case "split": return try await splitChapters(api, rest)
            case "rm": return try await remove(api, rest)
            case "wait": return try await waitCommand(api, rest)
            case "networks": return try await networks(api, rest)
            case "health": return try await health(api, rest)
            default: return ExitCode.usage
            }
        } catch let e as CLIError {
            Out.err("masterdl: \(e.description)")
            switch e {
            case .notRunning: return ExitCode.notRunning
            case .usage: return ExitCode.usage
            default: return ExitCode.error
            }
        } catch {
            Out.err("masterdl: \(error.localizedDescription)")
            return ExitCode.error
        }
    }

    // MARK: add

    static func add(_ api: LocalAPI, _ argv: inout [String]) async throws -> Int32 {
        let spec = ArgSpec(
            valued: ["quality", "folder", "name", "kind", "container", "items", "timeout", "subs-translate", "duration", "audio-language"],
            repeated: ["clip"],
            flags: ["paused", "wait", "precise", "fast", "force", "split-chapters", "live-from-start"],
            optionalValued: ["audio": Set(Parse.audioFormats)],
            aliases: ["q": "quality", "o": "folder", "d": "folder", "n": "name", "w": "wait", "a": "audio", "f": "force"])
        let args = try ArgParser.parse(argv, spec, command: "add")
        let urls = args.positionals
        guard !urls.isEmpty else { throw CLIError.usage("Usage: masterdl add <url>... [options] (see `masterdl add --help`)") }
        if args["name"] != nil && urls.count > 1 { throw CLIError.usage("--name can only be used with a single URL") }

        var body: [String: JSON] = [:]
        if let k = args["kind"] {
            guard Parse.kinds.contains(k.lowercased()) else {
                throw CLIError.usage("--kind must be one of \(Parse.kinds.joined(separator: ", "))")
            }
            body["kind"] = .string(k.lowercased())
        }
        if args.has("audio") {
            body["kind"] = "audio"
            if let f = args["audio"] {
                guard Parse.audioFormats.contains(f.lowercased()) else {
                    throw CLIError.usage("--audio format must be one of \(Parse.audioFormats.joined(separator: ", "))")
                }
                body["audio_format"] = .string(f.lowercased())
            }
        }
        if let l = args["audio-language"] { body["audio_language"] = .string(l.trimmingCharacters(in: .whitespaces)) }
        if let q = args["quality"] {
            guard let nq = Parse.quality(q) else { throw CLIError.usage("Invalid --quality '\(q)' (try best, 2160, 1080, 720…)") }
            body["quality"] = .string(nq)
        }
        if let c = args["container"] {
            guard Parse.containers.contains(c.lowercased()) else {
                throw CLIError.usage("--container must be one of \(Parse.containers.joined(separator: ", "))")
            }
            body["container"] = .string(c.lowercased())
        }
        // One --clip keeps the original single-clip fields; several become `clips` (one yt-dlp pass, one file each).
        var clipList: [JSON] = []
        for clip in args.list("clip") {
            var spec = clip
            var label: String?
            if let eq = clip.firstIndex(of: "=") {
                spec = String(clip[..<eq])
                label = String(clip[clip.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            guard let (start, end) = Parse.clipRange(spec) else {
                throw CLIError.usage("Invalid --clip '\(clip)'. Use START-END[=NAME], e.g. 1:20-2:05, 90-125.5 or 1:02:03-1:04:00=intro")
            }
            if let s = start, let e = end, e <= s { throw CLIError.usage("--clip end (\(Fmt.clock(e))) must be after start (\(Fmt.clock(s)))") }
            var o: [String: JSON] = ["start": .number(start ?? 0)]
            if let end { o["end"] = .number(end) }
            if let label, !label.isEmpty { o["label"] = .string(label) }
            clipList.append(.object(o))
        }
        if clipList.count == 1, clipList[0]["label"] == nil, let o = clipList[0].object {
            if let s = o["start"] { body["clip_start"] = s }
            if let e = o["end"] { body["clip_end"] = e }
        } else if !clipList.isEmpty {
            body["clips"] = .array(clipList)
        }
        if args.has("precise") { body["precise"] = true }
        if args.has("fast") { body["precise"] = false }
        if args.has("split-chapters") { body["split_chapters"] = true }
        if let t = args["subs-translate"] { body["translate_subs"] = .string(t.trimmingCharacters(in: .whitespaces).lowercased()) }
        if args.has("live-from-start") { body["live_from_start"] = true }
        if let d = args["duration"] {
            guard let secs = Parse.timestamp(d), secs > 0 else { throw CLIError.usage("Invalid --duration '\(d)' (seconds or m:ss, e.g. 1800 or 30:00)") }
            body["live_duration"] = .number(secs)
        }
        if let folder = args["folder"] { body["folder"] = .string(absolutePath(folder)) }
        if let name = args["name"] { body["filename"] = .string(name) }
        if let items = args["items"] {
            guard let list = parseIndexList(items) else { throw CLIError.usage("Invalid --items '\(items)'. Example: 1,2,5-8") }
            body["playlist_items"] = .array(list.map { .number(Double($0)) })
        }
        if args.has("paused") { body["start"] = false }
        if args.has("force") || body["clip_start"] != nil || body["clip_end"] != nil || body["clips"] != nil { body["allow_duplicate"] = true }

        let wait = args.has("wait")
        var timeout: Double?
        if let t = args["timeout"] {
            guard let v = Parse.timestamp(t) else { throw CLIError.usage("Invalid --timeout '\(t)'") }
            timeout = v > 0 ? v : nil
        }
        // With --wait, stdout carries only the final path(s) so `$(masterdl add … --wait)` works.
        let info: (String) -> Void = wait ? { Out.err($0) } : { Out.line($0) }

        var exit = ExitCode.ok
        var added: [(String, String)] = []  // (id, url)
        for url in urls {
            var b = body
            b["url"] = .string(url)
            do {
                let r = try await api.add(b)
                let job = r.job
                let id = job["id"]?.string ?? "?"
                let label = Fmt.truncate(Fmt.title(job), max(30, Fmt.terminalWidth - 30))
                if r.duplicate {
                    info("Already in Master Downloader  \(Style.bold(Fmt.shortID(id)))  \(Style.status(job["status"]?.string ?? ""))  \(label)  (use --force to add again)")
                } else if r.count > 1 {
                    info("Queued \(r.count) downloads from playlist  first: \(Style.bold(Fmt.shortID(id)))  \(label)")
                } else {
                    let kind = job["kind"]?.string.map { "[\($0)] " } ?? ""
                    info("Queued  \(Style.bold(Fmt.shortID(id)))  \(kind)\(label)")
                }
                if r.count > 1 && wait { Out.err("note: --wait follows the first playlist entry only") }
                added.append((id, url))
            } catch let e as CLIError {
                if case .notRunning = e { throw e }
                if case .unauthorized = e { throw e }
                Out.err("masterdl: \(url): \(e.description)")
                exit = ExitCode.error
            }
        }
        guard wait else { return exit }

        for (id, _) in added {
            let code = try await waitAndReport(api, id: id, timeout: timeout)
            if code != ExitCode.ok { exit = code }
        }
        return exit
    }

    // MARK: wait

    static func waitCommand(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(valued: ["timeout"], aliases: ["t": "timeout"]), command: "wait")
        guard !args.positionals.isEmpty else { throw CLIError.usage("Usage: masterdl wait <id> [--timeout SECS]") }
        var timeout: Double? = 600
        if let t = args["timeout"] {
            guard let v = Parse.timestamp(t) else { throw CLIError.usage("Invalid --timeout '\(t)'") }
            timeout = v > 0 ? v : nil
        }
        var exit = ExitCode.ok
        for r in args.positionals {
            let id = try await api.resolveID(r)
            let code = try await waitAndReport(api, id: id, timeout: timeout)
            if code != ExitCode.ok { exit = code }
        }
        return exit
    }

    /// Waits for a job; prints the final path on stdout, progress/errors on stderr.
    static func waitAndReport(_ api: LocalAPI, id: String, timeout: Double?) async throws -> Int32 {
        let live = Out.stderrIsTTY
        var drewProgress = false
        // Short rounds when drawing a live progress line, long rounds otherwise.
        let result = try await api.waitUntilFinished(id, timeout: timeout, chunk: live ? 1 : 300) { job in
            guard live else { return }
            let width = Fmt.terminalWidth
            let line = "\(Fmt.shortID(id))  \(Fmt.statusLine(job))  \(Fmt.title(job))"
            FileHandle.standardError.write(Data(("\r\u{1B}[2K" + Fmt.truncate(line, width - 1)).utf8))
            drewProgress = true
        }
        if drewProgress { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }
        let job = result.job
        let status = job["status"]?.string ?? "unknown"
        if result.timedOut {
            Out.err("masterdl: timed out waiting for \(Fmt.shortID(id)) — \(Fmt.statusLine(job)). Continue with `masterdl wait \(Fmt.shortID(id))`.")
            return ExitCode.timedOut
        }
        switch status {
        case "completed", "seeding":
            if let all = job["outputPaths"]?.array?.compactMap({ $0.string }), all.count > 1 {
                for p in all { Out.line(p) }
            } else if let path = outputPath(job) {
                Out.line(path)
            } else {
                Out.err("\(Fmt.shortID(id)) \(status), but Master Downloader reported no output path")
            }
            return ExitCode.ok
        default:
            Out.err("masterdl: \(Fmt.shortID(id)) \(status)\(job["error"]?.text.map { ": \($0)" } ?? "") — \(Fmt.title(job))")
            return ExitCode.failed
        }
    }

    static func outputPath(_ job: JSON) -> String? {
        if let p = job["outputPath"]?.text { return p }
        if let folder = job["folder"]?.text, let name = job["filename"]?.text {
            return (folder as NSString).appendingPathComponent(name)
        }
        return nil
    }

    // MARK: probe

    static func probe(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(flags: ["json"]), command: "probe")
        guard let url = args.positionals.first else { throw CLIError.usage("Usage: masterdl probe <url> [--json]") }
        if Out.stderrIsTTY && !args.has("json") { FileHandle.standardError.write(Data("Probing…\r".utf8)) }
        let (info, raw) = try await api.probe(url)
        if Out.stderrIsTTY && !args.has("json") { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }
        if args.has("json") { printRaw(raw); return ExitCode.ok }

        var rows: [(String, String)] = []
        let kind = info["kind"]?.string ?? "unknown"
        let kindLabel = ["media": "Video / audio", "file": "File", "playlist": "Playlist", "torrent": "Torrent"][kind] ?? kind
        rows.append(("Title", info["title"]?.text ?? info["filename"]?.text ?? "—"))
        rows.append(("Type", kindLabel + (info["site"]?.text.map { " · \($0)" } ?? "")))
        if let f = info["filename"]?.text, f != info["title"]?.text { rows.append(("File name", f)) }
        if let d = info["duration"]?.double, d > 0 { rows.append(("Duration", Fmt.duration(d))) }
        if let s = info["size"]?.double, s > 0 { rows.append(("Size", Fmt.bytes(s))) }
        if let l = info["audioLanguages"]?.array, l.count > 1 {
            rows.append(("Sound in", l.compactMap { a in a["code"]?.string.map { $0 + (a["original"]?.bool == true ? " (original)" : "") } }.joined(separator: ", ")))
        }
        if let q = info["qualities"]?.array, !q.isEmpty {
            rows.append(("Qualities", q.compactMap { $0.int.map { "\($0)p" } ?? $0.string }.joined(separator: ", ")))
        }
        if let u = info["url"]?.text, u != url { rows.append(("Resolved", u)) }
        let w = rows.map { $0.0.count }.max() ?? 0
        for (k, v) in rows { Out.line("\(Style.dim(Fmt.pad(k, w)))  \(v)") }

        let width = Fmt.terminalWidth
        if let chapters = info["chapters"]?.array, !chapters.isEmpty {
            Out.line("\n\(Style.bold("Chapters")) (\(chapters.count))")
            for c in chapters.prefix(40) {
                let range = "\(Fmt.duration(c["start"]?.double))–\(Fmt.duration(c["end"]?.double))"
                Out.line("  \(Fmt.pad(range, 15))  \(Fmt.truncate(c["title"]?.text ?? "", width - 20))")
            }
            if chapters.count > 40 { Out.line("  … \(chapters.count - 40) more") }
        }
        if let entries = info["entries"]?.array, !entries.isEmpty {
            Out.line("\n\(Style.bold("Entries")) (\(entries.count))")
            for e in entries.prefix(50) {
                let idx = Fmt.pad(String(e["index"]?.int ?? 0), 4, right: true)
                let dur = e["duration"]?.double.map { Fmt.duration($0) } ?? ""
                Out.line("  \(idx)  \(Fmt.pad(dur, 8, right: true))  \(Fmt.truncate(e["title"]?.text ?? e["url"]?.text ?? "", width - 20))")
            }
            if entries.count > 50 { Out.line("  … \(entries.count - 50) more (use --json for all)") }
            Out.line(Style.dim("  Pick entries with: masterdl add <url> --items 1,3,5-8"))
        }
        if let files = info["torrentFiles"]?.array, !files.isEmpty {
            Out.line("\n\(Style.bold("Files")) (\(files.count))")
            for f in files.prefix(100) {
                let idx = Fmt.pad(String(f["index"]?.int ?? 0), 4, right: true)
                Out.line("  \(idx)  \(Fmt.pad(Fmt.bytes(f["size"]?.double), 9, right: true))  \(Fmt.truncate(f["path"]?.text ?? "", width - 20))")
            }
            if files.count > 100 { Out.line("  … \(files.count - 100) more (use --json for all)") }
        }
        return ExitCode.ok
    }

    // MARK: list / status

    static func list(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(valued: ["status", "limit"], flags: ["json"], aliases: ["s": "status", "n": "limit"]), command: "list")
        var limit = 50
        if let l = args["limit"] {
            guard let v = Int(l), v > 0 else { throw CLIError.usage("--limit must be a positive number") }
            limit = v
        }
        let (jobs, raw) = try await api.jobs(status: args["status"]?.lowercased(), limit: limit)
        if args.has("json") { printRaw(raw); return ExitCode.ok }
        if jobs.isEmpty {
            Out.line(args["status"].map { "No \($0) downloads." } ?? "No downloads yet. Add one with `masterdl add <url>`.")
            return ExitCode.ok
        }
        let width = Fmt.terminalWidth
        let header = "\(Fmt.pad("ID", 8))  \(Fmt.pad("STATUS", 11))  \(Fmt.pad("%", 4, right: true))  \(Fmt.pad("SPEED", 11, right: true))  TITLE"
        Out.line(Style.dim(header))
        for j in jobs {
            let status = j["status"]?.string ?? "?"
            let pct = Fmt.percent(j)
            let sp = ["downloading", "seeding"].contains(status) ? Fmt.speed(j["speed"]?.double) : ""
            var title = Fmt.title(j)
            if status == "failed", let e = j["error"]?.text { title += " — " + e }
            let line = "\(Fmt.pad(Fmt.shortID(j["id"]?.string), 8))  \(Style.status(Fmt.pad(status, 11)))  \(Fmt.pad(pct, 4, right: true))  \(Fmt.pad(sp, 11, right: true))  \(Fmt.truncate(title, max(20, width - 42)))"
            Out.line(line)
        }
        return ExitCode.ok
    }

    static func status(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(flags: ["json"]), command: "status")
        guard let raw = args.positionals.first else { throw CLIError.usage("Usage: masterdl status <id> [--json]") }
        let id = try await api.resolveID(raw)
        let (j, data) = try await api.job(id)
        if args.has("json") { printRaw(data); return ExitCode.ok }

        var rows: [(String, String)] = []
        rows.append(("Title", Fmt.title(j)))
        rows.append(("ID", j["id"]?.string ?? id))
        rows.append(("Status", Style.status(j["status"]?.string ?? "?")))
        rows.append(("Progress", Fmt.statusLine(j)))
        if let k = j["kind"]?.text { rows.append(("Kind", k + (j["site"]?.text.map { " · \($0)" } ?? ""))) }
        if let u = j["url"]?.text { rows.append(("URL", u)) }
        if let p = outputPath(j) {
            let done = ["completed", "seeding"].contains(j["status"]?.string ?? "")
            rows.append((done ? "Saved to" : "Saving to", p))
        }
        if let t = j["totalBytes"]?.double, t > 0 { rows.append(("Size", Fmt.bytes(t))) }
        if let e = j["error"]?.text { rows.append(("Error", e)) }
        if let nets = j["networks"]?.object, !nets.isEmpty {
            let s = nets.keys.sorted().map { k -> String in
                let n = nets[k]!
                return "\(k) \(Fmt.speed(n["speed"]?.double))".trimmingCharacters(in: .whitespaces)
            }.joined(separator: ", ")
            rows.append(("Networks", s))
        }
        let w = rows.map { $0.0.count }.max() ?? 0
        for (k, v) in rows { Out.line("\(Style.dim(Fmt.pad(k, w)))  \(v)") }
        return ExitCode.ok
    }

    // MARK: control

    static func control(_ api: LocalAPI, _ action: String, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(), command: action)
        guard !args.positionals.isEmpty else { throw CLIError.usage("Usage: masterdl \(action) <id>...") }
        let verb = ["pause": "Paused", "resume": "Resumed", "retry": "Retrying"][action]!
        for raw in args.positionals {
            let id = try await api.resolveID(raw)
            let j = try await api.control(id, action)
            Out.line("\(verb)  \(Style.bold(Fmt.shortID(id)))  \(Style.status(j["status"]?.string ?? ""))  \(Fmt.title(j))")
        }
        return ExitCode.ok
    }

    static func newLink(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(), command: "link")
        guard args.positionals.count == 2 else { throw CLIError.usage("Usage: masterdl link <id> <new-url>") }
        let id = try await api.resolveID(args.positionals[0])
        let j = try await api.control(id, "link", body: ["url": .string(args.positionals[1])], timeout: 240)
        Out.line("New link  \(Style.bold(Fmt.shortID(id)))  \(Style.status(j["status"]?.string ?? ""))  \(Fmt.title(j))")
        return ExitCode.ok
    }

    static func move(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(), command: "move")
        guard args.positionals.count == 2, Parse.moves.contains(args.positionals[1].lowercased()) else { throw CLIError.usage("Usage: masterdl move <id> up|down|next") }
        let id = try await api.resolveID(args.positionals[0])
        let j = try await api.control(id, "move", body: ["to": .string(args.positionals[1].lowercased())])
        Out.line("Moved  \(Style.bold(Fmt.shortID(id)))  \(Fmt.title(j))")
        return ExitCode.ok
    }

    static func remove(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(flags: ["delete-files"], aliases: ["delete": "delete-files", "D": "delete-files"]), command: "rm")
        guard !args.positionals.isEmpty else { throw CLIError.usage("Usage: masterdl rm <id>... [--delete-files]") }
        for raw in args.positionals {
            let id = try await api.resolveID(raw)
            try await api.remove(id, deleteFiles: args.has("delete-files"))
            Out.line("Removed  \(Style.bold(Fmt.shortID(id)))\(args.has("delete-files") ? "  (files deleted)" : "")")
        }
        return ExitCode.ok
    }

    // MARK: video: stop recording, transcribe, split

    static func stopRecording(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(), command: "stop")
        guard !args.positionals.isEmpty else { throw CLIError.usage("Usage: masterdl stop <id>...") }
        for raw in args.positionals {
            let id = try await api.resolveID(raw)
            let j = try await api.control(id, "stop")
            Out.line("Stopped recording  \(Style.bold(Fmt.shortID(id)))  \(Style.status(j["status"]?.string ?? ""))  \(Fmt.title(j))")
        }
        return ExitCode.ok
    }

    static func splitChapters(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(), command: "split")
        guard let raw = args.positionals.first else { throw CLIError.usage("Usage: masterdl split <id>") }
        let id = try await api.resolveID(raw)
        let j = try await api.control(id, "split_chapters", timeout: 3600)
        for p in (j["outputPaths"]?.array ?? []).compactMap({ $0.string }).dropFirst() { Out.line(p) }
        return ExitCode.ok
    }

    /// `masterdl transcribe <id|file> [--language auto|en|ta]` → prints the .srt path.
    static func transcribe(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(valued: ["language"], aliases: ["l": "language", "lang": "language"]), command: "transcribe")
        guard let target = args.positionals.first else { throw CLIError.usage("Usage: masterdl transcribe <id|file> [--language auto|en|ta]") }
        let lang = args["language"].flatMap { $0.lowercased() == "auto" ? nil : $0.lowercased() }
        let expanded = absolutePath(target)
        if target.contains("/") || FileManager.default.fileExists(atPath: expanded) {
            guard FileManager.default.fileExists(atPath: expanded) else { throw CLIError.message("No such file: \(expanded)") }
            Out.err("Transcribing \((expanded as NSString).lastPathComponent)…")
            Out.line(try await api.transcribeFile(expanded, language: lang))
            return ExitCode.ok
        }
        let id = try await api.resolveID(target)
        var job = try await api.transcribeJob(id, language: lang)
        var lastDetail = ""
        while job["transcribeStatus"]?.string == "running" {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            (job, _) = try await api.job(id)
            if Out.stderrIsTTY, let d = job["detail"]?.text, d != lastDetail {
                lastDetail = d
                FileHandle.standardError.write(Data(("\r\u{1B}[2K" + d).utf8))
            }
        }
        if Out.stderrIsTTY { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }
        if let p = job["transcriptPath"]?.text, job["transcribeStatus"]?.string == "done" {
            Out.line(p)
            return ExitCode.ok
        }
        Out.err("masterdl: \(job["transcribeStatus"]?.text ?? "transcription failed")")
        return ExitCode.failed
    }

    // MARK: networks / health

    static func networks(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(flags: ["json"]), command: "networks")
        let (nets, raw) = try await api.networks()
        if args.has("json") { printRaw(raw); return ExitCode.ok }
        if nets.isEmpty { Out.line("No network interfaces reported."); return ExitCode.ok }
        Out.line(Style.dim("\(Fmt.pad("IFACE", 8))  \(Fmt.pad("NAME", 22))  \(Fmt.pad("TYPE", 9))  \(Fmt.pad("USE", 3))  ADDRESSES"))
        for n in nets {
            let addrs = (n["addresses"]?.array ?? []).compactMap { $0.string }.joined(separator: ", ")
            let on = (n["enabled"]?.bool ?? false) ? Style.wrap("yes", "32") : Style.dim("no ")
            Out.line("\(Fmt.pad(n["name"]?.string ?? "?", 8))  \(Fmt.pad(Fmt.truncate(n["displayName"]?.string ?? "", 22), 22))  \(Fmt.pad(n["type"]?.string ?? "", 9))  \(on)  \(addrs)")
        }
        return ExitCode.ok
    }

    static func health(_ api: LocalAPI, _ argv: [String]) async throws -> Int32 {
        let args = try ArgParser.parse(argv, ArgSpec(flags: ["json"]), command: "health")
        let h = try await api.health()
        if args.has("json") { Out.line(h.serialized(pretty: true)); return ExitCode.ok }
        let tools = (h["tools"]?.object ?? [:]).keys.sorted().map { k in "\(k) \((h["tools"]?[k]?.bool ?? false) ? "✓" : "✗ missing")" }
        Out.line("Master Downloader \(h["version"]?.string ?? "?") is running at \(api.config.base.absoluteString)")
        if let n = h["networks"]?.int { Out.line("Networks: \(n)") }
        if !tools.isEmpty { Out.line("Tools:    \(tools.joined(separator: ", "))") }
        return ExitCode.ok
    }

    // MARK: mcp-config

    static func mcpConfig(_ argv: [String]) -> Int32 {
        let jsonOnly = argv.contains("--json")
        let exe = installedExecutablePath()
        // Hand-formatted so keys appear in the conventional order (command, args, env).
        let cmd = JSON.string(exe).serialized()
        let block = "{\n  \"mcpServers\": {\n    \"masterdl\": {\n      \"command\": \(cmd),\n      \"args\": [\"mcp\"]\n    }\n  }\n}"
        let blockWithEnv = "{\n  \"mcpServers\": {\n    \"masterdl\": {\n      \"command\": \(cmd),\n      \"args\": [\"mcp\"],\n      \"env\": {}\n    }\n  }\n}"
        if jsonOnly { Out.line(block); return ExitCode.ok }
        let b = Style.bold
        let quoted = exe.contains(" ") ? "\"\(exe)\"" : exe
        Out.line("""
        \(b("Master Downloader MCP server")) — lets AI agents probe links, download files/videos/clips/torrents and manage the queue.
        Master Downloader.app must be running. Command: \(exe) mcp

        \(b("Claude Code")) (current project; add --scope user for all projects):
          claude mcp add masterdl -- \(quoted) mcp

        \(b("Claude Desktop")) — Settings → Developer → Edit Config, i.e.
        ~/Library/Application Support/Claude/claude_desktop_config.json, then restart Claude:
        \(block)

        \(b("Antigravity")) (Agent panel → … → MCP Servers → Manage MCP Servers → View raw config, mcp_config.json),
        \(b("Cursor")) (~/.cursor/mcp.json), \(b("Windsurf")) and other MCP clients — same stdio entry:
        \(blockWithEnv)

        Try it: ask your agent "download https://youtu.be/… from 1:20 to 2:05 as mp4 and tell me the file path".
        """)
        return ExitCode.ok
    }

    /// Path of this binary inside Master Downloader.app, or the standard install path when run from elsewhere.
    static func installedExecutablePath() -> String {
        let standard = "/Applications/Master Downloader.app/Contents/Helpers/masterdl"
        let candidates = [Bundle.main.executablePath, CommandLine.arguments.first].compactMap { $0 }
        for c in candidates {
            let resolved = URL(fileURLWithPath: c).resolvingSymlinksInPath().path
            if resolved.contains(".app/Contents/Helpers/") || resolved.contains(".app/Contents/MacOS/") { return resolved }
        }
        return standard
    }

    // MARK: helpers

    static func printRaw(_ data: Data) {
        var d = data
        if d.last != 0x0A { d.append(0x0A) }
        FileHandle.standardOutput.write(d)
    }

    static func absolutePath(_ p: String) -> String {
        let expanded = (p as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return (expanded as NSString).standardizingPath }
        let cwd = FileManager.default.currentDirectoryPath
        return ((cwd as NSString).appendingPathComponent(expanded) as NSString).standardizingPath
    }

    /// "1,2,5-8" → [1,2,5,6,7,8]
    static func parseIndexList(_ s: String) -> [Int]? {
        var out: [Int] = []
        for part in s.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if let dash = p.firstIndex(of: "-") {
                guard let a = Int(p[..<dash]), let b = Int(p[p.index(after: dash)...]), a >= 0, b >= a, b - a < 10000 else { return nil }
                out.append(contentsOf: a...b)
            } else {
                guard let v = Int(p), v >= 0 else { return nil }
                out.append(v)
            }
        }
        return out.isEmpty ? nil : out
    }
}
