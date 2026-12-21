import Foundation

enum CLIInfo {
    static let version = "3.2.0"
    static let binaryName = "masterdl"
}

// MARK: - Parsing helpers shared by the CLI and MCP server

enum Parse {
    /// Seconds from "75", "75.5", "1:15", "1:15.25", "01:02:03", "1h2m3s", "90s".
    static func timestamp(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        if let d = Double(s), d.isFinite, d >= 0 { return d }
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= 3, !parts.contains(where: { $0.isEmpty }) else { return nil }
            var total = 0.0
            for (i, p) in parts.enumerated() {
                let isLast = i == parts.count - 1
                guard let v = isLast ? Double(p) : Double(Int(p) ?? -1), v >= 0 else { return nil }
                if i > 0 && v >= 60 { return nil }
                total = total * 60 + v
            }
            return total
        }
        // 1h2m3.5s style
        var total = 0.0, num = "", matched = false
        for ch in s {
            if ch.isNumber || ch == "." { num.append(ch); continue }
            guard let v = Double(num) else { return nil }
            switch ch {
            case "h": total += v * 3600
            case "m": total += v * 60
            case "s": total += v
            default: return nil
            }
            num = ""; matched = true
        }
        guard num.isEmpty, matched else { return nil }
        return total
    }

    /// A JSON number (seconds) or a timestamp string.
    static func timestamp(_ value: JSON?) -> Double? {
        guard let value else { return nil }
        switch value {
        case .number(let d): return d.isFinite && d >= 0 ? d : nil
        case .string(let s): return timestamp(s)
        default: return nil
        }
    }

    /// "START-END", "START-" or "-END" → (start, end).
    static func clipRange(_ raw: String) -> (Double?, Double?)? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        var parts = s.components(separatedBy: "-")
        if parts.count == 1 { parts = s.components(separatedBy: "–") }  // en dash
        if parts.count == 1 { parts = s.components(separatedBy: ",") }
        guard parts.count == 2 else { return nil }
        let a = parts[0].trimmingCharacters(in: .whitespaces), b = parts[1].trimmingCharacters(in: .whitespaces)
        if a.isEmpty && b.isEmpty { return nil }
        let start = a.isEmpty ? nil : timestamp(a)
        let end = b.isEmpty ? nil : timestamp(b)
        if !a.isEmpty && start == nil { return nil }
        if !b.isEmpty && end == nil { return nil }
        return (start, end)
    }

    /// Normalises quality: "1080p" → "1080", "4k" → "2160", "best".
    static func quality(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "best", "max", "highest", "": return "best"
        case "4k", "uhd": return "2160"
        case "8k": return "4320"
        case "2k", "qhd": return "1440"
        case "fhd", "fullhd": return "1080"
        case "hd": return "720"
        case "sd": return "480"
        default: break
        }
        if s.hasSuffix("p") { s.removeLast() }
        guard let n = Int(s), n > 0, n <= 10000 else { return nil }
        return String(n)
    }

    static func quality(_ value: JSON?) -> String? {
        guard let value else { return nil }
        if let i = value.int { return quality(String(i)) }
        if let s = value.string { return quality(s) }
        return nil
    }

    static let audioFormats = ["mp3", "m4a", "opus", "wav", "flac"]
    static let kinds = ["auto", "file", "video", "audio", "torrent"]
    static let containers = ["mp4", "mkv", "webm", "any"]
    static let actions = ["pause", "resume", "retry", "remove", "stop", "new_link", "start_next", "move_up", "move_down"]
    static let moves = ["up", "down", "next"]
}

// MARK: - Human formatting

enum Fmt {
    static func bytes(_ value: Double?) -> String {
        guard let v = value, v.isFinite, v >= 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var x = v, i = 0
        while x >= 1000 && i < units.count - 1 { x /= 1000; i += 1 }
        if i == 0 { return "\(Int(x)) B" }
        return String(format: x < 10 ? "%.2f %@" : (x < 100 ? "%.1f %@" : "%.0f %@"), x, units[i])
    }

    static func speed(_ value: Double?) -> String {
        guard let v = value, v > 0 else { return "" }
        return bytes(v) + "/s"
    }

    static func duration(_ value: Double?) -> String {
        guard let v = value, v.isFinite, v >= 0 else { return "—" }
        let t = Int(v.rounded())
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Clip time with sub-second precision when needed.
    static func clock(_ v: Double) -> String {
        let whole = v.rounded(.down)
        let frac = v - whole
        let base = duration(whole)
        return frac >= 0.005 ? base + String(format: ".%02d", Int((frac * 100).rounded())) : base
    }

    static func percent(_ job: JSON) -> String {
        guard let p = progressFraction(job) else { return "" }
        return String(format: "%.0f%%", p * 100)
    }

    static func progressFraction(_ job: JSON) -> Double? {
        if let p = job["progress"]?.double, p.isFinite { return min(max(p, 0), 1) }
        if let d = job["downloadedBytes"]?.double, let t = job["totalBytes"]?.double, t > 0 { return min(d / t, 1) }
        return nil
    }

    static func shortID(_ id: String?) -> String {
        guard let id else { return "????????" }
        return String(id.prefix(8))
    }

    static func title(_ job: JSON) -> String {
        job["title"]?.text ?? job["filename"]?.text ?? job["url"]?.text ?? "(untitled)"
    }

    static func truncate(_ s: String, _ width: Int) -> String {
        guard width > 1, s.count > width else { return s }
        return String(s.prefix(width - 1)) + "…"
    }

    static func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
        if s.count >= width { return s }
        let p = String(repeating: " ", count: width - s.count)
        return right ? p + s : s + p
    }

    static var terminalWidth: Int {
        var w = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 20 { return Int(w.ws_col) }
        if let c = ProcessInfo.processInfo.environment["COLUMNS"].flatMap(Int.init), c > 20 { return c }
        return 100
    }

    /// One-line status for a job, e.g. `downloading 42% · 3.1 MB/s · ETA 0:35`.
    static func statusLine(_ job: JSON) -> String {
        let status = job["status"]?.string ?? "unknown"
        var parts = [status]
        let pct = percent(job)
        if !pct.isEmpty && status != "completed" { parts[0] += " " + pct }
        if let d = job["downloadedBytes"]?.double, d > 0, status != "completed" {
            parts.append(bytes(d) + (job["totalBytes"]?.double.map { $0 > 0 ? " / " + bytes($0) : "" } ?? ""))
        } else if status == "completed", let t = job["totalBytes"]?.double, t > 0 {
            parts.append(bytes(t))
        }
        if ["downloading", "seeding"].contains(status) {
            let sp = speed(job["speed"]?.double)
            if !sp.isEmpty { parts.append(sp) }
            if status == "downloading", let eta = job["eta"]?.double, eta > 0, eta.isFinite { parts.append("ETA " + duration(eta)) }
        }
        if let peers = job["peers"]?.int, job["kind"]?.string == "torrent" {
            parts.append("\(peers) peers" + (job["seeds"]?.int.map { ", \($0) seeds" } ?? ""))
        }
        if let e = job["error"]?.text { parts.append("error: " + e) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Terminal styling

enum Style {
    static let enabled: Bool = {
        if ProcessInfo.processInfo.environment["NO_COLOR"] != nil { return false }
        if ProcessInfo.processInfo.environment["TERM"] == "dumb" { return false }
        return isatty(STDOUT_FILENO) != 0
    }()

    static func wrap(_ s: String, _ code: String) -> String { enabled ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    static func bold(_ s: String) -> String { wrap(s, "1") }
    static func dim(_ s: String) -> String { wrap(s, "2") }

    static func status(_ s: String) -> String {
        switch s {
        case "completed", "seeding": return wrap(s, "32")
        case "failed", "canceled": return wrap(s, "31")
        case "downloading", "processing", "probing": return wrap(s, "36")
        case "paused", "scheduled", "choosing": return wrap(s, "33")
        default: return s
        }
    }
}

enum Out {
    static func line(_ s: String = "") {
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
    }

    static func err(_ s: String) {
        FileHandle.standardError.write(Data((s + "\n").utf8))
    }

    static let stderrIsTTY = isatty(STDERR_FILENO) != 0
}
