import Foundation

/// Mirror and Metalink helpers used by DownloadManager.startFile().
public enum EngineMirrors {
    /// Probes every candidate; keeps only those that answer, can resume and report the same size as the primary.
    public static func usable(candidates: [String], primary: ProbeResult, headers: [String: String], proxy: String?) async -> [URL] {
        guard primary.resumable, let size = primary.size else { return [] }
        let urls = candidates.compactMap { URL(string: $0) }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        let results: [(Int, URL?)] = await withTaskGroup(of: (Int, URL?).self) { group in
            for (i, u) in urls.enumerated() {
                group.addTask {
                    guard let r = try? await Probe.run(u, headers: headers, proxy: proxy),
                          !r.isHTML, r.resumable, r.size == size else { return (i, nil) }
                    return (i, r.finalURL)
                }
            }
            var out: [(Int, URL?)] = []
            for await r in group { out.append(r) }
            return out
        }
        var seen: Set<String> = [primary.finalURL.absoluteString]
        return results.sorted { $0.0 < $1.0 }.compactMap { $0.1 }.filter { seen.insert($0.absoluteString).inserted }
    }

    /// Does this probe say the link is a Metalink document?
    public static func isMetalink(_ p: ProbeResult) -> Bool {
        (p.mimeType ?? "").contains("metalink") || Metalink.looksLikeMetalink(p.finalURL)
    }
}
