import Foundation

/// Things to do with a finished download. Used globally (Settings) and per rule.
public struct AfterActions: Codable, Hashable, Sendable {
    public var unzip = false
    public var deleteArchive = false
    /// Shell command or path to an executable. Env: MDL_PATH, MDL_TITLE, MDL_URL, MDL_KIND, MDL_SITE.
    public var script = ""
    public var copyTo = ""
    public var moveTo = ""
    public var sendToICloud = false
    public var airDrop = false
    /// "" = off, "folder:<path>" (a cloud sync folder) or "rclone:<remote>:" .
    public var cloudTarget = ""
    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(Bool.self, forKey: .unzip) { unzip = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .deleteArchive) { deleteArchive = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .script) { script = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .copyTo) { copyTo = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .moveTo) { moveTo = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .sendToICloud) { sendToICloud = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .airDrop) { airDrop = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .cloudTarget) { cloudTarget = v }
    }
    public var isEmpty: Bool { self == AfterActions() }
}

/// One automation rule: conditions (all must match) and actions.
public struct DownloadRule: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var name: String = "New rule"
    public var enabled: Bool = true

    // Conditions
    public var hostContains: String = ""
    /// "any", "file", "video", "audio", "torrent".
    public var kind: String = "any"
    /// Comma separated, without dots: "dmg, pkg".
    public var extensions: String = ""
    public var urlRegex: String = ""
    public var minSizeMB: Double = 0
    public var maxSizeMB: Double = 0

    // Actions (empty / false = leave alone)
    public var folder: String = ""
    public var quality: String = ""
    public var container: String = ""
    public var audioFormat: String = ""
    public var subtitles: Bool = false
    public var category: String = ""
    public var startPaused: Bool = false
    public var speedLimit: Int64 = 0
    public var renameTemplate: String = ""
    public var after: AfterActions = AfterActions()

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .id) { id = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .name) { name = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .enabled) { enabled = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .hostContains) { hostContains = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .kind) { kind = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .extensions) { extensions = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .urlRegex) { urlRegex = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .minSizeMB) { minSizeMB = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .maxSizeMB) { maxSizeMB = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .folder) { folder = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .quality) { quality = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .container) { container = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .audioFormat) { audioFormat = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .subtitles) { subtitles = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .category) { category = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .startPaused) { startPaused = v }
        if let v = try c.decodeIfPresent(Int64.self, forKey: .speedLimit) { speedLimit = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .renameTemplate) { renameTemplate = v }
        if let v = try c.decodeIfPresent(AfterActions.self, forKey: .after) { after = v }
    }

    public var hasConditions: Bool {
        !hostContains.isEmpty || kind != "any" || !extensions.isEmpty || !urlRegex.isEmpty || minSizeMB > 0 || maxSizeMB > 0
    }

    /// What a candidate download looks like to the matcher.
    public struct Candidate: Sendable {
        public var url: String
        public var hosts: [String]
        public var kind: String
        public var ext: String
        public var size: Int64?
        public init(url: String, hosts: [String], kind: String, ext: String, size: Int64?) {
            self.url = url; self.hosts = hosts; self.kind = kind; self.ext = ext; self.size = size
        }
    }

    public func matches(_ c: Candidate) -> Bool {
        guard enabled, hasConditions else { return false }
        let h = hostContains.trimmingCharacters(in: .whitespaces).lowercased()
        if !h.isEmpty, !c.hosts.contains(where: { $0.lowercased().contains(h) }) { return false }
        if kind != "any", kind != c.kind { return false }
        let exts = extensions.lowercased().split(whereSeparator: { ", ;".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }
        if !exts.isEmpty, !exts.contains(c.ext.lowercased()) { return false }
        if !urlRegex.isEmpty {
            guard let re = try? NSRegularExpression(pattern: urlRegex, options: [.caseInsensitive]),
                  re.firstMatch(in: c.url, range: NSRange(c.url.startIndex..., in: c.url)) != nil else { return false }
        }
        if minSizeMB > 0 || maxSizeMB > 0 {
            guard let sz = c.size else { return false }
            let mb = Double(sz) / 1_048_576
            if minSizeMB > 0, mb < minSizeMB { return false }
            if maxSizeMB > 0, mb > maxSizeMB { return false }
        }
        return true
    }

    /// Ready-made examples shown in the "Add from preset" menu.
    public static var presets: [DownloadRule] {
        var yt = DownloadRule()
        yt.name = "YouTube → 1080p MP4 → YouTube folder"
        yt.hostContains = "youtu"
        yt.quality = "1080"; yt.container = "mp4"; yt.folder = "~/Downloads/YouTube"

        var sw = DownloadRule()
        sw.name = "Software (.dmg/.pkg) → Software folder"
        sw.extensions = "dmg, pkg"; sw.folder = "~/Downloads/Software"

        var music = DownloadRule()
        music.name = "YouTube Music → MP3"
        music.hostContains = "music.youtube.com"; music.audioFormat = "mp3"; music.folder = "~/Music/Downloads"

        var big = DownloadRule()
        big.name = "Big files (over 2 GB) → start paused"
        big.minSizeMB = 2048; big.startPaused = true

        var zip = DownloadRule()
        zip.name = "Archives → unzip, delete the archive"
        zip.extensions = "zip, tar.gz, tgz, rar, 7z"
        zip.after.unzip = true; zip.after.deleteArchive = true

        var pdf = DownloadRule()
        pdf.name = "PDFs → Documents, dated name"
        pdf.extensions = "pdf"; pdf.folder = "~/Documents/Downloads"; pdf.renameTemplate = "{date} {title}"
        return [yt, sw, music, big, zip, pdf]
    }
}

public enum AutoRules {
    public static func candidate(url: String, info: LinkInfo?, options: AddOptions) -> DownloadRule.Candidate {
        var hosts: [String] = []
        for s in [info?.site, Links.host(url), info?.finalURL.flatMap { Links.host($0) }] {
            if let s, !s.isEmpty, !hosts.contains(s) { hosts.append(s) }
        }
        let kind: String = options.kind?.rawValue ?? {
            switch info?.kind {
            case .torrent: return "torrent"
            case .media, .playlist: return options.video?.audioFormat != nil ? "audio" : "video"
            default: return options.video?.audioFormat != nil ? "audio" : "file"
            }
        }()
        let name = info?.filename ?? options.filename ?? URL(string: info?.finalURL ?? url)?.lastPathComponent ?? ""
        let lower = name.lowercased()
        // "tar.gz" style double extensions count as one extension.
        var ext = (lower as NSString).pathExtension
        for d in ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"] where lower.hasSuffix("." + d) { ext = d }
        return .init(url: url, hosts: hosts, kind: kind, ext: ext, size: info?.size)
    }

    public static func firstMatch(_ rules: [DownloadRule], _ c: DownloadRule.Candidate) -> DownloadRule? {
        rules.first { $0.matches(c) }
    }

    /// Applies the rule's actions to the add options.
    public static func apply(_ r: DownloadRule, to o: inout AddOptions, kind: String, settings s: AppSettings) {
        if !r.folder.isEmpty { o.folder = (r.folder as NSString).expandingTildeInPath }
        else if !r.category.isEmpty, let c = s.categories.first(where: { $0.name == r.category }) {
            o.folder = c.subfolder.isEmpty ? s.downloadFolder : (s.downloadFolder as NSString).appendingPathComponent(c.subfolder)
        }
        if r.startPaused { o.start = false }
        if r.speedLimit > 0 { o.speedLimit = r.speedLimit }
        let wantsVideo = !r.quality.isEmpty || !r.container.isEmpty || !r.audioFormat.isEmpty || r.subtitles
        if wantsVideo, kind == "video" || kind == "audio" {
            var v = o.video ?? VideoOptions()
            if o.video == nil {
                v.quality = s.defaultQuality; v.container = s.defaultContainer
                v.preciseCut = s.preciseClips; v.subtitleLanguages = s.subtitleLanguages
                v.sponsorBlock = s.sponsorBlock; v.subtitles = s.embedSubtitles
            }
            if !r.quality.isEmpty { v.quality = r.quality }
            if !r.container.isEmpty { v.container = r.container }
            if !r.audioFormat.isEmpty { v.audioFormat = r.audioFormat }
            if r.subtitles { v.subtitles = true }
            o.video = v
        }
    }
}
