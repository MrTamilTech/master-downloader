import Foundation

/// Decodes saved JSON over a value's defaults, so new settings keys never break old files.
public enum JSONMerge {
    /// Saved values win; nested dictionaries merge key by key so new nested fields keep their defaults.
    static func merge(_ base: [String: Any], _ saved: [String: Any]) -> [String: Any] {
        base.merging(saved) { old, new in
            if let o = old as? [String: Any], let n = new as? [String: Any] { return merge(o, n) }
            return new
        }
    }

    public static func decode<T: Codable>(_ type: T.Type, from data: Data, defaults: T) -> T? {
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any],
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return try? JSONDecoder().decode(T.self, from: data)
        }
        let merged = merge(base, saved)
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(T.self, from: mergedData)
    }
}

public enum Format {
    /// A speed limit. The choices are round in units of 1024, so they are named that way ("5 MB/s", not "5.2").
    public static func limit(_ n: Int64) -> String {
        n >= 1 << 20 ? "\((Double(n) / Double(1 << 20)).formatted(.number.precision(.fractionLength(0...1)))) MB/s" : "\(n >> 10) KB/s"
    }

    public static func bytes(_ b: Int64?) -> String {
        guard let b else { return "—" }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    public static func speed(_ bps: Double) -> String {
        guard bps > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .file) + "/s"
    }

    public static func duration(_ s: Double?) -> String {
        guard let s, s.isFinite, s >= 0 else { return "—" }
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// 83.5 → "01:23.5" style used in the clip editor.
    public static func timecode(_ s: Double) -> String {
        let t = max(0, s)
        let h = Int(t) / 3600, m = (Int(t) % 3600) / 60
        let sec = t - Double(h * 3600 + m * 60)
        return h > 0 ? String(format: "%d:%02d:%04.1f", h, m, sec) : String(format: "%02d:%04.1f", m, sec)
    }

    /// "1:20", or "1:20.5" when the time is not a whole second.
    public static func short(_ s: Double) -> String {
        let tenths = Int((max(0, s) * 10).rounded()), t = tenths / 10
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        let base = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        return tenths % 10 == 0 ? base : base + ".\(tenths % 10)"
    }

    public static func eta(_ s: Double?) -> String {
        guard let s, s.isFinite, s > 0 else { return "" }
        if s < 60 { return "\(Int(s))s left" }
        if s < 3600 { return "\(Int(s / 60))m \(Int(s) % 60)s left" }
        return "\(Int(s / 3600))h \(Int(s / 60) % 60)m left"
    }
}

public enum FileNames {
    public static func sanitize(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = s.components(separatedBy: CharacterSet.controlCharacters).joined()
        s = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if s.isEmpty { s = "download" }
        if s.utf8.count > 240 { s = String(s.prefix(200)) }
        return s
    }

    /// folder + name, or nil when the standardized result would land outside `folder`.
    public static func contained(folder: String, name: String) -> String? {
        // Build on the standardized base: macOS drops "/private" only for paths that exist, so standardizing both sides separately can disagree.
        let base = URL(fileURLWithPath: folder).standardizedFileURL.path
        let full = URL(fileURLWithPath: (base as NSString).appendingPathComponent(name)).standardizedFileURL.path
        guard full.hasPrefix(base.hasSuffix("/") ? base : base + "/"), full != base else { return nil }
        return (folder as NSString).appendingPathComponent(name)
    }

    /// "a.zip" → "a (2).zip" until free.
    public static func unique(in folder: String, name: String) -> String {
        let fm = FileManager.default
        var candidate = name
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: (folder as NSString).appendingPathComponent(candidate))
                || fm.fileExists(atPath: (folder as NSString).appendingPathComponent(candidate + ".masterdl")) {
            candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            n += 1
        }
        return candidate
    }

    /// Filename from Content-Disposition (RFC 6266, incl. filename*=UTF-8'').
    public static func fromContentDisposition(_ header: String?) -> String? {
        guard let h = header else { return nil }
        for part in h.components(separatedBy: ";") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.lowercased().hasPrefix("filename*=") {
                var v = String(p.dropFirst("filename*=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if let r = v.range(of: "''") { v = String(v[r.upperBound...]) }
                if let d = v.removingPercentEncoding, !d.isEmpty { return sanitize(d) }
            }
        }
        for part in h.components(separatedBy: ";") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.lowercased().hasPrefix("filename=") {
                let v = String(p.dropFirst("filename=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                if !v.isEmpty { return sanitize(v.removingPercentEncoding ?? v) }
            }
        }
        return nil
    }

    public static func fromURL(_ url: URL) -> String? {
        let last = url.lastPathComponent
        guard !last.isEmpty, last != "/" else { return nil }
        return sanitize(last.removingPercentEncoding ?? last)
    }
}

public enum Links {
    /// Pulls every http(s)/magnet link out of free text (clipboard, pasted lists).
    public static func extract(from text: String) -> [String] {
        var out: [String] = []
        let magnetPattern = try! NSRegularExpression(pattern: #"magnet:\?[^\s"'<>]+"#, options: [.caseInsensitive])
        let ns = text as NSString
        for m in magnetPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: m.range))
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let u = m.url, let scheme = u.scheme?.lowercased() else { continue }
                if scheme == "http" || scheme == "https" || scheme == "ftp" { out.append(u.absoluteString) }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Expands "file[001-120].zip" and "img[a-f].png" batch patterns.
    public static func expandPattern(_ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+)-(\d+)\]|\[([a-z])-([a-z])\]"#),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let whole = Range(m.range, in: s) else { return [s] }
        var values: [String] = []
        if let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s),
           let lo = Int(s[a]), let hi = Int(s[b]), hi >= lo, hi - lo < 10000 {
            let width = s[a].count
            values = (lo...hi).map { String(format: "%0\(width)d", $0) }
        } else if let a = Range(m.range(at: 3), in: s), let b = Range(m.range(at: 4), in: s),
                  let lo = s[a].unicodeScalars.first?.value, let hi = s[b].unicodeScalars.first?.value, hi >= lo {
            values = (lo...hi).compactMap { UnicodeScalar($0).map { String(Character($0)) } }
        }
        guard !values.isEmpty else { return [s] }
        return values.flatMap { expandPattern(s.replacingCharacters(in: whole, with: $0)) }
    }

    public static func isMagnet(_ s: String) -> Bool { s.lowercased().hasPrefix("magnet:?") }

    public static func host(_ s: String) -> String? {
        URL(string: s)?.host?.lowercased().replacingOccurrences(of: "www.", with: "")
    }

    /// Sites where the link is a page and the media must come from yt-dlp.
    public static let mediaHosts: [String] = [
        "youtube.com", "youtu.be", "music.youtube.com", "m.youtube.com", "youtube-nocookie.com",
        "instagram.com", "pinterest.com", "pin.it", "in.pinterest.com", "x.com", "twitter.com", "tiktok.com",
        "facebook.com", "fb.watch", "vimeo.com", "dailymotion.com", "reddit.com", "v.redd.it", "twitch.tv",
        "soundcloud.com", "bandcamp.com", "threads.net", "threads.com", "linkedin.com", "bilibili.com", "rumble.com",
        "streamable.com", "kick.com", "snapchat.com", "tumblr.com", "imgur.com", "9gag.com", "ted.com",
        "vk.com", "ok.ru", "mixcloud.com", "loom.com", "drive.google.com", "archive.org", "bsky.app",
        "hotstar.com", "jiocinema.com", "sharechat.com", "mxplayer.in", "zee5.com", "sonyliv.com",
    ]

    public static func looksLikeMediaPage(_ s: String) -> Bool {
        guard let h = host(s) else { return false }
        if mediaHosts.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return true }
        let lower = s.lowercased()
        return lower.contains(".m3u8") || lower.contains(".mpd")
    }

    static let fileExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "dmg", "pkg", "iso", "img", "exe", "msi", "apk", "ipa",
        "deb", "rpm", "pdf", "epub", "mp3", "flac", "wav", "m4a", "aac", "ogg", "mp4", "mkv", "mov", "avi", "webm", "m4v",
        "jpg", "jpeg", "png", "gif", "webp", "psd", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "bin", "torrent",
        "safetensors", "gguf", "ckpt", "pt", "onnx", "whl", "jar",
    ]

    public static func looksLikeFile(_ s: String) -> Bool {
        guard let u = URL(string: s) else { return false }
        return fileExtensions.contains(u.pathExtension.lowercased())
    }

    /// Worth offering when copied: a media page, a file link, a magnet, or a torrent.
    public static func isDownloadable(_ s: String) -> Bool {
        isMagnet(s) || looksLikeMediaPage(s) || looksLikeFile(s)
    }
}

/// Thread-safe box.
public final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    public init(_ v: T) { value = v }
    public func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    public func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    @discardableResult
    public func mutate<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}


/// Runs `work`, and throws HTTPError.timeout if it takes longer than `seconds`.
/// Returns at the deadline even when `work` ignores cancellation (it is cancelled and left to finish on its own).
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let done = Locked(false)
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
        let job = Task {
            let r: Result<T, Error>
            do { r = .success(try await work()) } catch { r = .failure(error) }
            if done.mutate({ d in defer { d = true }; return !d }) { c.resume(with: r) }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if done.mutate({ d in defer { d = true }; return !d }) { job.cancel(); c.resume(throwing: HTTPError.timeout) }
        }
    }
}
