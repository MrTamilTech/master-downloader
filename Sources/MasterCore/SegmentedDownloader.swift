import Foundation
import Network

public struct FileProgress: Sendable {
    public var downloaded: Int64
    public var total: Int64?
    public var speed: Double
    public var eta: Double?
    public var segments: [Segment]
    public var networks: [String: NetworkShare]
    public var connections: Int
}

/// Remembers how many parallel connections a host tolerated on each network (forgotten after 6 hours).
public enum HostMemory {
    struct Entry: Codable { var limit: Int; var at: Date }
    private static let store = Locked<[String: Entry]>({
        (try? Data(contentsOf: Paths.hostsFile)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }())

    public static func limit(_ key: String) -> Int? {
        guard let e = store.get()[key], Date().timeIntervalSince(e.at) < 6 * 3600 else { return nil }
        return e.limit
    }

    public static func lower(_ key: String, to n: Int) {
        let snapshot = store.mutate { m -> [String: Entry] in
            let current = m[key].flatMap { Date().timeIntervalSince($0.at) < 6 * 3600 ? $0.limit : nil } ?? .max
            m[key] = Entry(limit: max(1, min(n, current)), at: Date())
            return m
        }
        if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: Paths.hostsFile, options: .atomic) }
    }

    public static func reset() {
        store.set([:])
        try? FileManager.default.removeItem(at: Paths.hostsFile)
    }
}

/// Multi-connection, multi-network HTTP downloader.
///
/// The file is a set of byte ranges. Every connection ("stream") is pinned to one network.
/// A free stream takes an untouched range, else splits the range that will take longest to finish,
/// else (near the end) races a slow range on another network — whichever copy lands first wins.
public final class SegmentedDownloader: @unchecked Sendable {
    public let url: URL
    public let headers: [String: String]
    public let finalPath: String
    public var partPath: String { finalPath + ".masterdl" }
    public private(set) var total: Int64?
    public let resumable: Bool

    public var onProgress: (@Sendable (FileProgress) -> Void)?
    public var onFinish: (@Sendable (Result<Void, Error>) -> Void)?

    private struct StreamInfo {
        var network: String
        var bytes: Int64 = 0
        var lastBytes: Int64 = 0
        var speed: Double = 0
        var alive = true
    }

    private struct Work { var index: Int; var pos: Int64; var end: Int64 }

    private let lock = NSLock()
    private var segments: [Segment]
    private var owners: [[Int]]
    private var hedges: [Int]
    private var streams: [Int: StreamInfo] = [:]
    private var netBytes: [String: Int64] = [:]
    private var netLast: [String: Int64] = [:]
    private var netSpeed: [String: Double] = [:]
    private var tasks: [Task<Void, Never>] = []
    private var cancelled = false
    private var fatal: Error?
    private var lastError: Error?
    private var fd: Int32 = -1
    private var liveStreams = 0
    private var finishedOnce = false
    private var lastDownloaded: Int64?
    private var speed: Double = 0
    private let jobLimiter: RateLimiter
    private let settings = SettingsStore.shared.current
    // Primary URL first, then verified mirrors. Streams are spread over the live ones.
    private var sources: [URL]
    private var sourceFails: [Int]
    private var sourceDead: [Bool]
    private var sourceBytes: [Int64]
    private var netCount = 1
    private let proxy: ProxySpec?

    public init(url: URL, headers: [String: String], finalPath: String, total: Int64?, resumable: Bool,
                segments existing: [Segment]?, speedLimit: Int64?,
                mirrors: [URL] = [], proxy: String? = nil) {
        self.url = url
        self.proxy = proxy.flatMap { ProxySpec.parse($0) }
        let resumableAndSized = resumable && total != nil
        sources = [url] + (resumableAndSized ? mirrors.filter { $0 != url } : [])
        sourceFails = Array(repeating: 0, count: sources.count)
        sourceDead = Array(repeating: false, count: sources.count)
        sourceBytes = Array(repeating: 0, count: sources.count)
        self.headers = headers
        self.finalPath = finalPath
        self.total = total
        self.resumable = resumable && total != nil
        self.jobLimiter = RateLimiter(bytesPerSecond: speedLimit ?? 0)
        if self.resumable, let existing, !existing.isEmpty, FileManager.default.fileExists(atPath: finalPath + ".masterdl") {
            segments = existing
        } else if let total, total > 0 {
            segments = [Segment(start: 0, end: total - 1)]
        } else {
            segments = [Segment(start: 0, end: Int64.max - 1)]
        }
        owners = Array(repeating: [], count: segments.count)
        hedges = Array(repeating: 0, count: segments.count)
    }

    /// Bytes received per source URL (primary first), for display and tests.
    public func bytesBySource() -> [(url: URL, bytes: Int64, dead: Bool)] {
        lock.lock(); defer { lock.unlock() }
        return sources.indices.map { (sources[$0], sourceBytes[$0], sourceDead[$0]) }
    }

    public func setSpeedLimit(_ bps: Int64) { jobLimiter.setRate(bps) }

    // MARK: lifecycle

    public func start() {
        do {
            try openFile()
        } catch {
            onFinish?(.failure(error))
            return
        }
        var nets: [NWInterface?] = NetworkMonitor.shared.activeInterfaces()
        if nets.isEmpty || proxy != nil { nets = [nil] }   // a proxied download uses one path
        netCount = nets.count
        // Streams per network. Servers usually limit connections per IP address, and every
        // network has its own address, so the limit is remembered per host *and* network.
        var plan: [NWInterface?] = []
        if resumable {
            var perNet: [Int] = nets.map { iface in
                var n = max(1, settings.streamsPerNetwork)
                if let lim = HostMemory.limit(hostKey(iface?.name ?? "default")) { n = min(n, lim) }
                return n
            }
            var budget = max(1, settings.maxStreamsPerDownload)
            // No point in more streams than 1 MB ranges.
            if let total { budget = min(budget, Int(total / max(settings.minSplitSize, 1)) + 1) }
            // Round-robin so every network starts working at once.
            while plan.count < budget && perNet.contains(where: { $0 > 0 }) {
                for (k, iface) in nets.enumerated() where perNet[k] > 0 && plan.count < budget {
                    plan.append(iface)
                    perNet[k] -= 1
                }
            }
        } else {
            plan = [nets.first ?? nil]
        }
        lock.lock()
        liveStreams = plan.count
        lock.unlock()
        for (k, iface) in plan.enumerated() {
            let delay = UInt64(k / max(nets.count, 1)) * 120_000_000
            let task = Task.detached { [weak self] in
                if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                await self?.runStream(id: k, iface: iface)
            }
            tasks.append(task)
        }
        tasks.append(Task.detached { [weak self] in
            while let self, !self.isStopped {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.sample()
            }
        })
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled || finishedOnce || fatal != nil
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled || fatal != nil
    }

    private func openFile() throws {
        let dir = (finalPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fresh = !FileManager.default.fileExists(atPath: partPath)
        fd = Darwin.open(partPath, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Can't create \(partPath)"]) }
        if let total, total > 0 {
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: dir),
               let free = attrs[.systemFreeSize] as? Int64 {
                let need = total - segments.reduce(0) { $0 + ($1.pos - $1.start) }
                if need > free {
                    throw NSError(domain: "Master Downloader", code: 28, userInfo: [NSLocalizedDescriptionKey:
                        "Not enough disk space: needs \(Format.bytes(need)), \(Format.bytes(free)) free"])
                }
            }
            if fresh || !resumable { ftruncate(fd, off_t(resumable ? total : 0)) }
        } else {
            ftruncate(fd, 0)
        }
    }

    private func write(_ data: Data, at offset: Int64) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var written = 0
            while written < raw.count {
                let n = pwrite(fd, raw.baseAddress!.advanced(by: written), raw.count - written, off_t(offset + Int64(written)))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Disk write failed (\(String(cString: strerror(errno))))"])
                }
                written += n
            }
        }
    }

    // MARK: scheduling

    private func acquire(_ id: Int) -> Work? {
        lock.lock(); defer { lock.unlock() }
        if cancelled || fatal != nil { return nil }
        // 1. A range nobody is on.
        for i in segments.indices where !segments[i].done && owners[i].isEmpty {
            owners[i] = [id]
            return Work(index: i, pos: segments[i].pos, end: segments[i].end)
        }
        guard resumable else { return nil }
        // 2. Split the range that will take the longest.
        let minSplit = max(settings.minSplitSize, 256 * 1024)
        var best: Int?
        var bestTime = 0.0
        for i in segments.indices where !segments[i].done && !owners[i].isEmpty && segments[i].remaining >= 2 * minSplit {
            let sp = max(owners[i].compactMap { streams[$0]?.speed }.max() ?? 0, 16 * 1024)
            let t = Double(segments[i].remaining) / sp
            if t > bestTime { bestTime = t; best = i }
        }
        if let i = best {
            let seg = segments[i]
            var mid = seg.pos + seg.remaining / 2
            mid -= mid % (64 * 1024)
            if mid > seg.pos && mid <= seg.end {
                segments[i].end = mid - 1
                segments.append(Segment(start: mid, end: seg.end))
                owners.append([id])
                hedges.append(0)
                return Work(index: segments.count - 1, pos: mid, end: seg.end)
            }
        }
        // 3. Tail: race a slow range, preferably on a different network.
        guard settings.hedging else { return nil }
        let myNet = streams[id]?.network
        var target: Int?
        var worst = 0.0
        for i in segments.indices where !segments[i].done && owners[i].count == 1 && hedges[i] < 1 {
            guard let owner = streams[owners[i][0]] else { continue }
            let sp = max(owner.speed, 1)
            let t = Double(segments[i].remaining) / sp
            let mySpeed = streams[id]?.speed ?? 0
            // Only when it is worth it: the owner needs > 3 s more, and we could plausibly beat it.
            guard t > 3, mySpeed == 0 || Double(segments[i].remaining) / mySpeed < t * 0.7 else { continue }
            let bonus = owner.network != myNet ? 2.0 : 1.0
            if t * bonus > worst { worst = t * bonus; target = i }
        }
        if let i = target {
            owners[i].append(id)
            hedges[i] += 1
            return Work(index: i, pos: segments[i].pos, end: segments[i].end)
        }
        return nil
    }

    /// Current inclusive end for a stream on segment i, or nil if it should stop.
    private func limit(_ i: Int, _ id: Int) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, fatal == nil, owners[i].contains(id), !segments[i].done else { return nil }
        return segments[i].end
    }

    private func advance(_ i: Int, _ id: Int, to cursor: Int64, bytes: Int, network: String, source: Int) {
        NetworkStats.shared.record(network: network, bytes: bytes)
        lock.lock()
        sourceBytes[source] += Int64(bytes)
        sourceFails[source] = 0
        if cursor > segments[i].pos { segments[i].pos = cursor }
        if segments[i].done { owners[i] = [] }
        streams[id]?.bytes += Int64(bytes)
        netBytes[network, default: 0] += Int64(bytes)
        lock.unlock()
    }

    /// The source this stream pulls from: streams of one network are spread over every live source.
    private func pickSource(_ id: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let alive = sources.indices.filter { !sourceDead[$0] }
        guard !alive.isEmpty else { return 0 }
        return alive[(id / max(netCount, 1)) % alive.count]
    }

    /// A failed request on a source; a source that keeps failing (or is gone) is dropped while others remain.
    private func sourceFailed(_ s: Int, hard: Bool) {
        lock.lock(); defer { lock.unlock() }
        sourceFails[s] += 1
        let othersAlive = sources.indices.contains { $0 != s && !sourceDead[$0] }
        if othersAlive && (hard || sourceFails[s] >= 3) { sourceDead[s] = true }
    }

    private func otherNetworkUncapped(than net: String) -> Bool {
        lock.lock()
        let nets = Set(streams.values.filter { $0.alive && $0.network != net }.map { $0.network })
        lock.unlock()
        return nets.contains { !DataCap.shared.capReached($0) }
    }

    private func release(_ i: Int, _ id: Int) {
        lock.lock()
        owners[i].removeAll { $0 == id }
        lock.unlock()
    }

    private func resetSingle() {
        lock.lock()
        if !resumable, !segments.isEmpty { segments[0].pos = 0 }
        lock.unlock()
        ftruncate(fd, 0)
    }

    private func streamExited(_ id: Int) {
        lock.lock()
        streams[id]?.alive = false
        liveStreams -= 1
        let last = liveStreams <= 0
        let allDone = segments.allSatisfy { $0.done }
        let wasCancelled = cancelled
        let err = fatal ?? lastError
        lock.unlock()
        guard last else {
            // Someone else may still pick up released ranges; if every live stream is idle and work remains, they will retry.
            return
        }
        if wasCancelled { closeFile(); finishOnce(.failure(HTTPError.cancelled)); return }
        if allDone {
            do {
                try finalize()
                sample()
                finishOnce(.success(()))
            } catch {
                finishOnce(.failure(error))
            }
        } else {
            closeFile()
            sample()
            finishOnce(.failure(err ?? HTTPError.closed))
        }
    }

    private func finishOnce(_ r: Result<Void, Error>) {
        lock.lock()
        if finishedOnce { lock.unlock(); return }
        finishedOnce = true
        lock.unlock()
        tasks.forEach { $0.cancel() }
        onFinish?(r)
    }

    private func closeFile() {
        if fd >= 0 { fsync(fd); Darwin.close(fd); fd = -1 }
    }

    private func finalize() throws {
        lock.lock()
        if total == nil || total == Int64.max { total = segments.first.map { $0.pos } }
        let size = total ?? 0
        lock.unlock()
        if fd >= 0 { ftruncate(fd, off_t(size)) }
        closeFile()
        let fm = FileManager.default
        if fm.fileExists(atPath: finalPath) { try fm.removeItem(atPath: finalPath) }
        try fm.moveItem(atPath: partPath, toPath: finalPath)
    }

    // MARK: stream loop

    private func runStream(id: Int, iface: NWInterface?) async {
        let net = iface?.name ?? "default"
        lock.lock()
        streams[id] = StreamInfo(network: net)
        lock.unlock()
        let netLimiter = Limiters.network(net)
        var conn: HTTPConnection?
        var target = url
        var curSource = 0
        var failures = 0
        defer {
            conn?.close()
            streamExited(id)
        }
        while !isCancelled {
            // This network used up its monthly data cap: stop taking ranges here if another network can carry on.
            if iface != nil, DataCap.shared.capReached(net), otherNetworkUncapped(than: net) { break }
            guard let work = acquire(id) else {
                // Nothing to take right now. If other streams are still busy, wait a little: a failed
                // stream may release its range, or a range may become worth splitting/hedging.
                lock.lock()
                let busy = owners.contains { !$0.isEmpty }
                let remaining = segments.contains { !$0.done }
                lock.unlock()
                if busy && remaining {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                if remaining && !busy && failures < settings.retryLimit {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                break
            }
            let src = pickSource(id)
            if src != curSource {
                conn?.close(); conn = nil
                curSource = src
                target = sources[src]
            }
            do {
                if conn == nil || !(conn!.reusable) {
                    conn?.close()
                    guard let c = HTTPConnection(url: target, interface: iface, proxy: proxy) else { throw HTTPError.badURL }
                    try await c.connect()
                    conn = c
                }
                var hdr = headers
                if hdr["User-Agent"] == nil { hdr["User-Agent"] = settings.userAgent }
                if resumable { hdr["Range"] = "bytes=\(work.pos)-\(work.end)" }
                var head = try await conn!.request(target: target, headers: hdr)
                var hops = 0
                while [301, 302, 303, 307, 308].contains(head.status), let loc = head["location"],
                      let next = URL(string: loc, relativeTo: target)?.absoluteURL, hops < 6 {
                    hops += 1
                    conn?.close()
                    target = next
                    guard let c = HTTPConnection(url: target, interface: iface, proxy: proxy) else { throw HTTPError.badURL }
                    try await c.connect()
                    conn = c
                    head = try await c.request(target: target, headers: hdr)
                }
                if head.status == 429 || head.status == 503 {
                    // The server's connection limit for this network's address: remember it, and
                    // retire this stream if others on the same network are already being served.
                    let serving = servingCount(on: net, excluding: id)
                    if serving > 0 {
                        HostMemory.lower(hostKey(net, target.host), to: serving)
                        conn?.close(); conn = nil
                        release(work.index, id)
                        break
                    }
                    throw HTTPError.status(head.status)
                }
                if resumable {
                    guard head.status == 206, let cr = head.contentRange, cr.start == work.pos else {
                        if head.status == 200 { throw HTTPError.notResumable }
                        throw HTTPError.status(head.status)
                    }
                } else {
                    guard (200..<300).contains(head.status) else { throw HTTPError.status(head.status) }
                    if work.pos != 0 { resetSingle() }
                }
                var cursor = resumable ? work.pos : 0
                let complete = try await conn!.readBody(head) { [self] data in
                    guard let lim = self.limit(work.index, id) else { return false }
                    if cursor > lim { return false }
                    var chunk = data
                    let room = lim - cursor + 1
                    if Int64(chunk.count) > room { chunk = chunk.prefix(Int(room)) }
                    await Limiters.global.take(chunk.count)
                    await netLimiter.take(chunk.count)
                    await self.jobLimiter.take(chunk.count)
                    try self.write(chunk, at: cursor)
                    cursor += Int64(chunk.count)
                    self.advance(work.index, id, to: cursor, bytes: chunk.count, network: net, source: src)
                    return cursor <= lim
                }
                if !resumable && complete {
                    lock.lock()
                    segments[work.index].end = cursor - 1
                    segments[work.index].pos = cursor
                    lock.unlock()
                }
                if !complete { conn?.close(); conn = nil }
                release(work.index, id)
                failures = 0
            } catch {
                conn?.close()
                conn = nil
                release(work.index, id)
                if isCancelled { break }
                failures += 1
                var gone = false
                if case HTTPError.status(let code) = error, [401, 403, 404, 410].contains(code) { gone = true }
                if case HTTPError.notResumable = error { gone = true }
                sourceFailed(src, hard: gone)
                lock.lock()
                lastError = error
                if case HTTPError.status(let code) = error, [401, 403, 404, 410].contains(code), liveSourceCount_locked <= 1 {
                    // Gone or forbidden everywhere is fatal; on one network only, the others carry on.
                    let othersAlive = streams.values.filter { $0.alive && $0.network != net }.count
                    if othersAlive == 0 && failures >= 3 { fatal = error }
                }
                if case HTTPError.notResumable = error, liveSourceCount_locked <= 1 { fatal = error }
                lock.unlock()
                if failures >= settings.retryLimit { break }
                let backoff = min(pow(2.0, Double(failures)) * 0.4, 10)
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            }
        }
    }

    private var liveSourceCount_locked: Int { sourceDead.filter { !$0 }.count }

    private func hostKey(_ network: String, _ host: String? = nil) -> String { "\(host ?? url.host ?? "?")|\(network)" }

    /// Streams on this network that currently hold a range (i.e. the server is serving them).
    private func servingCount(on network: String, excluding id: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        return streams.filter { k, v in
            k != id && v.alive && v.network == network && owners.contains { $0.contains(k) } && v.bytes > 0
        }.count
    }

    private func sample() {
        lock.lock()
        let dt = 0.5
        var nets: [String: NetworkShare] = [:]
        for (k, v) in netBytes {
            let inst = Double(v - (netLast[k] ?? 0)) / dt
            netLast[k] = v
            let sm = (netSpeed[k] ?? inst) * 0.6 + inst * 0.4
            netSpeed[k] = sm
            nets[k] = NetworkShare(bytes: v, speed: sm, streams: 0)
        }
        for id in streams.keys {
            guard var s = streams[id] else { continue }
            let inst = Double(s.bytes - s.lastBytes) / dt
            s.lastBytes = s.bytes
            s.speed = s.speed * 0.6 + inst * 0.4
            streams[id] = s
            if s.alive, owners.contains(where: { $0.contains(id) }) { nets[s.network, default: NetworkShare()].streams += 1 }
        }
        let downloaded = segments.reduce(Int64(0)) { $0 + ($1.pos - $1.start) }
        // The first sample only sets the mark: bytes from before a pause are not speed.
        let inst = Double(downloaded - (lastDownloaded ?? downloaded)) / dt
        lastDownloaded = downloaded
        speed = speed == 0 ? inst : speed * 0.7 + inst * 0.3
        let totalNow = total == Int64.max ? nil : total
        let eta = (totalNow != nil && speed > 1) ? Double(totalNow! - downloaded) / speed : nil
        let active = owners.reduce(0) { $0 + $1.count }
        let snap = FileProgress(downloaded: downloaded, total: totalNow, speed: max(0, speed), eta: eta,
                                segments: segments, networks: nets, connections: active)
        lock.unlock()
        onProgress?(snap)
    }
}
