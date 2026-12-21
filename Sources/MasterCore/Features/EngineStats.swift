import Foundation

/// Bytes per second for each network over the last 120 seconds, summed across all downloads.
public final class NetworkStats: @unchecked Sendable {
    public static let shared = NetworkStats()
    public static let window = 120

    private struct Ring { var buckets = [Int64](repeating: 0, count: NetworkStats.window); var lastSecond = 0 }
    private let lock = NSLock()
    private var rings: [String: Ring] = [:]

    public init() {}

    /// Called from the downloader's byte accounting. Also feeds the monthly data counter.
    public func record(network: String, bytes: Int, at date: Date = Date()) {
        guard bytes > 0 else { return }
        let sec = Int(date.timeIntervalSince1970)
        lock.lock()
        var r = rings[network] ?? Ring(lastSecond: sec)
        Self.advance(&r, to: sec)
        r.buckets[sec % Self.window] += Int64(bytes)
        rings[network] = r
        lock.unlock()
        if network != "default" { DataCap.shared.add(network: network, bytes: Int64(bytes), at: date) }
    }

    private static func advance(_ r: inout Ring, to sec: Int) {
        guard sec > r.lastSecond else { return }
        let gap = min(sec - r.lastSecond, window)
        for k in 1...gap { r.buckets[(r.lastSecond + k) % window] = 0 }
        r.lastSecond = sec
    }

    public var networks: [String] {
        lock.lock(); defer { lock.unlock() }
        return rings.keys.sorted()
    }

    /// 120 values, oldest first, ending with the last completed second.
    public func series(_ network: String, at date: Date = Date()) -> [Double] {
        let sec = Int(date.timeIntervalSince1970)
        lock.lock(); defer { lock.unlock() }
        guard var r = rings[network] else { return [Double](repeating: 0, count: Self.window) }
        Self.advance(&r, to: sec)
        return (0..<Self.window).map { i in
            let s = sec - Self.window + i          // sec-120 ... sec-1
            return Double(r.buckets[((s % Self.window) + Self.window) % Self.window])
        }
    }

    /// Bytes per second, averaged over the last two completed seconds.
    public func currentSpeed(_ network: String, at date: Date = Date()) -> Double {
        let s = series(network, at: date)
        return (s[Self.window - 1] + s[Self.window - 2]) / 2
    }
}

/// Bytes per network in the current billing period, persisted as JSON. A cap stops new streams on that network.
public final class DataCap: @unchecked Sendable {
    public static let shared = DataCap(file: Paths.appSupport.appendingPathComponent("netusage.json"))

    struct Store: Codable {
        var period: String = ""
        var bytes: [String: Int64] = [:]
        /// Today's bytes per network (shown in the sidebar). Optional so older files still load.
        var day: String?
        var today: [String: Int64]?
    }

    private let file: URL
    private let lock = NSLock()
    private var store: Store
    private var dirty = false
    /// Overridable for tests; nil = read the settings.
    var resetDayOverride: Int?
    var capOverrideGB: [String: Double]?

    init(file: URL) {
        self.file = file
        store = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
    }

    /// The first day of the period `date` falls in, e.g. "2026-11-05" for reset day 5.
    public static func periodKey(_ date: Date, resetDay: Int, calendar: Calendar = .current) -> String {
        let day = min(max(resetDay, 1), 28)
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        var y = c.year ?? 1970, m = c.month ?? 1
        if (c.day ?? 1) < day { m -= 1; if m == 0 { m = 12; y -= 1 } }
        return String(format: "%04d-%02d-%02d", y, m, day)
    }

    private var resetDay: Int { resetDayOverride ?? SettingsStore.shared.current.networkCapResetDay }

    private func rollIfNeeded(_ date: Date) {
        let key = Self.periodKey(date, resetDay: resetDay)
        if store.period != key { store.period = key; store.bytes = [:]; dirty = true }
        let d = Self.dayKey(date)
        if store.day != d { store.day = d; store.today = [:]; dirty = true }
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Bytes per network downloaded today (local time).
    public func todayUsage(at date: Date = Date()) -> [String: Int64] {
        lock.lock(); defer { lock.unlock() }
        rollIfNeeded(date)
        return store.today ?? [:]
    }

    public func add(network: String, bytes: Int64, at date: Date = Date()) {
        lock.lock()
        rollIfNeeded(date)
        store.bytes[network, default: 0] += bytes
        store.today = (store.today ?? [:]).merging([network: bytes], uniquingKeysWith: +)
        dirty = true
        lock.unlock()
    }

    public func usage(_ network: String, at date: Date = Date()) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        rollIfNeeded(date)
        return store.bytes[network] ?? 0
    }

    public func allUsage(at date: Date = Date()) -> [String: Int64] {
        lock.lock(); defer { lock.unlock() }
        rollIfNeeded(date)
        return store.bytes
    }

    public func capBytes(_ network: String) -> Int64? {
        let gb = (capOverrideGB ?? SettingsStore.shared.current.networkDataCapGB)[network] ?? 0
        return gb > 0 ? Int64(gb * 1_000_000_000) : nil
    }

    public func capReached(_ network: String, at date: Date = Date()) -> Bool {
        guard let cap = capBytes(network) else { return false }
        return usage(network, at: date) >= cap
    }

    /// Writes the counters if they changed (called every few seconds).
    public func flush() {
        lock.lock()
        guard dirty else { lock.unlock(); return }
        let snapshot = store
        dirty = false
        lock.unlock()
        if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: file, options: .atomic) }
    }
}
