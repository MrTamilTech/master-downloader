import Foundation

/// Is the file on the server still the one we have a part of?
public enum SameFile {
    /// A Last-Modified date says something only when the server did not make it up for this answer:
    /// pages built on the fly send "now", which would look like a new file every time.
    static func realDate(_ lastModified: String?, answered: String?) -> String? {
        guard let lastModified, let changed = parse(lastModified) else { return nil }
        if let now = answered.flatMap(parse) ?? Optional(Date()), changed > now.addingTimeInterval(-60) { return nil }
        return lastModified
    }

    private static func parse(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: s.trimmingCharacters(in: .whitespaces))
    }

    /// Size first, then the tag, and the date only when there is no tag to compare. What is not known does not count.
    static func changed(size: (old: Int64?, new: Int64?), tag: (old: String?, new: String?), date: (old: String?, new: String?)) -> Bool {
        if let a = size.old, let b = size.new, a != b { return true }
        if let a = tag.old, let b = tag.new { return a != b }
        if let a = date.old, let b = date.new { return a != b }
        return false
    }

    /// "12 MB instead of 341 MB", with exact numbers when the rounded ones look the same.
    static func sizes(_ new: Int64, _ old: Int64) -> String {
        let (a, b) = (Format.bytes(new), Format.bytes(old))
        return a == b ? "\(new) bytes instead of \(old)" : "\(a) instead of \(b)"
    }

    /// Up to three short pieces of what is already on disk: the start, the middle of the longest part, the start of the last part.
    static func samples(_ segments: [Segment], length: Int64 = 64 << 10) -> [ClosedRange<Int64>] {
        let have = segments.filter { $0.pos > $0.start }.sorted { $0.start < $1.start }
        guard let first = have.first, let last = have.last, let long = have.max(by: { $0.pos - $0.start < $1.pos - $1.start }) else { return [] }
        var out: [ClosedRange<Int64>] = []
        for (from, end) in [(first.start, first.pos), (long.start + (long.pos - long.start) / 2, long.pos), (last.start, last.pos)] {
            let r = from...min(from + length, end) - 1
            if !out.contains(where: { $0.overlaps(r) }) { out.append(r) }
        }
        return out
    }
}

extension DownloadManager {
    /// A download that can be given another link: a file that is not running and not finished.
    nonisolated public static func canRefreshLink(_ j: Job) -> Bool {
        j.kind == .file && [.failed, .paused, .queued, .scheduled].contains(j.status)
    }

    /// Links from file hosts run out. Puts a new one under a download and carries on from where it stopped,
    /// but only after the new link has shown that it leads to the same file. Nothing changes otherwise.
    public func refreshLink(_ id: String, to raw: String) async throws {
        guard let j = job(id) else { throw VideoError.unsupported("This download is no longer in the list.") }
        guard j.kind == .file else { throw VideoError.unsupported("Only file downloads can take a new link.") }
        guard Self.canRefreshLink(j) else {
            throw VideoError.unsupported(j.status.isFinished ? "This download is already finished." : "Pause this download first, then give it the new link.")
        }
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            throw VideoError.unsupported("That is not a full link. It should start with https://")
        }
        // An automatic retry must not start the old link while the new one is being checked.
        modify(id) { if $0.detail?.hasPrefix("Retrying soon") == true { $0.detail = nil; $0.status = .failed } }

        // The sign-in belongs to the old site: another host never gets it.
        let old = URL(string: j.url)
        let sameSite = old?.host?.lowercased() == url.host?.lowercased() && !(old?.scheme?.lowercased() == "https" && scheme == "http")
        let cookies = sameSite ? j.cookies : nil
        let headers = sameSite ? j.headers : j.headers?.filter { !["cookie", "authorization"].contains($0.key.lowercased()) }
        var hdr = headers ?? [:]
        if let cookies, !cookies.isEmpty { hdr["Cookie"] = cookies }
        if let r = j.referrer { hdr["Referer"] = r }
        let proxy = ProxySpec.effective(job: j.proxy)

        let p: ProbeResult
        do {
            let h = hdr
            p = try await withTimeout(45) { try await Probe.run(url, headers: h, proxy: proxy) }
        } catch HTTPError.timeout {
            throw VideoError.unsupported("The server didn't answer within 45 seconds. Try again later.")
        } catch HTTPError.status(let code) {
            throw VideoError.unsupported("The new link does not work (HTTP \(code)). Copy it again from the page.")
        }
        if p.isHTML { throw VideoError.unsupported("That link opens a web page, not the file. Copy the link of the download itself.") }

        let part = j.filename.map { (j.folder as NSString).appendingPathComponent($0) + ".masterdl" }
        let ranges = FileManager.default.fileExists(atPath: part ?? "") && j.totalBytes != nil ? SameFile.samples(j.segments ?? []) : []
        if !ranges.isEmpty, let part {
            let other = "Your download was left as it was. To get this file too, add the link as a new download."
            if let size = p.size, size != j.totalBytes {
                throw VideoError.unsupported("This is a different file: \(SameFile.sizes(size, j.totalBytes ?? 0)). \(other)")
            }
            guard p.resumable else {
                throw VideoError.unsupported("This server can't carry on from the middle of a file, so the part you have can't be used with it. \(other)")
            }
            if hdr["User-Agent"] == nil { hdr["User-Agent"] = p.userAgent }
            for r in ranges {
                let h = hdr
                let theirs = try await withTimeout(45) { try await Self.piece(p.finalURL, r, headers: h, proxy: proxy) }
                guard Self.localPiece(part, r) == theirs else {
                    throw VideoError.unsupported("This is a different file with the same size. \(other)")
                }
            }
        }

        // The checks took a moment: the download may have been removed, started or changed meanwhile.
        guard let now = job(id), Self.canRefreshLink(now), now.url == j.url else {
            throw VideoError.unsupported("The download changed while the link was being checked. Try again.")
        }
        modify(id) {
            $0.url = link
            $0.site = p.finalURL.host ?? $0.site
            $0.cookies = cookies
            $0.headers = headers
            $0.totalBytes = p.size ?? $0.totalBytes
            $0.resumable = p.resumable
            $0.etag = p.etag
            $0.lastModified = p.lastModified
            $0.error = nil
            $0.detail = nil
            $0.retries = 0
            if ranges.isEmpty { $0.segments = nil; $0.downloadedBytes = 0 }
        }
        if now.status != .scheduled { resume(id) }
    }

    nonisolated private static func localPiece(_ path: String, _ r: ClosedRange<Int64>) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        do { try h.seek(toOffset: UInt64(r.lowerBound)) } catch { return nil }
        return try? h.read(upToCount: r.count)
    }

    nonisolated private static func piece(_ url: URL, _ r: ClosedRange<Int64>, headers: [String: String], proxy: String?) async throws -> Data {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(r.lowerBound)-\(r.upperBound)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (bytes, response) = try await Probe.session(for: proxy).bytes(for: req)
        defer { bytes.task.cancel() }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 206 else { throw VideoError.unsupported("The new link could not be checked (HTTP \(code)). Try again.") }
        var d = Data()
        for try await b in bytes {
            d.append(b)
            if d.count >= r.count { break }
        }
        return d
    }
}
