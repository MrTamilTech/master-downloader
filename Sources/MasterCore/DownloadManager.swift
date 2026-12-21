import Combine
import CryptoKit
import Foundation

public struct DuplicateError: LocalizedError {
    public let existing: Job
    public var errorDescription: String? { "Already in your downloads: \(existing.title)" }
}

public struct AddOptions: Sendable {
    public var kind: JobKind?
    public var video: VideoOptions?
    public var folder: String?
    public var filename: String?
    public var title: String?
    public var source: JobSource = .manual
    public var headers: [String: String]?
    public var cookies: String?
    public var referrer: String?
    public var start = true
    public var scheduledAt: Date?
    /// One entry per torrent file; 0 = skip.
    public var torrentPriorities: [Int]?
    public var sequential = false
    public var checksum: String?
    public var allowDuplicate = false
    public var speedLimit: Int64?
    /// Already-resolved info (from the UI or a probe), saves a second lookup.
    public var info: LinkInfo?
    /// For playlists: which entries (1-based). nil = all.
    public var playlistSelection: [Int]?
    // Extra source URLs for the same file, and a per-download proxy.
    public var mirrors: [String]?
    public var proxy: String?
    /// Set by Automation.applyRules, copied onto exactly the job(s) this add creates.
    public var ruleID: String?
    public var ruleCategory: String?
    public init() {}
}

@MainActor
public final class DownloadManager: ObservableObject {
    public static let shared = DownloadManager()

    @Published public private(set) var jobs: [Job] = []
    @Published public private(set) var networks: [NetworkInterfaceInfo] = []
    @Published public private(set) var totalSpeed: Double = 0
    @Published public private(set) var tools = Tools.Status()

    /// UI hooks (menu bar panel, sounds, notifications).
    public var onJobFinished: ((Job) -> Void)?
    public var onJobFailed: ((Job) -> Void)?
    public var onJobAdded: ((Job) -> Void)?
    public var onNeedsChoice: ((Job) -> Void)?
    public var onQueueDrained: (() -> Void)?

    private var files: [String: SegmentedDownloader] = [:]
    private var videos: [String: VideoEngine.Run] = [:]
    private var hashToJob: [String: String] = [:]
    private var saveScheduled = false
    private var timers: [Timer] = []
    private var hadActive = false
    private var lastTick = Date()
    private var tickCount = 0
    private var settings: AppSettings { SettingsStore.shared.current }

    private init() {
        load()
        NetworkMonitor.shared.onChange = { [weak self] list in
            Task { @MainActor in
                self?.networks = list
                TorrentEngine.shared.applySettings()
            }
        }
        networks = NetworkMonitor.shared.interfaces()
        timers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            DispatchQueue.global().async { TorrentEngine.shared.saveResumeData() }
        })
        Task.detached { let t = Tools.status(); await MainActor.run { DownloadManager.shared.tools = t } }
        restoreTorrents()
    }

    // MARK: persistence

    private func load() {
        guard let data = try? Data(contentsOf: Paths.jobsFile),
              let list = try? JSONDecoder().decode([Job].self, from: data) else { return }
        jobs = list.map { j in
            var j = j
            j.speed = 0
            j.eta = nil
            if [.downloading, .probing, .processing].contains(j.status) && j.kind != .torrent { j.status = .queued }
            // A retry that was waiting when the app quit goes back in the queue.
            if j.status == .paused && j.detail?.hasPrefix("Retrying soon") == true { j.status = .queued; j.detail = nil }
            return j
        }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            self.saveNow()
        }
    }

    public func saveNow() {
        let snapshot = jobs
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: Paths.jobsFile, options: .atomic) }
        }
    }

    public func shutdown() {
        for (_, f) in files { f.cancel() }
        for (_, v) in videos { v.cancel() }
        if let d = try? JSONEncoder().encode(jobs) { try? d.write(to: Paths.jobsFile, options: .atomic) }
        TorrentEngine.shared.shutdown()
    }

    // MARK: lookup

    public func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    /// Change a job from outside the manager (automation renames, editor flags…). Saved like any update.
    public func modify(_ id: String, _ change: (inout Job) -> Void) { update(id, change) }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
        jobs[i].updatedAt = Date()
        scheduleSave()
    }

    // MARK: add

    public func probe(_ url: String) async throws -> LinkInfo {
        try await LinkResolver.resolve(url)
    }

    @discardableResult
    public func add(url raw: String, options opts: AddOptions = AddOptions()) async throws -> Job {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var o = opts
        if !o.allowDuplicate, let dup = jobs.first(where: {
            $0.url == url && $0.status != .canceled && $0.status != .failed
                && $0.video?.clipStart == o.video?.clipStart && $0.video?.clipEnd == o.video?.clipEnd
                && $0.video?.clips == o.video?.clips
                && ($0.video?.audioFormat != nil) == (o.video?.audioFormat != nil)
                && $0.video?.audioLanguage == o.video?.audioLanguage
        }) {
            throw DuplicateError(existing: dup)
        }
        let info: LinkInfo
        if let given = o.info { info = given } else { info = try await LinkResolver.resolve(url, headers: o.headers ?? [:], cookies: o.cookies) }
        Automation.applyRules(url: url, info: info, options: &o)

        if info.kind == .playlist, o.kind != .torrent, o.kind != .file {
            let picked = info.entries.filter { o.playlistSelection?.contains($0.index) ?? true }
            guard !picked.isEmpty else { throw VideoError.unsupported("This playlist is empty") }
            var first: Job?
            for e in picked.prefix(1000) {
                var opts = o
                opts.info = nil
                opts.title = e.title
                opts.source = .playlist
                opts.allowDuplicate = true
                var j = makeJob(url: e.url, info: nil, options: opts, fallbackKind: o.video?.audioFormat != nil ? .audio : .video)
                j.thumbnail = e.thumbnail
                j.duration = e.duration
                if let folder = o.folder ?? Optional(settings.folder(for: settings.category(forFilename: "", kind: j.kind))) {
                    j.folder = (folder as NSString).appendingPathComponent(FileNames.sanitize(info.title ?? "Playlist"))
                }
                insert(j, start: o.start)
                if first == nil { first = j }
            }
            return first!
        }

        let kind: JobKind = o.kind ?? {
            switch info.kind {
            case .torrent: return .torrent
            case .media, .playlist: return o.video?.audioFormat != nil ? .audio : .video
            case .file, .page: return o.video?.isClip == true || o.video?.audioFormat != nil ? .video : .file
            }
        }()
        let j = makeJob(url: url, info: info, options: o, fallbackKind: kind)
        insert(j, start: o.start)
        return j
    }

    private func makeJob(url: String, info: LinkInfo?, options o: AddOptions, fallbackKind kind: JobKind) -> Job {
        let s = settings
        var title = o.title ?? info?.title ?? info?.filename ?? URL(string: url)?.lastPathComponent ?? "Download"
        if title.isEmpty { title = "Download" }
        var name = o.filename ?? info?.filename
        if kind == .file, name == nil { name = FileNames.sanitize(title) }
        let category = s.category(forFilename: name ?? "", kind: kind)
        let folder = o.folder ?? s.folder(for: category)
        var j = Job(url: url, kind: kind, title: title, folder: folder)
        j.category = category?.name ?? "Other"
        if let id = o.ruleID {
            j.ruleApplied = id
            if let rc = o.ruleCategory, !rc.isEmpty { j.category = rc }
        }
        j.source = o.source
        j.headers = o.headers
        j.cookies = o.cookies
        j.referrer = o.referrer
        j.thumbnail = info?.thumbnail
        j.duration = info?.duration
        j.site = info?.site ?? Links.host(url)
        j.checksum = o.checksum
        j.speedLimit = o.speedLimit
        j.scheduledAt = o.scheduledAt
        j.mirrors = o.mirrors
        j.proxy = o.proxy
        if kind == .file {
            j.totalBytes = info?.size
            j.resumable = info?.resumable
            j.etag = info?.etag
            j.lastModified = info?.lastModified
            if let n = name {
                j.filename = s.duplicateAction == "overwrite" ? n : FileNames.unique(in: folder, name: n)
            }
        }
        if kind == .video || kind == .audio {
            var v = o.video ?? VideoOptions()
            if o.video == nil {
                v.quality = s.defaultQuality
                v.container = s.defaultContainer
                v.preciseCut = s.preciseClips
                v.subtitles = s.embedSubtitles
                v.subtitleLanguages = s.subtitleLanguages
                v.sponsorBlock = s.sponsorBlock
            }
            if kind == .audio && v.audioFormat == nil { v.audioFormat = s.defaultAudioFormat }
            // Live streams record through ffmpeg; translated captions start from the video's own language.
            if info?.isLive == true { v.isLive = true }
            if v.captionSource == nil { v.captionSource = info?.captionLanguage }
            j.video = v
            j.filename = o.filename
            let ranges = v.allClips
            if ranges.count > 1 {
                j.title += ", \(ranges.count) clips"
            } else if v.isClip {
                let c = ranges.first ?? ClipRange(start: 0, end: nil)
                j.title += ", clip \(Format.short(c.start)) to \(Format.short(c.end ?? (info?.duration ?? 0)))"
            } else if v.isLive == true {
                j.title += ", live recording"
            }
        }
        if kind == .torrent {
            j.title = info?.title ?? title
            j.totalBytes = info?.size
            j.infoHash = info?.infoHash
            j.sequential = o.sequential
            if var files = info?.torrentFiles {
                if let pr = o.torrentPriorities {
                    for i in files.indices where i < pr.count { files[i].priority = pr[i] }
                }
                j.torrentFiles = files
            }
            if info?.url.hasPrefix("/") == true {
                // Keep our own copy of the .torrent file.
                let dest = Paths.torrentFiles.appendingPathComponent("\(info?.infoHash ?? j.id).torrent")
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(atPath: info!.url, toPath: dest.path)
                j.url = info?.finalURL ?? url
                j.detail = dest.path
            }
        }
        if j.scheduledAt != nil { j.status = .scheduled }
        return j
    }

    private func insert(_ j: Job, start: Bool) {
        var j = j
        if !start && j.status == .queued { j.status = .paused }
        jobs.insert(j, at: 0)
        scheduleSave()
        onJobAdded?(j)
        tick()
    }

    // MARK: control

    public func pause(_ id: String) {
        guard let j = job(id) else { return }
        switch j.kind {
        case .file:
            if let f = files[id] { f.cancel() } else { update(id) { $0.status = .paused } }
        case .video, .audio:
            if let v = videos[id] { v.cancel() }
            update(id) { $0.status = .paused; $0.speed = 0 }
        case .torrent:
            if let h = j.infoHash { TorrentEngine.shared.pause(h) }
            update(id) { $0.status = .paused; $0.speed = 0 }
        }
    }

    public func resume(_ id: String) {
        guard let j = job(id) else { return }
        if j.kind == .torrent, let h = j.infoHash, hashToJob[h] != nil {
            TorrentEngine.shared.resume(h)
            update(id) { $0.status = j.progress >= 1 ? .seeding : .downloading; $0.error = nil }
            return
        }
        update(id) { $0.status = .queued; $0.error = nil; $0.scheduledAt = nil }
        tick()
    }

    public func retry(_ id: String) {
        update(id) { $0.retries = 0; $0.error = nil; $0.status = .queued }
        tick()
    }

    public func pauseAll() { jobs.filter { $0.status.isActive || $0.status == .queued || $0.status == .seeding }.forEach { pause($0.id) } }
    public func resumeAll() { jobs.filter { $0.status == .paused || $0.status == .failed }.forEach { resume($0.id) } }

    public func remove(_ id: String, deleteFiles: Bool = false) {
        guard let j = job(id) else { return }
        files[id]?.cancel()
        files[id] = nil
        videos[id]?.cancel()
        videos[id] = nil
        if j.kind == .torrent, let h = j.infoHash {
            // Never let libtorrent delete outright: remove from the session, then move the content to the Trash.
            TorrentEngine.shared.remove(h, deleteFiles: false)
            hashToJob[h] = nil
        }
        if deleteFiles, j.kind == .torrent {
            var target = j.outputPath
            if target == nil, !j.title.isEmpty { target = (j.folder as NSString).appendingPathComponent(j.title) }
            if let target {
                let base = URL(fileURLWithPath: j.folder).standardizedFileURL.path
                let t = URL(fileURLWithPath: target).standardizedFileURL.path
                if t.hasPrefix(base.hasSuffix("/") ? base : base + "/") {
                    try? FileManager.default.trashItem(at: URL(fileURLWithPath: target), resultingItemURL: nil)
                }
            }
        }
        if j.kind == .file, let n = j.filename {
            let part = (j.folder as NSString).appendingPathComponent(n) + ".masterdl"
            try? FileManager.default.removeItem(atPath: part)
        }
        if deleteFiles, j.kind != .torrent {
            // Multi-clip and chapter jobs have several files; trash every one of them.
            let paths = Set((j.outputPaths ?? []) + [j.outputPath].compactMap { $0 })
            for out in paths { try? FileManager.default.trashItem(at: URL(fileURLWithPath: out), resultingItemURL: nil) }
        }
        jobs.removeAll { $0.id == id }
        scheduleSave()
    }

    /// Remove finished items from the list only (files stay). Returns them for Undo.
    @discardableResult
    public func clearFinished(completed: Bool, failed: Bool) -> [Job] {
        let gone = jobs.filter { (completed && ($0.status == .completed || $0.status == .canceled)) || (failed && $0.status == .failed) }
        for j in gone where j.status == .failed {
            files[j.id]?.cancel(); files[j.id] = nil
            videos[j.id]?.cancel(); videos[j.id] = nil
            if j.kind == .torrent, let h = j.infoHash { TorrentEngine.shared.remove(h, deleteFiles: false); hashToJob[h] = nil }
        }
        let ids = Set(gone.map(\.id))
        jobs.removeAll { ids.contains($0.id) }
        scheduleSave()
        return gone
    }

    /// Put cleared items back (Undo).
    public func restore(_ list: [Job]) {
        let have = Set(jobs.map(\.id))
        jobs.append(contentsOf: list.filter { !have.contains($0.id) })
        jobs.sort { $0.createdAt > $1.createdAt }
        scheduleSave()
    }

    public func clearCompleted() {
        jobs.removeAll { $0.status == .completed || $0.status == .canceled }
        scheduleSave()
    }

    public func setPriority(_ id: String, _ p: Int) { update(id) { $0.priority = p } }

    public func setSpeedLimit(_ id: String, _ bps: Int64?) {
        update(id) { $0.speedLimit = bps }
        files[id]?.setSpeedLimit(bps ?? 0)
        if let h = job(id)?.infoHash { TorrentEngine.shared.setLimits(h, down: Int(bps ?? 0), up: 0) }
    }

    public func setTorrentFiles(_ id: String, priorities: [Int]) {
        guard let j = job(id), let h = j.infoHash else { return }
        TorrentEngine.shared.setPriorities(h, priorities)
        update(id) { job in
            if var f = job.torrentFiles {
                for i in f.indices where i < priorities.count { f[i].priority = priorities[i] }
                job.torrentFiles = f
            }
            if job.status == .choosing { job.status = .downloading }
        }
        TorrentEngine.shared.resume(h)
    }

    public func setSequential(_ id: String, _ on: Bool) {
        guard let h = job(id)?.infoHash else { return }
        TorrentEngine.shared.setSequential(h, on)
        update(id) { $0.sequential = on }
    }

    /// "Play now": sequential download + piece deadlines for one file, and a loopback URL a player can open.
    public func streamTorrentFile(_ id: String, fileIndex: Int) async throws -> URL {
        guard let j = job(id), j.kind == .torrent, let h = j.infoHash, let f = j.torrentFiles?.first(where: { $0.index == fileIndex }) else {
            throw VideoError.failed("The torrent has no file list yet. Wait for its metadata.")
        }
        TorrentEngine.shared.streamPrepare(h, file: fileIndex)
        update(id) {
            $0.sequential = true
            if var files = $0.torrentFiles, let i = files.firstIndex(where: { $0.index == fileIndex }) {
                if files[i].priority == 0 { files[i].priority = 7 }
                $0.torrentFiles = files
            }
            if $0.status == .choosing || $0.status == .paused { $0.status = .downloading }
        }
        TorrentEngine.shared.resume(h)
        return try await TorrentStreamer.shared.streamURL(hash: h, fileIndex: fileIndex, name: (f.path as NSString).lastPathComponent)
    }

    public func torrentTrackers(_ id: String) -> [TorrentTracker] {
        guard let h = job(id)?.infoHash else { return [] }
        return TorrentEngine.shared.trackers(h)
    }

    public func setTorrentTrackers(_ id: String, urls: [String]) {
        guard let h = job(id)?.infoHash else { return }
        TorrentEngine.shared.replaceTrackers(h, urls: urls)
    }

    /// Which network filled each piece-map cell of a torrent (estimate; nil = unknown).
    public func torrentPieceNetworks(_ id: String) -> [String?] { TorrentNetTracker.shared.pieceNetworks(id) }

    public func torrentPieces(_ id: String, buckets: Int = 300) -> TorrentPieceStates? {
        guard let h = job(id)?.infoHash else { return nil }
        return TorrentEngine.shared.pieceStates(h, buckets: buckets)
    }

    public func torrentPeers(_ id: String) -> [TorrentPeer] {
        guard let h = job(id)?.infoHash else { return [] }
        return TorrentEngine.shared.peers(h)
    }

    public func applySettings() {
        Limiters.reload()
        TorrentEngine.shared.applySettings()
        networks = NetworkMonitor.shared.interfaces()
        objectWillChange.send()
    }

    public func refreshTools() {
        Task.detached { let t = Tools.status(); await MainActor.run { DownloadManager.shared.tools = t } }
    }

    // MARK: queue

    private var activeCount: Int {
        jobs.filter { ($0.status == .downloading || $0.status == .probing || $0.status == .processing) }.count
    }

    private func tick() {
        let now = Date()
        EngineExtras.tick()
        for j in jobs where j.status == .scheduled {
            if let at = j.scheduledAt, at <= now { update(j.id) { $0.status = .queued; $0.scheduledAt = nil } }
        }
        if settings.schedule.allows(now) {
            let queued = QueueOrder.waiting(jobs)
            var slots = max(1, settings.maxConcurrentDownloads) - activeCount
            for j in queued where slots > 0 {
                start(j.id)
                slots -= 1
            }
        } else {
            // Outside the window: pause whatever is running (it resumes when the window opens).
            for j in jobs where j.status == .downloading && j.kind != .torrent {
                pause(j.id)
                update(j.id) { $0.status = .queued }
            }
        }
        pollTorrents()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        tickCount += 1
        let names = Dictionary(networks.map { ($0.name, (name: $0.displayName, type: $0.type)) }, uniquingKeysWith: { a, _ in a })
        for j in jobs where j.status == .downloading { update(j.id) { JobStats.sample(&$0, dt: dt, names: names) } }
        totalSpeed = jobs.reduce(0) { $0 + ($1.status == .downloading || $1.status == .seeding ? $1.speed : 0) }
        let active = jobs.contains { $0.status.isActive || $0.status == .queued }
        if hadActive && !active { onQueueDrained?() }
        hadActive = active
    }

    private func start(_ id: String) {
        guard let j = job(id) else { return }
        switch j.kind {
        case .file: startFile(j)
        case .video, .audio: startVideo(j)
        case .torrent: startTorrent(j)
        }
    }

    // MARK: file engine

    private func startFile(_ j: Job) {
        update(j.id) {
            $0.status = .probing
            // Say it is a retry, and why, instead of a bare "Checking link".
            $0.detail = $0.retries > 0 ? "Retry \($0.retries) of \(Self.maxRetries)" + ($0.error.map { " · \($0)" } ?? "") : nil
            $0.error = nil
        }
        Task {
            do {
                var j = j
                var hdr = j.headers ?? [:]
                if let c = j.cookies, !c.isEmpty { hdr["Cookie"] = c }
                if let r = j.referrer { hdr["Referer"] = r }
                // Per-job proxy wins over the global one.
                let proxy = ProxySpec.effective(job: j.proxy)
                var suggestedName: String?
                var startURL = URL(string: j.url)!
                // A Metalink document names the real URLs, mirrors, size and checksum.
                if Metalink.looksLikeMetalink(startURL), let ml = try await Metalink.fetch(startURL, headers: hdr, proxy: proxy), let primary = ml.primary {
                    startURL = primary
                    suggestedName = ml.name
                    j.url = primary.absoluteString
                    j.mirrors = ml.mirrors.map(\.absoluteString)
                    if let sum = ml.checksum { j.checksum = sum }
                    update(j.id) { $0.url = j.url; $0.mirrors = j.mirrors; $0.checksum = j.checksum }
                }
                // A server that accepts connections but never answers must not hold "Checking link" for minutes.
                let (u0, h0) = (startURL, hdr)
                var p = try await withTimeout(Self.probeLimit) { try await Probe.run(u0, headers: h0, proxy: proxy) }
                if EngineMirrors.isMetalink(p), let ml = try await Metalink.fetch(p.finalURL, headers: hdr, proxy: proxy), let primary = ml.primary {
                    suggestedName = ml.name
                    j.url = primary.absoluteString
                    j.mirrors = ml.mirrors.map(\.absoluteString)
                    if let sum = ml.checksum { j.checksum = sum }
                    update(j.id) { $0.url = j.url; $0.mirrors = j.mirrors; $0.checksum = j.checksum }
                    p = try await Probe.run(primary, headers: hdr, proxy: proxy)
                }
                if p.isHTML { throw VideoError.unsupported("The link now opens a web page, not a file (it may have expired).") }
                if hdr["User-Agent"] == nil { hdr["User-Agent"] = p.userAgent }
                var segments = j.segments
                // The file changed on the server: start over.
                if SameFile.changed(size: (j.totalBytes, p.size), tag: (j.etag, p.etag), date: (j.lastModified, p.lastModified)) { segments = nil }
                // A Metalink's own file name replaces the ".meta4" name picked up when the link was added.
                if suggestedName != nil, let f = j.filename, Metalink.looksLikeMetalink(URL(fileURLWithPath: f)) { j.filename = nil }
                var name = j.filename ?? suggestedName ?? p.filename ?? "download"
                if j.filename == nil { name = FileNames.unique(in: j.folder, name: name) }
                guard let path = FileNames.contained(folder: j.folder, name: name) else {
                    throw VideoError.unsupported("The file name would leave the download folder, so it was rejected.")
                }
                update(j.id) {
                    $0.filename = name
                    $0.totalBytes = p.size
                    $0.resumable = p.resumable
                    $0.etag = p.etag
                    $0.lastModified = p.lastModified
                    $0.detail = nil
                    $0.status = .downloading
                    $0.category = SettingsStore.shared.current.category(forFilename: name, kind: .file)?.name ?? $0.category
                }
                // Keep only mirrors that answer, resume, and report the same size.
                let mirrors = await EngineMirrors.usable(candidates: j.mirrors ?? [], primary: p, headers: hdr, proxy: proxy)
                let d = SegmentedDownloader(url: p.finalURL, headers: hdr, finalPath: path, total: p.size,
                                            resumable: p.resumable, segments: segments, speedLimit: j.speedLimit,
                                            mirrors: mirrors, proxy: proxy)
                d.onProgress = { [weak self] snap in
                    Task { @MainActor in
                        self?.update(j.id) {
                            guard $0.status == .downloading else { return }
                            $0.downloadedBytes = snap.downloaded
                            $0.totalBytes = snap.total ?? $0.totalBytes
                            $0.speed = snap.speed
                            $0.eta = snap.eta
                            $0.segments = snap.segments
                            $0.networks = JobStats.merge($0.networks, snap.networks)
                            $0.connections = snap.connections
                        }
                    }
                }
                d.onFinish = { [weak self] result in
                    Task { @MainActor in self?.fileFinished(j.id, path: path, result: result) }
                }
                files[j.id] = d
                d.start()
            } catch {
                fail(j.id, error)
            }
        }
    }

    private func fileFinished(_ id: String, path: String, result: Result<Void, Error>) {
        files[id] = nil
        switch result {
        case .success:
            update(id) {
                $0.outputPath = path
                $0.downloadedBytes = $0.totalBytes ?? $0.downloadedBytes
                $0.segments = nil
            }
            if let sum = job(id)?.checksum, !sum.isEmpty {
                update(id) { $0.status = .processing; $0.detail = "Verifying checksum" }
                Task.detached {
                    let ok = Self.verify(path: path, checksum: sum)
                    await MainActor.run { DownloadManager.shared.update(id) { $0.checksumResult = ok ? "match" : "MISMATCH"; $0.detail = nil } ; DownloadManager.shared.complete(id) }
                }
            } else {
                complete(id)
            }
        case .failure(let e):
            if case HTTPError.cancelled = e {
                update(id) { $0.speed = 0; if $0.status == .downloading { $0.status = .paused } }
            } else {
                fail(id, e)
            }
        }
    }

    nonisolated static func verify(path: String, checksum: String) -> Bool {
        let parts = checksum.split(separator: ":", maxSplits: 1).map(String.init)
        let algo = parts.count == 2 ? parts[0].lowercased() : (checksum.count == 32 ? "md5" : checksum.count == 40 ? "sha1" : "sha256")
        let expected = (parts.count == 2 ? parts[1] : checksum).lowercased()
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        var sha256 = SHA256(), sha1 = Insecure.SHA1(), md5 = Insecure.MD5()
        while let d = try? h.read(upToCount: 4 << 20), !d.isEmpty {
            switch algo { case "md5": md5.update(data: d); case "sha1": sha1.update(data: d); default: sha256.update(data: d) }
        }
        let hex: String = switch algo {
        case "md5": md5.finalize().map { String(format: "%02x", $0) }.joined()
        case "sha1": sha1.finalize().map { String(format: "%02x", $0) }.joined()
        default: sha256.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return hex == expected
    }

    private func complete(_ id: String) {
        update(id) {
            $0.status = .completed
            $0.completedAt = Date()
            $0.speed = 0
            $0.eta = nil
        }
        guard let j = job(id) else { return }
        onJobFinished?(j)
        Automation.jobCompleted(j)
    }

    static let maxRetries = 3
    static let probeLimit: TimeInterval = 90

    private func fail(_ id: String, _ error: Error) {
        let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        guard let j = job(id) else { return }
        // Transient errors get a few automatic retries.
        let transient = !(error is VideoError) && !(error is DuplicateError) && j.retries < Self.maxRetries
        update(id) {
            $0.error = msg
            $0.speed = 0
            $0.retries += 1
            $0.detail = nil
            // Wait a little before a retry (5 s, 15 s, 30 s) so a struggling server gets a moment.
            $0.status = transient ? .paused : .failed
            if transient { $0.detail = "Retrying soon · \(msg)" }
        }
        if transient {
            let wait = [5.0, 15.0, 30.0][min(j.retries, 2)]
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                // Only if nobody paused, removed or restarted it meanwhile.
                self?.update(id) { if $0.status == .paused && $0.detail?.hasPrefix("Retrying soon") == true { $0.status = .queued; $0.detail = nil } }
            }
        }
        if !transient, let j = job(id) { onJobFailed?(j) }
    }

    // MARK: video engine

    private func startVideo(_ j: Job) {
        update(j.id) { $0.status = .downloading; $0.error = nil; $0.detail = "Starting" }
        do {
            let (run, task) = try VideoEngine.shared.download(
                url: j.url, options: j.video ?? VideoOptions(), folder: j.folder, filename: j.filename,
                proxy: j.proxy, jobID: j.id,
                progress: { [weak self] p in
                    Task { @MainActor in
                        self?.update(j.id) {
                            guard $0.status == .downloading || $0.status == .processing else { return }
                            $0.detail = p.phase
                            if p.phase == "Recording" {
                                $0.status = .downloading
                                if let d = p.downloaded { $0.downloadedBytes = d }
                                $0.totalBytes = nil
                                $0.speed = p.speed ?? 0
                                $0.eta = nil
                                $0.detail = "Recording · " + Format.timecode(p.recorded ?? 0)
                            } else if p.phase.hasPrefix("Downloading") {
                                $0.status = .downloading
                                if let t = p.total { $0.totalBytes = t }
                                if let d = p.downloaded { $0.downloadedBytes = d }
                                else if let f = p.fraction, let t = $0.totalBytes { $0.downloadedBytes = Int64(Double(t) * f) }
                                else if let f = p.fraction { $0.totalBytes = 1000; $0.downloadedBytes = Int64(f * 1000) }
                                $0.speed = p.speed ?? 0
                                $0.eta = p.eta
                            } else if p.phase == "Cutting clip", let f = p.fraction {
                                $0.totalBytes = 1000
                                $0.downloadedBytes = Int64(f * 1000)
                                $0.speed = 0
                            } else {
                                $0.status = .processing
                                $0.speed = 0
                                $0.eta = nil
                            }
                        }
                    }
                },
                log: { _ in })
            videos[j.id] = run
            Task {
                do {
                    let path = try await task.value
                    videos[j.id] = nil
                    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? nil
                    update(j.id) {
                        $0.outputPath = path
                        $0.outputPaths = run.outputPaths.count > 1 ? run.outputPaths : nil
                        $0.subtitlePaths = VideoPost.subtitleFiles(for: path)
                        $0.filename = (path as NSString).lastPathComponent
                        $0.totalBytes = size ?? $0.totalBytes
                        $0.downloadedBytes = size ?? $0.downloadedBytes
                        $0.detail = VideoPost.subtitleNote(options: $0.video, subs: $0.subtitlePaths)
                    }
                    complete(j.id)
                    afterVideoCompleted(j.id)
                } catch {
                    videos[j.id] = nil
                    if case HTTPError.cancelled = error {
                        update(j.id) { if $0.status != .paused { $0.status = .paused }; $0.speed = 0 }
                    } else {
                        fail(j.id, error)
                    }
                }
            }
        } catch {
            fail(j.id, error)
        }
    }

    // MARK: torrents

    private func restoreTorrents() {
        for j in jobs where j.kind == .torrent && ![.canceled, .failed].contains(j.status) {
            if j.status == .completed { continue }
            startTorrent(j, restoring: true)
        }
    }

    private func startTorrent(_ j: Job, restoring: Bool = false) {
        var req = TorrentEngine.AddRequest(savePath: j.folder)
        if let h = j.infoHash {
            req.resumePath = TorrentEngine.resumePath(h)
            let saved = Paths.torrentFiles.appendingPathComponent("\(h).torrent").path
            if FileManager.default.fileExists(atPath: saved) { req.torrentPath = saved }
        }
        if req.torrentPath == nil {
            if Links.isMagnet(j.url) { req.magnet = j.url }
            else if let d = j.detail, FileManager.default.fileExists(atPath: d) { req.torrentPath = d }
            else if FileManager.default.fileExists(atPath: j.url) { req.torrentPath = j.url }
            else { req.magnet = j.url }
        }
        req.paused = j.status == .paused
        req.sequential = j.sequential ?? false
        do {
            let h = try TorrentEngine.shared.add(req)
            hashToJob[h] = j.id
            if let files = j.torrentFiles, files.contains(where: { $0.priority != 4 }) {
                TorrentEngine.shared.setPriorities(h, files.map(\.priority))
            }
            if let lim = j.speedLimit { TorrentEngine.shared.setLimits(h, down: Int(lim), up: 0) }
            update(j.id) {
                $0.infoHash = h
                if !restoring || $0.status == .queued { $0.status = .downloading }
                $0.error = nil
            }
        } catch {
            fail(j.id, error)
        }
    }

    private func pollTorrents() {
        Torrent.tick()
        guard !hashToJob.isEmpty else { return }
        let s = settings
        for ev in TorrentEngine.shared.events() {
            guard let id = hashToJob[ev.info_hash], let j = job(id) else { continue }
            switch ev.type {
            case "metadata":
                _ = TorrentEngine.shared.saveTorrentFile(ev.info_hash)
                let files = TorrentEngine.shared.files(ev.info_hash)
                update(id) { $0.torrentFiles = files }
                if s.torrentAskFiles && j.torrentFiles == nil && files.count > 1 {
                    TorrentEngine.shared.pause(ev.info_hash)
                    update(id) { $0.status = .choosing }
                    if let j = job(id) { onNeedsChoice?(j) }
                }
            case "error":
                update(id) { $0.error = ev.message }
            default: break
            }
        }
        let statuses = TorrentEngine.shared.statuses()
        for st in statuses {
            guard let id = hashToJob[st.info_hash], let j = job(id) else { continue }
            let wasDone = j.status == .completed || j.status == .seeding
            update(id) {
                if !st.name.isEmpty { $0.title = st.name }
                $0.totalBytes = st.has_metadata ? st.total_wanted : $0.totalBytes
                $0.downloadedBytes = st.total_wanted_done
                $0.speed = st.download_rate
                $0.uploadSpeed = st.upload_rate
                $0.peers = st.num_peers
                $0.seeds = st.num_seeds
                $0.uploaded = st.total_upload
                $0.ratio = st.ratio
                $0.eta = st.download_rate > 0 ? Double(st.total_wanted - st.total_wanted_done) / st.download_rate : nil
                $0.outputPath = (st.save_path as NSString).appendingPathComponent(st.name)
                if !st.error.isEmpty { $0.error = st.error }
                guard $0.status != .paused && $0.status != .choosing else { return }
                if !st.has_metadata { $0.status = .probing; $0.detail = "Finding peers and metadata…" }
                else if st.finished || st.seeding { $0.status = .seeding; $0.detail = nil }
                else { $0.status = .downloading; $0.detail = nil }
                if st.has_metadata && $0.torrentFiles == nil { $0.torrentFiles = TorrentEngine.shared.files(st.info_hash) }
            }
            if let cur = job(id), cur.status == .downloading {
                let peers = TorrentEngine.shared.peers(st.info_hash)
                let nets = TorrentNetTracker.shared.update(jobID: id, peers: peers, networks: networks, old: cur.networks)
                update(id) { $0.networks = nets }
                if tickCount % 2 == 0, let ps = TorrentEngine.shared.pieceStates(st.info_hash, buckets: TorrentNetTracker.buckets) {
                    TorrentNetTracker.shared.creditPieces(jobID: id, states: ps, speeds: nets.mapValues(\.speed))
                }
            }
            guard let now = job(id) else { continue }
            if (st.finished || st.seeding) && !wasDone && now.status == .seeding {
                update(id) { $0.completedAt = Date() }
                if let j = job(id) { onJobFinished?(j); Automation.jobCompleted(j) }
            }
            // Stop seeding at the target ratio / time.
            if now.status == .seeding {
                let ratioDone = s.torrentSeedRatio > 0 && st.ratio >= s.torrentSeedRatio
                let timeDone = s.torrentSeedMinutes > 0 && Date().timeIntervalSince(now.completedAt ?? Date()) > Double(s.torrentSeedMinutes * 60)
                if s.torrentStopSeedingWhenDone || ratioDone || timeDone {
                    TorrentEngine.shared.pause(st.info_hash)
                    update(id) { $0.status = .completed; $0.speed = 0; $0.uploadSpeed = 0 }
                }
            }
        }
    }
}
