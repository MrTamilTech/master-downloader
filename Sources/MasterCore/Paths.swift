import Foundation

public enum Paths {
    public static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = ProcessInfo.processInfo.environment["MASTERDL_HOME"].map { URL(fileURLWithPath: $0) }
            ?? base.appendingPathComponent("Master Downloader", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    public static func dir(_ name: String) -> URL {
        let d = appSupport.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    public static var jobsFile: URL { appSupport.appendingPathComponent("jobs.json") }
    public static var settingsFile: URL { appSupport.appendingPathComponent("settings.json") }
    public static var hostsFile: URL { appSupport.appendingPathComponent("hosts.json") }
    public static var clipboardFile: URL { appSupport.appendingPathComponent("clipboard.json") }
    public static var shelfFile: URL { appSupport.appendingPathComponent("shelf.json") }
    /// The local API's port and token, read by the CLI / MCP server and the browser extension pairing.
    public static var apiInfoFile: URL { appSupport.appendingPathComponent("api.json") }
    public static var torrentState: URL { dir("torrent").appendingPathComponent("session.state") }
    public static var torrentResume: URL { dir("torrent/resume") }
    public static var torrentFiles: URL { dir("torrent/files") }
    public static var bin: URL { dir("bin") }
    public static var logs: URL { dir("logs") }
    public static var thumbnails: URL { dir("thumbnails") }

    public static var defaultDownloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }
}

/// Finds the helper tools: our own managed copy first, then the app bundle, then Homebrew.
public enum Tools {
    public static func find(_ name: String) -> String? {
        var candidates = [Paths.bin.appendingPathComponent(name).path]
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("bin/\(name)").path)
        }
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent(name).path)
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static var ytdlp: String? { find("yt-dlp_macos") ?? find("yt-dlp") }
    // ffmpeg/ffprobe/deno ship inside the app (tested with our clip flags), so they win over any other copy on the Mac.
    public static var ffmpeg: String? { bundled("ffmpeg") ?? find("ffmpeg") }
    public static var ffprobe: String? { bundled("ffprobe") ?? find("ffprobe") }
    public static var deno: String? { bundled("deno") ?? find("deno") }

    static func bundled(_ name: String) -> String? {
        guard let helpers = Bundle.main.executableURL?.deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Helpers/\(name)").path else { return nil }
        return FileManager.default.isExecutableFile(atPath: helpers) ? helpers : nil
    }
    public static var qjs: String? { find("qjs") }

    public struct Status: Codable, Sendable {
        public var ytdlp: String?
        public var ytdlpVersion: String?
        public var ffmpeg: String?
        public var jsRuntime: String?
    }

    public static func status() -> Status {
        Status(ytdlp: ytdlp, ytdlpVersion: ytdlp.flatMap { Shell.run($0, ["--version"]).out.trimmingCharacters(in: .whitespacesAndNewlines) },
               ffmpeg: ffmpeg, jsRuntime: deno ?? qjs)
    }
}

public enum Shell {
    public struct Result { public var code: Int32; public var out: String; public var err: String }

    @discardableResult
    public static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 60) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.environment = toolEnvironment()
        do { try p.run() } catch { return Result(code: -1, out: "", err: error.localizedDescription) }
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if group.wait(timeout: .now() + timeout) == .timedOut { p.terminate() }
        p.waitUntilExit()
        return Result(code: p.terminationStatus, out: String(decoding: outData, as: UTF8.self), err: String(decoding: errData, as: UTF8.self))
    }

    /// PATH that includes Homebrew and our bin folder, so yt-dlp finds ffmpeg and deno.
    public static func toolEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [Paths.bin.path, "/opt/homebrew/bin", "/usr/local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }
}
