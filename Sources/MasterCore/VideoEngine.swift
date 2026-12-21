import Foundation

public enum VideoError: LocalizedError {
    case toolMissing(String), unsupported(String), failed(String)
    public var errorDescription: String? {
        switch self {
        case .toolMissing(let t): "\(t) is not installed. Open Settings → Video and clips and press Install next to yt-dlp."
        case .unsupported(let m): m
        case .failed(let m): m
        }
    }
}

public struct VideoProgress: Sendable {
    public var downloaded: Int64?
    public var total: Int64?
    public var speed: Double?
    public var eta: Double?
    public var fraction: Double?
    public var phase: String
    /// Live recording: seconds recorded so far.
    public var recorded: Double? = nil
}

/// Everything video goes through yt-dlp (1,800+ sites: YouTube, Instagram, Pinterest, X, TikTok, …),
/// with ffmpeg for merging, cutting clips and converting audio, and deno/QuickJS for YouTube's JS challenges.
public final class VideoEngine: @unchecked Sendable {
    public static let shared = VideoEngine()

    func baseArgs(cookiesBrowser: String?) -> [String] {
        var a = ["--ignore-config", "--no-warnings", "--no-colors", "--encoding", "utf-8"]
        if let deno = Tools.deno { a += ["--js-runtimes", "deno:\(deno)"] }
        else if let q = Tools.qjs { a += ["--js-runtimes", "quickjs:\(q)"] }
        if let ff = Tools.ffmpeg { a += ["--ffmpeg-location", (ff as NSString).deletingLastPathComponent] }
        if let b = cookiesBrowser, !b.isEmpty { a += ["--cookies-from-browser", b] }
        return a
    }

    static func isPlaylistURL(_ url: String) -> Bool {
        guard let u = URL(string: url) else { return false }
        let path = u.path.lowercased()
        if path.hasPrefix("/playlist") { return true }
        if path.contains("/@") && (path.hasSuffix("/videos") || path.hasSuffix("/shorts") || path.hasSuffix("/streams")) { return true }
        if path.hasPrefix("/channel/") || path.hasPrefix("/c/") { return true }
        return false
    }

    // MARK: probe

    public func probe(_ url: String, cookiesBrowser: String? = nil) async throws -> LinkInfo {
        guard let ytdlp = Tools.ytdlp else { throw VideoError.toolMissing("yt-dlp") }
        var args = baseArgs(cookiesBrowser: cookiesBrowser ?? SettingsStore.shared.current.cookiesBrowser) + ["-J", "--flat-playlist"]
        let px = SettingsStore.shared.current.proxyURL
        if !px.isEmpty { args += ["--proxy", px] }
        if !Self.isPlaylistURL(url) { args.append("--no-playlist") }
        args.append(url)
        let r = await Task.detached { Shell.run(ytdlp, args, timeout: 90) }.value
        guard r.code == 0, let data = r.out.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let msg = r.err.split(separator: "\n").last(where: { $0.contains("ERROR") }).map(String.init) ?? r.err
            throw VideoError.unsupported(Self.clean(msg.isEmpty ? "No video found at this link" : msg))
        }
        return Self.parse(json, url: url)
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "ERROR: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(_ j: [String: Any], url: String) -> LinkInfo {
        let type = j["_type"] as? String
        var info = LinkInfo(kind: type == "playlist" ? .playlist : .media, url: url)
        info.title = j["title"] as? String
        info.thumbnail = j["thumbnail"] as? String
            ?? (j["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        info.duration = j["duration"] as? Double ?? (j["duration"] as? Int).map(Double.init)
        info.site = j["extractor_key"] as? String ?? j["extractor"] as? String
        info.uploader = j["uploader"] as? String ?? j["channel"] as? String
        info.isLive = (j["is_live"] as? Bool) ?? false
        info.finalURL = j["webpage_url"] as? String

        if type == "playlist" {
            let entries = j["entries"] as? [[String: Any]] ?? []
            info.entries = entries.enumerated().compactMap { i, e in
                guard let u = e["url"] as? String ?? e["webpage_url"] as? String else { return nil }
                let thumb = (e["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                return PlaylistEntry(index: i + 1, id: e["id"] as? String ?? "\(i)", title: e["title"] as? String ?? "Video \(i + 1)",
                                     url: u, duration: e["duration"] as? Double, thumbnail: thumb)
            }
            if info.thumbnail == nil { info.thumbnail = info.entries.first?.thumbnail }
            return info
        }

        let formats = j["formats"] as? [[String: Any]] ?? []
        var heights = Set<Int>()
        var list: [MediaFormat] = []
        var previewCandidates: [(score: Int, url: String, headers: [String: String])] = []
        for f in formats {
            let id = f["format_id"] as? String ?? ""
            let note = f["format_note"] as? String
            if note?.lowercased().contains("storyboard") == true { continue }
            let h = f["height"] as? Int
            let vc = f["vcodec"] as? String
            let ac = f["acodec"] as? String
            let size = (f["filesize"] as? Int64) ?? (f["filesize"] as? Int).map(Int64.init)
                ?? (f["filesize_approx"] as? Int64) ?? (f["filesize_approx"] as? Int).map(Int64.init)
            let mf = MediaFormat(id: id, ext: f["ext"] as? String ?? "", height: h, fps: f["fps"] as? Double,
                                 vcodec: vc, acodec: ac, size: size, note: note,
                                 language: f["language"] as? String, languagePreference: f["language_preference"] as? Int)
            list.append(mf)
            if mf.hasVideo, let h, h > 0 { heights.insert(h) }
            // Preview: something AVPlayer can open directly, small, with sound.
            if let u = f["url"] as? String, mf.hasVideo {
                let proto = (f["protocol"] as? String ?? "").lowercased()
                let hdrs = f["http_headers"] as? [String: String] ?? [:]
                var score = 0
                if mf.hasAudio { score += 100 }
                if proto.hasPrefix("http") && !proto.contains("dash") { score += 50 }
                if proto.contains("m3u8") { score += 30 }
                if mf.ext == "mp4" { score += 20 }
                if let h { score += h <= 720 ? h / 20 : -h / 40 }
                if (vc ?? "").hasPrefix("avc") || (vc ?? "").hasPrefix("h264") { score += 15 }
                if proto.contains("dash") || proto.contains("ism") || proto.contains("f4m") { score -= 200 }
                previewCandidates.append((score, u, hdrs))
                // Sites without a ready-made file with sound (YouTube today): the stream's master list has both.
                if !mf.hasAudio, proto.contains("m3u8"), let master = f["manifest_url"] as? String {
                    previewCandidates.append((160, master, hdrs))
                }
            }
        }
        // Single-file results (Pinterest, direct mp4…) have "url" at top level.
        if previewCandidates.isEmpty, let u = j["url"] as? String {
            previewCandidates.append((1, u, j["http_headers"] as? [String: String] ?? [:]))
        }
        if let best = previewCandidates.max(by: { $0.score < $1.score }) {
            info.previewURL = best.url
            info.previewHeaders = best.headers
        }
        info.qualities = heights.sorted(by: >)
        info.formats = list
        info.chapters = (j["chapters"] as? [[String: Any]] ?? []).compactMap { c in
            guard let s = c["start_time"] as? Double, let e = c["end_time"] as? Double else { return nil }
            return Chapter(title: c["title"] as? String ?? "Chapter", start: s, end: e)
        }
        info.subtitles = Array((j["subtitles"] as? [String: Any] ?? [:]).keys).sorted()
        // The language YouTube translates from: the declared language, else the first real caption track.
        let auto = (j["automatic_captions"] as? [String: Any] ?? [:]).keys
        info.captionLanguage = (j["language"] as? String).flatMap { $0.isEmpty ? nil : String($0.split(separator: "-").first ?? "") }
            ?? info.subtitles.first(where: { !$0.contains("-") })
            ?? auto.first(where: { $0.hasSuffix("-orig") }).map { String($0.dropLast(5)) }
        let ext = j["ext"] as? String ?? "mp4"
        info.filename = FileNames.sanitize((info.title ?? "video") + "." + ext)
        return info
    }

    // MARK: download

    public final class Run: @unchecked Sendable {
        let process = Process()
        public private(set) var outputPath: String?
        /// Every file the run produced (several clips, chapters). `outputPath` is the first.
        public private(set) var outputPaths: [String] = []
        var log: [String] = []
        let cancelled = Locked(false)
        let stopped = Locked(false)
        /// Ends a live recording cleanly: SIGINT makes yt-dlp tell ffmpeg to finish the file, so it stays playable.
        public func stopRecording() {
            stopped.set(true)
            if process.isRunning { process.interrupt() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
        public func cancel() {
            cancelled.set(true)
            if process.isRunning { process.interrupt() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
        func set(output: String, all: [String]) { outputPath = output; outputPaths = all }
    }

    private let runs = Locked<[String: Run]>([:])
    /// Stops a live recording by job id. False when no such run is active.
    @discardableResult
    public func stopRecording(jobID: String) -> Bool {
        guard let r = runs.get()[jobID] else { return false }
        r.stopRecording()
        return true
    }

    public func arguments(url: String, options o: VideoOptions, folder: String, filename: String?, proxy: String? = nil) -> [String] {
        let s = SettingsStore.shared.current
        var a = baseArgs(cookiesBrowser: o.cookiesFromBrowser ?? s.cookiesBrowser)
        a += ["--newline", "--progress", "--continue", "--no-mtime", "--windows-filenames",
              "-N", "\(max(1, s.concurrentFragments))",
              "--progress-template", "download:[masterdl] %(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(progress.fragment_index)s|%(progress.fragment_count)s|%(progress.elapsed)s",
              "--print", "after_move:[masterdl-file] %(filepath)s",
              "-P", folder, "-P", "temp:\(Paths.dir("tmp").path)"]
        var template = s.filenameTemplate
        if let filename, !filename.isEmpty {
            template = (filename as NSString).deletingPathExtension.replacingOccurrences(of: "%", with: "%%") + ".%(ext)s"
        }
        var base = template
        if base.hasSuffix(".%(ext)s") { base.removeLast(".%(ext)s".count) }
        // The same video with another sound is another file, so the name says which one it is.
        let lang = AudioLanguage.safe(o.audioLanguage)
        if let lang, (filename ?? "").isEmpty { base += " (\(lang))"; template = base + ".%(ext)s" }
        let clips = o.allClips.filter { $0.end == nil || $0.end! > $0.start }
        let live = o.isLive == true
        let splitChapters = (o.splitChapters ?? s.splitByChapters) && clips.isEmpty && o.audioFormat == nil && !live
        if clips.count == 1, let c = clips.first {
            template = base + " (clip \(Self.tag(c.start))-\(Self.tag(c.end ?? 0)))" + ".%(ext)s"
        } else if clips.count > 1 {
            // yt-dlp fills these in per section, so every clip gets its own file.
            template = base + " (clip %(section_start)s-%(section_end)s)" + ".%(ext)s"
        }
        a += ["-o", template]
        if splitChapters { a += ["--split-chapters", "-o", "chapter:" + base + " - %(section_number)02d %(section_title).80B.%(ext)s"] }
        let px = (proxy ?? s.proxyURL).trimmingCharacters(in: .whitespaces)
        if !px.isEmpty { a += ["--proxy", px] }

        if let audio = o.audioFormat {
            a += ["-f", lang.map { "ba[language=\($0)]/b[language=\($0)]/ba/b" } ?? "ba/b", "-x", "--audio-format", audio, "--audio-quality", "0"]
        } else if let fid = o.formatID {
            a += ["-f", fid]
        } else {
            a += ["-f", lang.map { "bv+ba[language=\($0)]/b[language=\($0)]/bv*+ba/b" } ?? "bv*+ba/b"]
            var sort: [String] = []
            if o.quality != "best", let h = Int(o.quality) { sort.append("res:\(h)") } else { sort.append("res") }
            sort.append("fps")
            if o.container == "mp4" { sort += ["vcodec:h264", "acodec:m4a"] }
            a += ["-S", sort.joined(separator: ",")]
            if o.container != "any" { a += ["--merge-output-format", o.container, "--remux-video", o.container] }
        }
        for c in clips { a += ["--download-sections", "*\(Self.secs(c.start))-\(c.end.map(Self.secs) ?? "inf")"] }
        if !clips.isEmpty && o.preciseCut { a.append("--force-keyframes-at-cuts") }
        if o.embedThumbnail { a.append("--embed-thumbnail") }
        if o.embedMetadata { a.append("--embed-metadata") }
        if o.embedChapters && !o.isClip && o.audioFormat == nil { a.append("--embed-chapters") }
        let translate = (o.translateSubtitlesTo ?? s.translateSubtitlesTo).trimmingCharacters(in: .whitespaces)
        let wantSubs = o.subtitles && o.audioFormat == nil
        let wantTranslated = !translate.isEmpty && o.audioFormat == nil && !live
        if wantSubs || wantTranslated {
            var langs: [String] = []
            if wantSubs { langs.append(o.subtitleLanguages) }
            if wantTranslated { langs.append(Self.translatedLangs(to: translate, from: o.captionSource)) }
            a += ["--write-subs", "--write-auto-subs", "--sub-langs", langs.joined(separator: ",")]
            if wantTranslated {
                // .srt next to the video; embedded (and the .srt removed by yt-dlp) only when "Embed subtitles" is on.
                // --ignore-errors: when YouTube rate-limits the translated track (HTTP 429), the video itself still downloads.
                a += ["--convert-subs", (o.subtitles && o.container == "webm") ? "vtt" : "srt", "--sleep-subtitles", "1", "--ignore-errors"]
            }
            if o.subtitles { a.append("--embed-subs") }
        }
        if o.sponsorBlock { a += ["--sponsorblock-remove", "sponsor,selfpromo,interaction"] }
        if o.liveFromStart { a.append("--live-from-start") }
        if live {
            // ffmpeg records, and finishes the file cleanly when yt-dlp is interrupted.
            // (-progress makes ffmpeg report the recorded time every 2 s; -t is the optional duration limit.)
            if !o.liveFromStart {
                var ff = "-progress pipe:2 -stats_period 2"
                if let max = o.liveMaxSeconds, max > 0 { ff += " -t \(Int(max))" }
                a += ["--downloader", "ffmpeg", "--downloader-args", "ffmpeg:" + ff]
            } else if let max = o.liveMaxSeconds, max > 0 {
                a += ["--download-sections", "*0-\(Self.secs(max))"]
            }
        }
        if let items = o.playlistItems {
            a += ["--yes-playlist", "--playlist-items", items]
        } else {
            a.append("--no-playlist")
        }
        a.append(url)
        return a
    }

    /// YouTube names translated captions `<target>-<source>` ("ta-en"). Without a known source, take any translation.
    static func translatedLangs(to target: String, from source: String?) -> String {
        guard let src = source, !src.isEmpty else { return "\(target),\(target)-.*" }
        return src == target ? "\(target),\(target)-orig" : "\(target)-\(src)"
    }

    static func secs(_ d: Double) -> String { String(format: "%.3f", d) }
    static func tag(_ d: Double) -> String {
        let t = Int(d)
        return t >= 3600 ? String(format: "%dh%02dm%02ds", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%02dm%02ds", t / 60, t % 60)
    }

    public func download(url: String, options: VideoOptions, folder: String, filename: String?,
                         proxy: String? = nil, jobID: String? = nil,
                         progress: @escaping @Sendable (VideoProgress) -> Void,
                         log: @escaping @Sendable (String) -> Void) throws -> (Run, Task<String, Error>) {
        guard let ytdlp = Tools.ytdlp else { throw VideoError.toolMissing("yt-dlp") }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let run = Run()
        let p = run.process
        p.executableURL = URL(fileURLWithPath: ytdlp)
        let args = arguments(url: url, options: options, folder: folder, filename: filename, proxy: proxy)
        p.arguments = args
        p.environment = Shell.toolEnvironment()
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let ranges = options.allClips.filter { $0.end == nil || $0.end! > $0.start }
        let clipLengths = ranges.map { ($0.end ?? 0) - $0.start }
        let totalClipLength = clipLengths.contains { $0 <= 0 } ? 0 : clipLengths.reduce(0, +)
        let live = options.isLive == true
        let errors = Locked<[String]>([])
        let outputs = Locked<[String]>([])
        let phase = Locked<Int>(0)
        let started = Date()

        func handle(_ line: String) {
            if line.hasPrefix("[masterdl-file] ") {
                outputs.mutate { $0.append(String(line.dropFirst("[masterdl-file] ".count))) }
                return
            }
            if line.hasPrefix("[masterdl] ") {
                let f = line.dropFirst("[masterdl] ".count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 6 else { return }
                func num(_ s: String) -> Double? { s == "NA" || s == "None" ? nil : Double(s) }
                let done = num(f[1]).map { Int64($0) }
                let total = (num(f[2]) ?? num(f[3])).map { Int64($0) }
                if live {
                    // Recording: no total; the time recorded is what the person watches.
                    let elapsed = f.count >= 9 ? num(f[8]) : nil
                    progress(VideoProgress(downloaded: done, total: nil, speed: num(f[4]), eta: nil, fraction: nil, phase: "Recording",
                                           recorded: elapsed ?? Date().timeIntervalSince(started)))
                    return
                }
                var frac: Double?
                if let d = done, let t = total, t > 0 { frac = Double(d) / Double(t) }
                if f.count >= 8, let fi = num(f[6]), let fc = num(f[7]), fc > 0 { frac = frac ?? fi / fc }
                progress(VideoProgress(downloaded: done, total: total, speed: num(f[4]), eta: num(f[5]), fraction: frac,
                                       phase: phase.get() == 0 ? "Downloading" : "Downloading audio"))
                if f[0] == "finished" { phase.mutate { $0 += 1 } }
                return
            }
            // ffmpeg (clips, live): "time=00:01:02.50 … speed=3.1x"
            if live, line.hasPrefix("out_time=") {
                let parts = line.dropFirst("out_time=".count).prefix(11).split(separator: ":").compactMap { Double($0) }
                if parts.count == 3 {
                    progress(VideoProgress(downloaded: nil, total: nil, speed: nil, eta: nil, fraction: nil, phase: "Recording",
                                           recorded: parts[0] * 3600 + parts[1] * 60 + parts[2]))
                }
                return
            }
            if let r = line.range(of: "time="), !ranges.isEmpty {
                let t = line[r.upperBound...].prefix(11)
                let parts = t.split(separator: ":").compactMap { Double($0) }
                if parts.count == 3 {
                    let secs = parts[0] * 3600 + parts[1] * 60 + parts[2]
                    let doneClips = outputs.get().count
                    var frac: Double?
                    if totalClipLength > 0 {
                        let before = clipLengths.prefix(doneClips).reduce(0, +)
                        frac = min(1, (before + secs) / totalClipLength)
                    } else if doneClips < clipLengths.count, clipLengths[doneClips] > 0 {
                        frac = min(1, secs / clipLengths[doneClips])
                    }
                    if let frac {
                        progress(VideoProgress(downloaded: nil, total: nil, speed: nil, eta: nil, fraction: frac, phase: "Cutting clip"))
                    }
                }
                return
            }
            if line.hasPrefix("[Merger]") || line.hasPrefix("[ExtractAudio]") || line.hasPrefix("[EmbedThumbnail]")
                || line.hasPrefix("[VideoRemuxer]") || line.hasPrefix("[FixupM3u8]") || line.hasPrefix("[Metadata]") || line.hasPrefix("[EmbedSubtitle]") {
                let name = line.hasPrefix("[Merger]") ? "Merging video and audio" : line.hasPrefix("[ExtractAudio]") ? "Converting audio" : "Finishing"
                progress(VideoProgress(downloaded: nil, total: nil, speed: nil, eta: nil, fraction: nil, phase: name))
            }
            if line.hasPrefix("[SplitChapters]") {
                progress(VideoProgress(downloaded: nil, total: nil, speed: nil, eta: nil, fraction: nil, phase: "Splitting chapters"))
            }
            if line.contains("ERROR") { errors.mutate { $0.append(Self.clean(line)) } }
            log(line)
        }

        func pump(_ pipe: Pipe) {
            var pending = Data()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                pending.append(d)
                while let i = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let lineData = pending[pending.startIndex..<i]
                    pending.removeSubrange(pending.startIndex...i)
                    let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    if !line.isEmpty { handle(line) }
                }
            }
        }
        pump(out)
        pump(err)
        if let jobID { runs.mutate { $0[jobID] = run } }

        let task = Task<String, Error>.detached { [runs] in
            defer { if let jobID { runs.mutate { $0[jobID] = nil } } }
            try p.run()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                p.terminationHandler = { _ in c.resume() }
                if !p.isRunning { p.terminationHandler = nil; c.resume() }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let stopped = run.stopped.get()
            if run.cancelled.get() && !stopped {
                throw HTTPError.cancelled
            }
            var files = outputs.get().filter { FileManager.default.fileExists(atPath: $0) }
            guard p.terminationStatus == 0 || (stopped && !files.isEmpty) else {
                throw VideoError.failed(errors.get().last ?? "yt-dlp exited with code \(p.terminationStatus)")
            }
            guard !files.isEmpty else { throw VideoError.failed("yt-dlp finished but reported no file") }
            if options.isClip { files = Self.nameClips(files, ranges: ranges) }
            if let first = files.first, (options.splitChapters ?? SettingsStore.shared.current.splitByChapters), !options.isClip, !live {
                files += Self.chapterFiles(of: first, since: started)
            }
            run.set(output: files[0], all: files)
            return files[0]
        }
        return (run, task)
    }

    /// Several clips (or labelled ones) get readable names: "<title> – <label>.mp4" or "<title> (clip 01m20s-02m05s).mp4".
    static func nameClips(_ files: [String], ranges: [ClipRange]) -> [String] {
        guard files.count == ranges.count, files.count > 1 || ranges.first?.label?.isEmpty == false else { return files }
        let fm = FileManager.default
        return zip(files, ranges).map { path, r in
            let ns = path as NSString
            var stem = ns.deletingPathExtension
            if let t = stem.range(of: " (clip ", options: .backwards) { stem = String(stem[..<t.lowerBound]) }
            let label = r.label.map { FileNames.sanitize($0.trimmingCharacters(in: .whitespaces)) } ?? ""
            let suffix = label.isEmpty ? " (clip \(tag(r.start))-\(r.end.map(tag) ?? "end"))" : " – \(label)"
            var candidate = stem + suffix + "." + ns.pathExtension
            var n = 2
            while fm.fileExists(atPath: candidate) && candidate != path {
                candidate = stem + suffix + " \(n)." + ns.pathExtension
                n += 1
            }
            guard candidate != path, (try? fm.moveItem(atPath: path, toPath: candidate)) != nil else { return path }
            return candidate
        }
    }

    /// Files yt-dlp's --split-chapters wrote next to the main one ("<main> - 01 Intro.mp4").
    static func chapterFiles(of main: String, since: Date) -> [String] {
        let ns = main as NSString
        let dir = ns.deletingLastPathComponent
        let prefix = (ns.lastPathComponent as NSString).deletingPathExtension
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasPrefix(prefix + " - ") && $0 != ns.lastPathComponent }
            .map { (dir as NSString).appendingPathComponent($0) }
            .filter {
                let m = (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? nil
                return (m ?? .distantPast) >= since.addingTimeInterval(-2)
            }
            .sorted()
    }

    // MARK: tools

    /// Installs/updates the standalone yt-dlp build from the official GitHub releases into our bin folder.
    public func installOrUpdateYtdlp() async throws -> String {
        let dest = Paths.bin.appendingPathComponent("yt-dlp_macos")
        if FileManager.default.isExecutableFile(atPath: dest.path) {
            let r = await Task.detached { Shell.run(dest.path, ["-U"], timeout: 180) }.value
            return r.out.split(separator: "\n").last.map(String.init) ?? "Updated"
        }
        let src = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
        let (tmp, resp) = try await URLSession.shared.download(from: src)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw VideoError.failed("Couldn't download yt-dlp") }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        chmod(dest.path, 0o755)
        let v = Shell.run(dest.path, ["--version"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        return "yt-dlp \(v) installed"
    }
}
