import Combine
import Foundation

// MARK: rename templates

public enum RenameTemplate {
    public struct Context: Sendable {
        public var title = "", site = "", quality = "", ext = "", id = "", kind = ""
        public var n = 1
        public var date = Date()
        public init() {}
    }

    public static let tokens = ["{title}", "{date}", "{time}", "{site}", "{quality}", "{ext}", "{id}", "{n}", "{kind}"]

    /// Renders the base name. If the template has no {ext}, the extension is appended.
    public static func render(_ template: String, _ c: Context) -> String {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.dateFormat = "yyyy-MM-dd"
        let dateStr = d.string(from: c.date)
        d.dateFormat = "HH-mm-ss"
        let timeStr = d.string(from: c.date)
        var s = template
        let map: [String: String] = [
            "{title}": c.title, "{date}": dateStr, "{time}": timeStr, "{site}": c.site, "{quality}": c.quality,
            "{ext}": c.ext, "{id}": String(c.id.prefix(8)), "{n}": String(c.n), "{kind}": c.kind,
        ]
        for (k, v) in map { s = s.replacingOccurrences(of: k, with: v) }
        // Tidy up what empty tokens leave behind: double spaces, dangling separators.
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        for (a, b) in [("--", "-"), ("__", "_"), ("- -", "-"), ("()", ""), ("[]", "")] {
            while s.contains(a) { s = s.replacingOccurrences(of: a, with: b) }
        }
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -_.").union(.whitespaces))
        s = FileNames.sanitize(s)
        if !template.contains("{ext}"), !c.ext.isEmpty { s += "." + c.ext }
        return s
    }

    public static func context(for job: Job, n: Int) -> Context {
        var c = Context()
        let path = job.outputPath ?? ""
        c.ext = (path as NSString).pathExtension
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        c.title = job.kind == .file && !base.isEmpty ? base : job.title
        c.site = job.site ?? ""
        c.id = job.id
        c.kind = job.kind.rawValue
        c.n = n
        c.date = job.completedAt ?? Date()
        if let v = job.video {
            if let a = v.audioFormat { c.quality = a } else if Int(v.quality) != nil { c.quality = v.quality + "p" } else { c.quality = v.quality }
        }
        return c
    }
}

// MARK: cloud targets

public struct CloudTarget: Hashable, Sendable, Identifiable {
    public var id: String          // "folder:/path" or "rclone:remote:"
    public var name: String
}

public enum AutoCloud {
    public static var iCloudFolder: String {
        NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs/Master Downloader"
    }

    /// Sync folders under ~/Library/CloudStorage plus rclone remotes (when rclone is installed).
    public static func detect() -> [CloudTarget] {
        var out: [CloudTarget] = []
        let root = NSHomeDirectory() + "/Library/CloudStorage"
        let fm = FileManager.default
        for name in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() where !name.hasPrefix(".") {
            var path = root + "/" + name
            let myDrive = path + "/My Drive"
            if fm.fileExists(atPath: myDrive) { path = myDrive }
            out.append(CloudTarget(id: "folder:" + path, name: pretty(name)))
        }
        if let rc = Tools.find("rclone") {
            let r = Shell.run(rc, ["listremotes"], timeout: 10)
            for line in r.out.split(separator: "\n") where line.hasSuffix(":") {
                out.append(CloudTarget(id: "rclone:" + line, name: "rclone: " + line.dropLast()))
            }
        }
        return out
    }

    static func pretty(_ dirName: String) -> String {
        let parts = dirName.split(separator: "-", maxSplits: 1).map(String.init)
        let base = parts[0].replacingOccurrences(of: "GoogleDrive", with: "Google Drive")
            .replacingOccurrences(of: "OneDrive", with: "OneDrive")
        return parts.count > 1 ? "\(base) (\(parts[1]))" : base
    }
}

// MARK: log

@MainActor
public final class AutoLog: ObservableObject {
    public static let shared = AutoLog()
    @Published public private(set) var lines: [String] = []

    public func add(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(f.string(from: Date()))] \(s)"
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        let url = Paths.logs.appendingPathComponent("automation.log")
        if let h = FileHandle(forWritingAtPath: url.path) {
            h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try? h.close()
        } else {
            try? (line + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: runners (blocking, call off the main actor)

public enum AutoRunner {
    public static let scriptTimeout: TimeInterval = 600

    public static func isArchive(_ path: String) -> Bool { archiveKind(path) != nil }

    enum ArchiveKind { case zip, tar, rar, sevenZip }

    static func archiveKind(_ path: String) -> ArchiveKind? {
        let l = path.lowercased()
        if l.hasSuffix(".zip") { return .zip }
        for e in [".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar.zst"] where l.hasSuffix(e) { return .tar }
        if l.hasSuffix(".rar") { return .rar }
        if l.hasSuffix(".7z") { return .sevenZip }
        return nil
    }

    /// Extracts next to the archive into a new folder. Returns (folder, message).
    public static func unzip(_ path: String, deleteArchive: Bool) -> (String?, String) {
        guard let kind = archiveKind(path) else { return (nil, "not an archive: \((path as NSString).lastPathComponent)") }
        let fm = FileManager.default
        let parent = (path as NSString).deletingLastPathComponent
        var base = (path as NSString).lastPathComponent
        for e in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"] where base.lowercased().hasSuffix(e) { base = String(base.dropLast(e.count)) }
        base = (base as NSString).deletingPathExtension
        let dest = (parent as NSString).appendingPathComponent(FileNames.unique(in: parent, name: base))
        do { try fm.createDirectory(atPath: dest, withIntermediateDirectories: true) } catch { return (nil, "cannot create \(dest): \(error.localizedDescription)") }
        let r: Shell.Result
        switch kind {
        case .zip: r = Shell.run("/usr/bin/ditto", ["-x", "-k", path, dest], timeout: 3600)
        case .tar: r = Shell.run("/usr/bin/tar", ["-xf", path, "-C", dest], timeout: 3600)
        case .rar:
            if let u = Tools.find("unar") { r = Shell.run(u, ["-q", "-o", dest, path], timeout: 3600) }
            else if let z = Tools.find("7zz") ?? Tools.find("7z") { r = Shell.run(z, ["x", "-y", "-o" + dest, path], timeout: 3600) }
            else { try? fm.removeItem(atPath: dest); return (nil, "rar needs unar or 7z (brew install unar)") }
        case .sevenZip:
            if let z = Tools.find("7zz") ?? Tools.find("7z") { r = Shell.run(z, ["x", "-y", "-o" + dest, path], timeout: 3600) }
            else if let u = Tools.find("unar") { r = Shell.run(u, ["-q", "-o", dest, path], timeout: 3600) }
            else { try? fm.removeItem(atPath: dest); return (nil, "7z needs unar or 7z (brew install unar)") }
        }
        guard r.code == 0 else {
            try? fm.removeItem(atPath: dest)
            return (nil, "unzip failed (\(r.code)): \(r.err.prefix(200))")
        }
        var msg = "unzipped to \(dest)"
        if deleteArchive { do { try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil); msg += ", archive moved to Trash" } catch { msg += " (could not trash archive)" } }
        return (dest, msg)
    }

    /// Runs the user's script with a 10 minute timeout. Returns (exit code, combined output).
    public static func runScript(_ script: String, env extra: [String: String], cwd: String?) -> (Int32, String) {
        let expanded = (script as NSString).expandingTildeInPath
        let p = Process()
        if FileManager.default.isExecutableFile(atPath: expanded) {
            p.executableURL = URL(fileURLWithPath: expanded)
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", script]
        }
        var env = Shell.toolEnvironment()
        for (k, v) in extra { env[k] = v }
        p.environment = env
        if let cwd, FileManager.default.fileExists(atPath: cwd) { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        var data = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { data = pipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        var timedOut = false
        if done.wait(timeout: .now() + scriptTimeout) == .timedOut { timedOut = true; p.terminate() }
        _ = group.wait(timeout: .now() + 5)
        var out = String(decoding: data.suffix(8000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if timedOut { out += "\n[timed out after \(Int(scriptTimeout / 60)) minutes]" }
        return (timedOut ? -2 : p.terminationStatus, out)
    }

    /// Copies (or moves) into a folder without overwriting. Returns the new path.
    public static func transfer(_ path: String, toFolder folder: String, move: Bool) throws -> String {
        let fm = FileManager.default
        let dir = (folder as NSString).expandingTildeInPath
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let name = FileNames.unique(in: dir, name: (path as NSString).lastPathComponent)
        let dest = (dir as NSString).appendingPathComponent(name)
        if move { try fm.moveItem(atPath: path, toPath: dest) } else { try fm.copyItem(atPath: path, toPath: dest) }
        return dest
    }

    public static func rcloneCopy(_ path: String, remote: String) -> (Int32, String) {
        guard let rc = Tools.find("rclone") else { return (-1, "rclone is not installed") }
        let r = Shell.run(rc, ["copy", path, remote + "Master Downloader"], timeout: 3600)
        return (r.code, r.err.isEmpty ? r.out : r.err)
    }

    /// Safe rename inside the same folder; never overwrites. Returns the new path.
    public static func rename(_ path: String, to newName: String) throws -> String {
        let dir = (path as NSString).deletingLastPathComponent
        if (path as NSString).lastPathComponent == newName { return path }
        let unique = FileNames.unique(in: dir, name: newName)
        let dest = (dir as NSString).appendingPathComponent(unique)
        try FileManager.default.moveItem(atPath: path, toPath: dest)
        return dest
    }
}
