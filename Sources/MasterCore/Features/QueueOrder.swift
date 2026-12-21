import Foundation

public enum QueueMove: String, Sendable { case up, down, next }

/// The order of the downloads that wait: priority first, then place. A place is the time it was added until someone moves it.
public enum QueueOrder {
    public static func place(_ j: Job) -> Double { j.queueOrder ?? j.createdAt.timeIntervalSince1970 }

    public static func before(_ a: Job, _ b: Job) -> Bool {
        (a.priority, -place(a), b.id) > (b.priority, -place(b), a.id)
    }

    public static func waiting(_ jobs: [Job]) -> [Job] { jobs.filter { $0.status == .queued }.sorted(by: before) }

    /// Which moves would change something.
    public static func moves(_ ids: Set<String>, in jobs: [Job]) -> Set<QueueMove> {
        let picked = waiting(jobs).map { ids.contains($0.id) }
        guard let first = picked.firstIndex(of: true), let last = picked.lastIndex(of: true) else { return [] }
        var out: Set<QueueMove> = []
        if let other = picked.firstIndex(of: false), other < last { out = [.up, .next] }
        if let other = picked.lastIndex(of: false), other > first { out.insert(.down) }
        return out
    }

    /// The waiting downloads in their new order, with new places. Several picked ones keep their order.
    /// One that passes a download of another priority takes that priority, or it would jump straight back.
    static func moved(_ jobs: [Job], _ ids: Set<String>, _ to: QueueMove) -> [Job] {
        var q = waiting(jobs)
        guard let start = q.map(place).min() else { return [] }
        func swap(_ i: Int, with other: Int) {
            q[i].priority = q[other].priority
            q.swapAt(i, other)
        }
        switch to {
        case .up:
            for i in q.indices.dropFirst() where ids.contains(q[i].id) && !ids.contains(q[i - 1].id) { swap(i, with: i - 1) }
        case .down:
            for i in q.indices.dropLast().reversed() where ids.contains(q[i].id) && !ids.contains(q[i + 1].id) { swap(i, with: i + 1) }
        case .next:
            let top = q[0].priority
            q = q.filter { ids.contains($0.id) }.map { var j = $0; j.priority = top; return j } + q.filter { !ids.contains($0.id) }
        }
        // Close together from the first one's place, so what is added later still comes after them.
        for i in q.indices { q[i].queueOrder = start + Double(i) * 0.001 }
        return q
    }
}

extension DownloadManager {
    public func moveInQueue(_ ids: Set<String>, _ to: QueueMove) {
        guard QueueOrder.moves(ids, in: jobs).contains(to) else { return }
        for j in QueueOrder.moved(jobs, ids, to) { modify(j.id) { $0.queueOrder = j.queueOrder; $0.priority = j.priority } }
    }
}
