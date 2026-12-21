import Foundation

// Video: offline transcription (whisper.cpp), chapter splitting, live-recording stop.

public enum WhisperError: LocalizedError {
    case noCLI, noModel, failed(String)
    public var errorDescription: String? {
        switch self {
        case .noCLI: "whisper-cli isn't installed (brew install whisper-cpp)."
        case .noModel: "No Whisper model found. Open Settings → Video and clips and download the base model (~142 MB), or set a ggml-*.bin path."
        case .failed(let m): m
        }
    }
}

/// Offline speech-to-text with whisper.cpp: ffmpeg → 16 kHz mono wav → `whisper-cli -osrt`.
public enum Whisper {
    public static let cliPath = "/opt/homebrew/bin/whisper-cli"
    public static let baseModelURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!
    public static let baseModelBytes: Int64 = 148_000_000

    public static var cli: String? {
        FileManager.default.isExecutableFile(atPath: cliPath) ? cliPath : Tools.find("whisper-cli")
    }

    /// Where downloaded models live (inside the data folder, so MASTERDL_HOME is respected).
    public static var modelsFolder: URL { Paths.dir("models") }

    /// `settings.whisperModel` if it exists, else the best ggml-*.bin found in the usual places.
    public static func findModel() -> String? {
        let fm = FileManager.default
        let configured = (SettingsStore.shared.current.whisperModel as NSString).expandingTildeInPath
        if !configured.isEmpty, fm.fileExists(atPath: configured) { return configured }
        let home = NSHomeDirectory()
        var dirs = [modelsFolder.path]
        for share in ["/opt/homebrew/share", "/usr/local/share"] {
            for d in (try? fm.contentsOfDirectory(atPath: share)) ?? [] where d.hasPrefix("whisper") {
                dirs.append((share as NSString).appendingPathComponent(d))
                dirs.append(((share as NSString).appendingPathComponent(d) as NSString).appendingPathComponent("models"))
            }
        }
        dirs += [home + "/.cache/whisper", home + "/models"]
        var found: [String] = []
        for d in dirs {
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasPrefix("ggml-") && f.hasSuffix(".bin") {
                found.append((d as NSString).appendingPathComponent(f))
            }
        }
        // small and base are the sweet spot; tiny is last because its text is poor.
        let order = ["small", "base", "medium", "large", "tiny"]
        func rank(_ p: String) -> Int { order.firstIndex { (p as NSString).lastPathComponent.contains($0) } ?? order.count }
        return found.min { (rank($0), $0) < (rank($1), $1) }
    }

    public static var status: (cli: Bool, model: String?) { (cli != nil, findModel()) }

    /// Downloads ggml-base.bin (only ever called when the person asks). Returns the saved path.
    public static func downloadBaseModel(progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let dest = modelsFolder.appendingPathComponent("ggml-base.bin")
        let loader = ModelLoader(progress: progress)
        let tmp = try await loader.download(baseModelURL)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
        guard size > 100_000_000 else {
            try? FileManager.default.removeItem(at: dest)
            throw WhisperError.failed("The model download was incomplete. Try again.")
        }
        return dest.path
    }

    /// Writes `<file>.srt` next to the media file and returns its path. `language`: nil/"auto", "en", "ta"…
    public static func transcribe(file: String, language: String?, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        guard let cli else { throw WhisperError.noCLI }
        guard let model = findModel() else { throw WhisperError.noModel }
        guard let ffmpeg = Tools.ffmpeg else { throw VideoError.toolMissing("ffmpeg") }
        guard FileManager.default.fileExists(atPath: file) else { throw WhisperError.failed("File not found: \(file)") }
        let wav = Paths.dir("tmp").appendingPathComponent(UUID().uuidString + ".wav").path
        defer { try? FileManager.default.removeItem(atPath: wav) }
        let lang = (language ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        // Never overwrite an existing subtitle: pick "<name>.srt", else "<name> (2).srt", ...
        let dir = (file as NSString).deletingLastPathComponent
        let srtName = FileNames.unique(in: dir, name: ((file as NSString).lastPathComponent as NSString).deletingPathExtension + ".srt")
        let outBase = (dir as NSString).appendingPathComponent((srtName as NSString).deletingPathExtension)

        return try await Task.detached {
            let conv = Shell.run(ffmpeg, ["-y", "-v", "error", "-i", file, "-vn", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav], timeout: 3600)
            guard conv.code == 0, FileManager.default.fileExists(atPath: wav) else {
                throw WhisperError.failed("Couldn't read the audio: " + (conv.err.split(separator: "\n").last.map(String.init) ?? "ffmpeg failed"))
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = ["-m", model, "-f", wav, "-osrt", "-of", outBase, "-l", lang.isEmpty ? "auto" : lang, "-pp"]
            p.environment = Shell.toolEnvironment()
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            let tail = Locked("")
            err.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty else { h.readabilityHandler = nil; return }
                let text = String(decoding: d, as: UTF8.self)
                tail.mutate { $0 = String(($0 + text).suffix(2000)) }
                if let r = text.range(of: "progress = ", options: .backwards) {
                    let n = text[r.upperBound...].prefix { $0.isNumber }
                    if let v = Double(n) { progress(min(1, v / 100)) }
                }
            }
            try p.run()
            p.waitUntilExit()
            err.fileHandleForReading.readabilityHandler = nil
            let srt = outBase + ".srt"
            guard p.terminationStatus == 0,
                  let size = (try? FileManager.default.attributesOfItem(atPath: srt)[.size] as? Int64) ?? nil, size > 0 else {
                let last = tail.get().split(separator: "\n").last.map(String.init) ?? "whisper-cli failed"
                throw WhisperError.failed("Transcription failed: \(last)")
            }
            return srt
        }.value
    }
}

/// Downloads one big file with progress.
final class ModelLoader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?

    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            session = s
            s.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Whisper.baseModelBytes
        progress(min(1, Double(totalBytesWritten) / Double(total)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this returns, so move it first.
        let keep = Paths.dir("tmp").appendingPathComponent(UUID().uuidString + ".download")
        if (downloadTask.response as? HTTPURLResponse).map({ $0.statusCode != 200 }) == true {
            finish(.failure(WhisperError.failed("Download failed (HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0))")))
            return
        }
        do { try FileManager.default.moveItem(at: location, to: keep); finish(.success(keep)) } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func finish(_ r: Result<URL, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        session?.finishTasksAndInvalidate()
        c.resume(with: r)
    }
}

/// File helpers used after a video job finishes.
public enum VideoPost {
    /// Subtitle files kept next to the video: "<name>.<lang>.srt".
    public static func subtitleFiles(for path: String) -> [String]? {
        let ns = path as NSString
        let dir = ns.deletingLastPathComponent
        let stem = (ns.lastPathComponent as NSString).deletingPathExtension
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix(stem + ".") && ($0.hasSuffix(".srt") || $0.hasSuffix(".vtt")) && $0 != stem + ".srt" }
            .sorted().map { (dir as NSString).appendingPathComponent($0) }
        return found.isEmpty ? nil : found
    }

    /// Shown on a finished job when translated subtitles were asked for but no file came out.
    public static func subtitleNote(options o: VideoOptions?, subs: [String]?) -> String? {
        guard let o, o.audioFormat == nil, o.isLive != true, !o.subtitles, subs == nil else { return nil }
        let want = (o.translateSubtitlesTo ?? SettingsStore.shared.current.translateSubtitlesTo).trimmingCharacters(in: .whitespaces)
        return want.isEmpty ? nil : "Translated subtitles couldn't be fetched (YouTube is rate limiting). Try again in a few minutes."
    }

    /// Chapters stored in the file itself.
    public static func embeddedChapters(of path: String) -> [Chapter] {
        guard let ffprobe = Tools.ffprobe else { return [] }
        let r = Shell.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_chapters", path], timeout: 30)
        guard let data = r.out.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = j["chapters"] as? [[String: Any]] else { return [] }
        return list.compactMap { c in
            guard let s = Double(c["start_time"] as? String ?? ""), let e = Double(c["end_time"] as? String ?? "") else { return nil }
            let title = (c["tags"] as? [String: Any])?["title"] as? String ?? "Chapter"
            return Chapter(title: title, start: s, end: e)
        }
    }

    /// Cuts `path` into one file per chapter next to it ("<name> - 01 Intro.mp4"), without re-encoding.
    public static func split(_ path: String, chapters: [Chapter]) throws -> [String] {
        guard let ffmpeg = Tools.ffmpeg else { throw VideoError.toolMissing("ffmpeg") }
        guard !chapters.isEmpty else { throw VideoError.unsupported("This video has no chapters.") }
        let ns = path as NSString
        let stem = ns.deletingPathExtension, ext = ns.pathExtension
        var out: [String] = []
        for (i, c) in chapters.enumerated() {
            let title = FileNames.sanitize(String(c.title.prefix(80)))
            let dest = String(format: "%@ - %02d %@.%@", stem, i + 1, title, ext)
            let r = Shell.run(ffmpeg, ["-y", "-v", "error", "-ss", String(format: "%.3f", c.start), "-to", String(format: "%.3f", c.end),
                                       "-i", path, "-map", "0", "-c", "copy", "-avoid_negative_ts", "make_zero", dest], timeout: 3600)
            guard r.code == 0 else { throw VideoError.failed("ffmpeg couldn't cut chapter \(i + 1): \(r.err.split(separator: "\n").last ?? "")") }
            out.append(dest)
        }
        return out
    }
}

extension DownloadManager {
    /// Ends a live recording: yt-dlp finishes the file, so it stays playable, and the job completes.
    @discardableResult
    public func stopRecording(_ id: String) -> Bool {
        VideoEngine.shared.stopRecording(jobID: id)
    }

    /// Starts transcribing a finished job's file in the background. `Job.transcribeStatus` tells how it went.
    public func transcribe(_ id: String, language: String? = nil) {
        guard job(id)?.transcribeStatus != "running" else { return }
        modify(id) { $0.transcribeStatus = "running" }
        Task { _ = try? await transcribeNow(id, language: language, marked: true) }
    }

    /// Transcribes and waits. Returns the .srt path; throws with a readable message.
    @discardableResult
    public func transcribeNow(_ id: String, language: String? = nil, marked: Bool = false) async throws -> String {
        guard let j = job(id) else { throw WhisperError.failed("No such job") }
        guard let path = j.outputPath, FileManager.default.fileExists(atPath: path) else {
            throw WhisperError.failed("This job has no finished file to transcribe.")
        }
        if !marked {
            if j.transcribeStatus == "running" { throw WhisperError.failed("Already transcribing this one.") }
            modify(id) { $0.transcribeStatus = "running" }
        }
        let last = Locked<Int>(-1)
        do {
            let srt = try await Whisper.transcribe(file: path, language: language) { [weak self] f in
                let pct = Int(f * 100)
                guard last.mutate({ let changed = $0 != pct; $0 = pct; return changed }) else { return }
                Task { @MainActor in self?.modify(id) { $0.detail = "Transcribing \(pct)%" } }
            }
            modify(id) {
                $0.transcriptPath = srt
                $0.transcribeStatus = "done"
                if $0.detail?.hasPrefix("Transcribing") == true { $0.detail = nil }
            }
            return srt
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            modify(id) {
                $0.transcribeStatus = msg
                if $0.detail?.hasPrefix("Transcribing") == true { $0.detail = nil }
            }
            throw error
        }
    }

    /// Cuts a finished video into its chapters (from the file, else from the link). Returns the new files.
    @discardableResult
    public func splitByChapters(_ id: String) async throws -> [String] {
        guard let j = job(id), let path = j.outputPath, FileManager.default.fileExists(atPath: path) else {
            throw VideoError.unsupported("This job has no finished file to split.")
        }
        var chapters = await Task.detached { VideoPost.embeddedChapters(of: path) }.value
        if chapters.isEmpty, let info = try? await LinkResolver.resolve(j.url) { chapters = info.chapters }
        let files = try await Task.detached { [chapters] in try VideoPost.split(path, chapters: chapters) }.value
        modify(id) { $0.outputPaths = [path] + files }
        return files
    }

    /// Runs after a video job completed: the optional automatic transcription.
    func afterVideoCompleted(_ id: String) {
        guard SettingsStore.shared.current.autoTranscribe, Whisper.status.cli, Whisper.findModel() != nil,
              let j = job(id), j.status == .completed, j.outputPath != nil else { return }
        transcribe(id)
    }
}
