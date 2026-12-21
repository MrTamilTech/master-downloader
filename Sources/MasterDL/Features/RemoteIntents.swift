import AppIntents
import MasterCore

// Actions for the Shortcuts app. SwiftPM does not run the App Intents metadata
// extraction step, so Shortcuts only sees these when the app is built through Xcode. They are harmless
// otherwise; see Integrations/shortcuts/README.md for the "Run Shell Script" recipes that always work.

enum RemoteDownloadMode: String, AppEnum {
    case auto, video, audio, file

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Download mode")
    static let caseDisplayRepresentations: [RemoteDownloadMode: DisplayRepresentation] = [
        .auto: "Automatic", .video: "Video", .audio: "Audio (MP3)", .file: "File",
    ]
}

private func parseTime(_ s: String) -> Double? {
    let parts = s.split(separator: ":").compactMap { Double($0) }
    return parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
}

struct DownloadLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Link"
    static let description = IntentDescription("Adds a link (file, video, audio, magnet) to Master Downloader.")

    @Parameter(title: "Link") var url: URL
    @Parameter(title: "Mode", default: .auto) var mode: RemoteDownloadMode

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var o = AddOptions()
        o.source = .api
        switch mode {
        case .auto: break
        case .video: o.kind = .video
        case .file: o.kind = .file
        case .audio:
            o.kind = .audio
            var v = VideoOptions()
            v.audioFormat = "mp3"
            o.video = v
        }
        let job = try await DownloadManager.shared.add(url: url.absoluteString, options: o)
        return .result(value: job.title)
    }
}

struct ClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Clip"
    static let description = IntentDescription("Downloads only a part of a video, for example 1:20 to 2:05.")

    @Parameter(title: "Video link") var url: URL
    @Parameter(title: "Start", default: "0:00") var start: String
    @Parameter(title: "End") var end: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let s = parseTime(start), let e = parseTime(end), e > s else {
            throw $end.needsValueError("End must be after start, like 2:05.")
        }
        var o = AddOptions()
        o.source = .api
        o.kind = .video
        var v = VideoOptions()
        v.clipStart = s
        v.clipEnd = e
        o.video = v
        let job = try await DownloadManager.shared.add(url: url.absoluteString, options: o)
        return .result(value: job.title)
    }
}

struct ListDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "List Downloads"
    static let description = IntentDescription("Active and queued downloads, one per line.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let active: Set<JobStatus> = [.downloading, .queued, .probing, .processing, .paused]
        let lines = DownloadManager.shared.jobs.filter { active.contains($0.status) }.map {
            "\($0.title) — \($0.status.rawValue) \(Int($0.progress * 100))%"
        }
        return .result(value: lines.isEmpty ? "No active downloads" : lines.joined(separator: "\n"))
    }
}
