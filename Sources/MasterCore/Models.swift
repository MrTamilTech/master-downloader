import Foundation

public enum JobKind: String, Codable, CaseIterable, Sendable {
    case file, video, audio, torrent
}

public enum JobStatus: String, Codable, Sendable {
    case queued, probing, choosing, downloading, paused, processing, seeding, completed, failed, scheduled, canceled

    public var isActive: Bool { [.probing, .downloading, .processing].contains(self) }
    public var isFinished: Bool { [.completed, .canceled].contains(self) }
    public var label: String {
        switch self {
        case .queued: "Queued"
        case .probing: "Checking link"
        case .choosing: "Choose files"
        case .downloading: "Downloading"
        case .paused: "Paused"
        case .processing: "Finishing"
        case .seeding: "Seeding"
        case .completed: "Completed"
        case .failed: "Failed"
        case .scheduled: "Scheduled"
        case .canceled: "Canceled"
        }
    }
}

public enum JobSource: String, Codable, Sendable {
    case manual, clipboard, browser, mcp, cli, api, notch, playlist
}

/// What to ask yt-dlp for.
public struct VideoOptions: Codable, Hashable, Sendable {
    /// "best", or a max height such as "1080".
    public var quality: String = "best"
    /// "mp4" (most compatible), "mkv", "webm" or "any".
    public var container: String = "mp4"
    /// Set → audio only ("mp3", "m4a", "opus", "wav", "flac").
    public var audioFormat: String?
    /// Clip range in seconds.
    public var clipStart: Double?
    public var clipEnd: Double?
    /// Frame-accurate cuts (re-encodes at the cut points) instead of nearest keyframe.
    public var preciseCut: Bool = true
    public var subtitles: Bool = false
    public var subtitleLanguages: String = "en.*"
    public var embedThumbnail: Bool = true
    public var embedMetadata: Bool = true
    public var embedChapters: Bool = true
    public var sponsorBlock: Bool = false
    /// "chrome", "safari", "firefox", "brave", "edge"…: read sign-in cookies from that browser.
    public var cookiesFromBrowser: String?
    /// Exact yt-dlp format id chosen in the UI (overrides quality).
    public var formatID: String?
    /// Playlist: "1,3,5-7"; nil = the single video.
    public var playlistItems: String?
    /// Which sound to take when a video has several languages, as yt-dlp names it ("en", "hi", "es-419"). nil = the original.
    public var audioLanguage: String?
    public var liveFromStart: Bool = false

    // ===== video =====
    /// Several ranges from one video, cut in a single yt-dlp pass. Empty/nil = use clipStart/clipEnd.
    public var clips: [ClipRange]?
    /// --split-chapters. nil = the `splitByChapters` setting.
    public var splitChapters: Bool?
    /// Auto-translated YouTube captions, e.g. "ta". nil = the `translateSubtitlesTo` setting, "" = off.
    public var translateSubtitlesTo: String?
    /// Language of the video's own captions (translated tracks are named `<target>-<source>`).
    public var captionSource: String?
    /// The link is a live stream: record with ffmpeg so that stopping leaves a playable file.
    public var isLive: Bool?
    /// Live recording: stop by itself after this many seconds.
    public var liveMaxSeconds: Double?
    // ===== end video =====

    public init() {}
    public var isClip: Bool { clipStart != nil || clipEnd != nil || !(clips ?? []).isEmpty }
    /// Every requested range, in order: `clips`, or the single clipStart/clipEnd pair.
    public var allClips: [ClipRange] {
        if let c = clips, !c.isEmpty { return c }
        if clipStart != nil || clipEnd != nil { return [ClipRange(start: clipStart ?? 0, end: clipEnd)] }
        return []
    }
}

/// One part of a video to cut out. `end` nil = until the end.
public struct ClipRange: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double?
    public var label: String?
    public init(start: Double, end: Double?, label: String? = nil) {
        self.start = start
        self.end = end
        self.label = label
    }
}

/// One byte range of a segmented HTTP download.
public struct Segment: Codable, Hashable, Sendable {
    public var start: Int64
    /// Inclusive.
    public var end: Int64
    /// Next byte to fetch.
    public var pos: Int64
    public init(start: Int64, end: Int64, pos: Int64? = nil) {
        self.start = start
        self.end = end
        self.pos = pos ?? start
    }
    public var remaining: Int64 { max(0, end - pos + 1) }
    public var done: Bool { pos > end }
}

public struct TorrentFileEntry: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var path: String
    public var size: Int64
    public var progressBytes: Int64 = 0
    public var priority: Int = 4
    public var id: Int { index }
    public var wanted: Bool { priority > 0 }
}

public struct NetworkShare: Codable, Hashable, Sendable {
    public var bytes: Int64 = 0
    public var speed: Double = 0
    public var streams: Int = 0
    /// Fastest speed seen on this network during the download (nil in jobs saved before 2.0.3).
    public var peak: Double?
}

/// One point of a download's speed graph. `t` is seconds of active downloading since the start.
public struct SpeedSample: Codable, Hashable, Sendable {
    public var t: Double
    public var total: Double
    public var nets: [String: Double]?
    public init(t: Double, total: Double, nets: [String: Double]?) { self.t = t; self.total = total; self.nets = nets }
}

public struct Job: Codable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var url: String
    public var kind: JobKind
    public var status: JobStatus = .queued
    public var title: String
    public var filename: String?
    public var folder: String
    public var outputPath: String?
    public var totalBytes: Int64?
    public var downloadedBytes: Int64 = 0
    public var speed: Double = 0
    public var eta: Double?
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var completedAt: Date?
    public var error: String?
    public var category: String = "Other"
    public var source: JobSource = .manual
    public var referrer: String?
    public var headers: [String: String]?
    public var cookies: String?
    public var thumbnail: String?
    public var duration: Double?
    public var site: String?
    public var detail: String?

    // video / audio
    public var video: VideoOptions?

    // segmented file engine
    public var segments: [Segment]?
    public var resumable: Bool?
    public var etag: String?
    public var lastModified: String?
    public var networks: [String: NetworkShare]?
    public var connections: Int?
    public var checksum: String?
    public var checksumResult: String?

    // speed history (all kinds; optional so older saved jobs still load)
    public var speedHistory: [SpeedSample]?
    /// Seconds between samples in `speedHistory`; doubles when the history is thinned.
    public var historyStep: Double?
    public var peakSpeed: Double?
    /// Seconds spent actually downloading (pauses not counted).
    public var activeSeconds: Double?
    /// Display names of the networks used, kept so finished downloads still name them after a network goes away.
    public var networkNames: [String: String]?
    public var networkTypes: [String: String]?

    // torrent
    public var infoHash: String?
    public var torrentFiles: [TorrentFileEntry]?
    public var peers: Int?
    public var seeds: Int?
    public var uploadSpeed: Double?
    public var uploaded: Int64?
    public var ratio: Double?
    public var sequential: Bool?

    // queue
    public var scheduledAt: Date?
    public var priority: Int = 0
    /// Place in the waiting line once someone moved it (nil = when it was added).
    public var queueOrder: Double?
    public var speedLimit: Int64?
    public var retries: Int = 0

    // ===== engine =====
    public var mirrors: [String]?
    public var proxy: String?
    // ===== end engine =====

    // ===== torrent =====
    // ===== end torrent =====

    // ===== video =====
    public var transcriptPath: String?
    /// Every file this job produced (several clips, split chapters). `outputPath` is the first one.
    public var outputPaths: [String]?
    /// Subtitle files kept next to the video (.srt).
    public var subtitlePaths: [String]?
    /// "running", "done" or an error message for the offline transcription.
    public var transcribeStatus: String?
    // ===== end video =====

    // ===== automation =====
    public var ruleApplied: String?
    // ===== end automation =====

    public init(url: String, kind: JobKind, title: String, folder: String) {
        self.url = url
        self.kind = kind
        self.title = title
        self.folder = folder
    }

    public var progress: Double {
        guard let t = totalBytes, t > 0 else { return status == .completed ? 1 : 0 }
        return min(1, Double(downloadedBytes) / Double(t))
    }
}

/// What a link turned out to be.
public struct LinkInfo: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case file, media, playlist, torrent, page }
    public var kind: Kind
    public var url: String
    public var finalURL: String?
    public var title: String?
    public var filename: String?
    public var size: Int64?
    public var mimeType: String?
    public var resumable: Bool = false
    public var thumbnail: String?
    public var duration: Double?
    public var site: String?
    public var uploader: String?
    public var isLive: Bool = false
    public var qualities: [Int] = []
    public var formats: [MediaFormat] = []
    public var chapters: [Chapter] = []
    public var subtitles: [String] = []
    /// Language of the video's own captions (for auto-translate).
    public var captionLanguage: String?
    public var entries: [PlaylistEntry] = []
    public var previewURL: String?
    public var previewHeaders: [String: String]?
    public var torrentFiles: [TorrentFileEntry]?
    public var infoHash: String?
    public var etag: String?
    public var lastModified: String?

    public init(kind: Kind, url: String) {
        self.kind = kind
        self.url = url
    }
}

public struct MediaFormat: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var ext: String
    public var height: Int?
    public var fps: Double?
    public var vcodec: String?
    public var acodec: String?
    public var size: Int64?
    public var note: String?
    public var language: String?
    /// yt-dlp's language_preference: above 0 for the original sound.
    public var languagePreference: Int?
    public var hasVideo: Bool { (vcodec ?? "none") != "none" }
    public var hasAudio: Bool { (acodec ?? "none") != "none" }
}

public struct Chapter: Codable, Hashable, Sendable {
    public var title: String
    public var start: Double
    public var end: Double
}

public struct PlaylistEntry: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var id: String
    public var title: String
    public var url: String
    public var duration: Double?
    public var thumbnail: String?
}

public struct NetworkInterfaceInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String          // en0
    public var displayName: String   // Wi-Fi
    public var type: String          // wifi, ethernet, cellular, other
    public var addresses: [String]
    public var enabled: Bool
    public var reachable: Bool
}

public enum EngineEvent: Sendable {
    case jobFinished(Job)
    case jobFailed(Job)
    case linkCaught(String)
}
