import Foundation

/// Speed history and peaks for the details panel. Called once a second for every downloading job.
public enum JobStats {
    /// Most points kept per download; older points are thinned 2:1 when it fills up.
    public static let maxSamples = 240

    public static func sample(_ j: inout Job, dt: Double, names: [String: (name: String, type: String)]) {
        guard j.status == .downloading, dt > 0, dt < 10 else { return }
        let elapsed = (j.activeSeconds ?? 0) + dt
        j.activeSeconds = elapsed
        j.peakSpeed = max(j.peakSpeed ?? 0, j.speed)
        var nets: [String: Double] = [:]
        if var shares = j.networks {
            for (k, v) in shares {
                nets[k] = v.speed
                shares[k]?.peak = max(v.peak ?? 0, v.speed)
                if let n = names[k] {
                    j.networkNames = (j.networkNames ?? [:]).merging([k: n.name]) { $1 }
                    j.networkTypes = (j.networkTypes ?? [:]).merging([k: n.type]) { $1 }
                }
            }
            j.networks = shares
        }
        let step = j.historyStep ?? 1
        var hist = j.speedHistory ?? []
        if let last = hist.last, elapsed - last.t < step { return }
        hist.append(SpeedSample(t: elapsed, total: j.speed, nets: nets.isEmpty ? nil : nets))
        if hist.count > maxSamples {
            hist = stride(from: 0, to: hist.count, by: 2).map { hist[$0] }
            j.historyStep = step * 2
        }
        j.speedHistory = hist
    }

    /// New per-network numbers from the downloader, keeping the peaks already recorded.
    public static func merge(_ old: [String: NetworkShare]?, _ new: [String: NetworkShare]) -> [String: NetworkShare] {
        var out = new
        for (k, v) in old ?? [:] {
            if out[k] == nil { out[k] = NetworkShare(bytes: v.bytes, speed: 0, streams: 0, peak: v.peak) }
            else { let p = max(v.peak ?? 0, out[k]?.peak ?? 0); out[k]?.peak = p }
        }
        return out
    }
}

/// Torrent bytes per network, worked out from which local address each peer is connected on.
public final class TorrentNetTracker: @unchecked Sendable {
    public static let shared = TorrentNetTracker()
    private var last: [String: Date] = [:]
    /// Per job: piece-map bucket → bytes credited per network, and the bucket fill seen last time.
    private var bucketNets: [String: [[String: Double]]] = [:]
    private var lastMap: [String: [Int]] = [:]
    public static let buckets = 96

    /// Speed and peer count per network for this torrent right now; also feeds the network counters.
    public func update(jobID: String, peers: [TorrentPeer], networks: [NetworkInterfaceInfo], old: [String: NetworkShare]?) -> [String: NetworkShare] {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(last[jobID] ?? now), 0), 5)
        last[jobID] = now
        var byAddr: [String: String] = [:]
        for n in networks { for a in n.addresses { byAddr[a] = n.name } }
        var out: [String: NetworkShare] = [:]
        for (k, v) in old ?? [:] { out[k] = NetworkShare(bytes: v.bytes, speed: 0, streams: 0, peak: v.peak) }
        for p in peers {
            let net = byAddr[p.local_ip] ?? (networks.count == 1 ? networks[0].name : "other")
            out[net, default: NetworkShare()].speed += p.down_rate
            if p.down_rate > 0 || !p.seed { out[net, default: NetworkShare()].streams += 1 }
        }
        for (k, v) in out where v.speed > 0 {
            let b = Int64(v.speed * dt)
            out[k]?.bytes += b
            if k != "other" { NetworkStats.shared.record(network: k, bytes: Int(b), at: now) }
        }
        return out
    }

    /// Credits newly filled piece-map buckets to the networks bringing data in right now (an estimate).
    public func creditPieces(jobID: String, states: TorrentPieceStates, speeds: [String: Double]) {
        let n = states.map.count
        guard n > 0 else { return }
        var credit = bucketNets[jobID] ?? []
        if credit.count != n { credit = Array(repeating: [:], count: n) }
        let prev = lastMap[jobID]
        let total = speeds.values.reduce(0, +)
        if let prev, prev.count == n, total > 0 {
            for i in 0..<n where states.map[i] > prev[i] {
                let gained = Double(states.map[i] - prev[i])
                for (k, s) in speeds where s > 0 { credit[i][k, default: 0] += gained * s / total }
            }
        }
        bucketNets[jobID] = credit
        lastMap[jobID] = states.map
    }

    /// For each bucket, the network that filled most of it (nil = not seen arriving).
    public func pieceNetworks(_ jobID: String) -> [String?] {
        (bucketNets[jobID] ?? []).map { $0.max { $0.value < $1.value }?.key }
    }

    public func forget(_ jobID: String) {
        last[jobID] = nil; bucketNets[jobID] = nil; lastMap[jobID] = nil
    }
}
