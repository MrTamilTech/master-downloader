import Combine
import Foundation

public struct StatRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var date: Date
    public var bytes: Int64
    public var kind: String
    public var site: String
    /// Interface name → bytes.
    public var networks: [String: Int64]
    /// Seconds from start to finish.
    public var seconds: Double
    public init(id: String, date: Date, bytes: Int64, kind: String, site: String, networks: [String: Int64] = [:], seconds: Double = 0) {
        self.id = id; self.date = date; self.bytes = bytes; self.kind = kind; self.site = site; self.networks = networks; self.seconds = seconds
    }
}

public struct DayKindBytes: Hashable, Sendable {
    public var day: Date
    public var kind: String
    public var bytes: Int64
}

public struct StatTotals: Sendable, Equatable {
    public var allBytes: Int64 = 0
    public var allCount = 0
    public var monthBytes: Int64 = 0
    public var monthCount = 0
    /// Bytes per second over the time spent downloading.
    public var averageSpeed: Double = 0
}

/// Pure aggregation, so it is testable.
public enum StatsMath {
    /// One entry per (day, kind) with bytes, for the last `days` days including today.
    public static func perDay(_ r: [StatRecord], days: Int = 30, now: Date = Date(), calendar: Calendar = .current) -> [DayKindBytes] {
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }
        var acc: [String: Int64] = [:]
        var keys: [(Date, String)] = []
        for x in r {
            let d = calendar.startOfDay(for: x.date)
            guard d >= first, d <= today else { continue }
            let k = "\(d.timeIntervalSince1970)|\(x.kind)"
            if acc[k] == nil { keys.append((d, x.kind)) }
            acc[k, default: 0] += x.bytes
        }
        return keys.map { DayKindBytes(day: $0.0, kind: $0.1, bytes: acc["\($0.0.timeIntervalSince1970)|\($0.1)"] ?? 0) }
            .sorted { ($0.day, $0.kind) < ($1.day, $1.kind) }
    }

    public static func perNetwork(_ r: [StatRecord]) -> [(name: String, bytes: Int64)] {
        var acc: [String: Int64] = [:]
        for x in r { for (n, b) in x.networks { acc[n, default: 0] += b } }
        return acc.map { (name: $0.key, bytes: $0.value) }.sorted { $0.bytes > $1.bytes }
    }

    public static func topSites(_ r: [StatRecord], limit: Int = 10) -> [(site: String, bytes: Int64)] {
        var acc: [String: Int64] = [:]
        for x in r where !x.site.isEmpty { acc[x.site, default: 0] += x.bytes }
        return Array(acc.map { (site: $0.key, bytes: $0.value) }.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }

    public static func totals(_ r: [StatRecord], now: Date = Date(), calendar: Calendar = .current) -> StatTotals {
        var t = StatTotals()
        let month = calendar.dateComponents([.year, .month], from: now)
        var timedBytes: Int64 = 0
        var secs = 0.0
        for x in r {
            t.allBytes += x.bytes; t.allCount += 1
            if calendar.dateComponents([.year, .month], from: x.date) == month { t.monthBytes += x.bytes; t.monthCount += 1 }
            if x.seconds > 0 { timedBytes += x.bytes; secs += x.seconds }
        }
        t.averageSpeed = secs > 0 ? Double(timedBytes) / secs : 0
        return t
    }

    public static func record(for job: Job) -> StatRecord {
        let end = job.completedAt ?? Date()
        var nets: [String: Int64] = [:]
        for (k, v) in job.networks ?? [:] where v.bytes > 0 { nets[k] = v.bytes }
        let bytes = job.downloadedBytes > 0 ? job.downloadedBytes : (job.totalBytes ?? 0)
        return StatRecord(id: job.id, date: end, bytes: bytes, kind: job.kind.rawValue, site: job.site ?? Links.host(job.url) ?? "",
                          networks: nets, seconds: max(0, end.timeIntervalSince(job.createdAt)))
    }
}

@MainActor
public final class StatsStore: ObservableObject {
    public static let shared = StatsStore()
    @Published public private(set) var records: [StatRecord] = []
    private var loaded = false
    public static var file: URL { Paths.appSupport.appendingPathComponent("stats.json") }

    public func load() {
        guard !loaded else { return }
        loaded = true
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: Self.file), let r = try? dec.decode([StatRecord].self, from: d) { records = r }
    }

    @discardableResult
    public func record(_ job: Job) -> Int {
        load()
        if !records.contains(where: { $0.id == job.id }) {
            let r = StatsMath.record(for: job)
            if r.bytes > 0 { records.append(r); save() }
        }
        return records.count
    }

    public func clear() { records = []; save() }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(records) { try? d.write(to: Self.file, options: .atomic) }
    }
}
