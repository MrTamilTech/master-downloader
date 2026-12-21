import Foundation

public struct ScheduleWindow: Codable, Hashable, Sendable {
    public var enabled: Bool = false
    /// Minutes after midnight.
    public var startMinute: Int = 1 * 60
    public var stopMinute: Int = 7 * 60
    /// "none", "sleep", "shutdown", "quit"
    public var whenDone: String = "none"
    public init() {}

    public func allows(_ date: Date = Date()) -> Bool {
        guard enabled else { return true }
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if startMinute <= stopMinute { return m >= startMinute && m < stopMinute }
        return m >= startMinute || m < stopMinute
    }
}

public struct CategoryRule: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var symbol: String
    public var extensions: [String]
    /// Subfolder under the download folder; empty = the folder itself.
    public var subfolder: String
}

public struct AppSettings: Codable, Sendable {
    // General
    public var downloadFolder: String = Paths.defaultDownloads.path
    public var sortIntoCategoryFolders: Bool = true
    public var maxConcurrentDownloads: Int = 4
    public var globalSpeedLimit: Int64 = 0          // bytes/s, 0 = unlimited
    public var askWhereToSave: Bool = false
    public var duplicateAction: String = "rename"    // rename (keep both) or overwrite; older files may say "ask", which means rename
    public var openWhenDone: Bool = false
    public var revealWhenDone: Bool = false
    public var launchAtLogin: Bool = false
    public var showDockIcon: Bool = true
    /// Look on GitHub once a day whether there is a newer version. Only tells, never installs.
    public var checkForUpdates: Bool = true
    /// The new version whose notice was closed; the next one is told again.
    public var updateSeen: String = ""
    public var categories: [CategoryRule] = AppSettings.defaultCategories

    // File engine
    public var streamsPerNetwork: Int = 8
    public var maxStreamsPerDownload: Int = 32
    public var minSplitSize: Int64 = 1 << 20
    public var hedging: Bool = true
    public var retryLimit: Int = 8
    public var userAgent: String = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
    public var verifyChecksums: Bool = true

    // Networks: interface name → enabled. Missing = enabled.
    public var networkEnabled: [String: Bool] = [:]
    /// Per-interface speed cap in bytes/s (0 = none).
    public var networkLimit: [String: Int64] = [:]
    public var multiNetwork: Bool = true

    // Torrent
    public var torrentPort: Int = 6881
    public var torrentDHT: Bool = true
    public var torrentLSD: Bool = true
    public var torrentUPnP: Bool = true
    public var torrentEncryption: Bool = true
    public var torrentUploadLimit: Int64 = 0
    public var torrentDownloadLimit: Int64 = 0
    public var torrentSeedRatio: Double = 1.0
    public var torrentSeedMinutes: Int = 0
    public var torrentStopSeedingWhenDone: Bool = false
    public var torrentAskFiles: Bool = true
    public var torrentMultiNetwork: Bool = true

    // Video
    public var defaultQuality: String = "1080"
    public var defaultContainer: String = "mp4"
    public var defaultAudioFormat: String = "mp3"
    public var preciseClips: Bool = true
    public var embedSubtitles: Bool = false
    public var subtitleLanguages: String = "en.*"
    public var sponsorBlock: Bool = false
    public var cookiesBrowser: String = ""           // "" = none
    public var concurrentFragments: Int = 8
    public var autoUpdateYtdlp: Bool = true
    public var filenameTemplate: String = "%(title).180B [%(id)s].%(ext)s"

    // Copied links, corner card & menu bar panel
    public var watchClipboard: Bool = true
    public var clipboardAutoStart: Bool = false
    public var clipboardHistory: Bool = true
    public var clipboardHistoryLimit: Int = 200
    public var linkCardEnabled: Bool = true
    public var menuBarShowsProgress: Bool = true
    public var panelOpensOnHover: Bool = false
    public var linkCardSeconds: Double = 8
    public var linkCardCorner: String = "bottomRight"     // bottomRight, bottomLeft, topRight, topLeft
    public var sounds: Bool = true
    public var quietDuringCalls: Bool = true
    public var haptics: Bool = true

    // Appearance
    public var accent: String = "yellow"     // marker colour: yellow, lime, mint, sky, peach, lilac
    /// Progress bars take the colour of the kind of file; off = the marker colour for all.
    public var colourByType: Bool = true
    public var theme: String = "system"      // system, light, dark
    public var compactRows: Bool = false

    // Schedule
    public var schedule: ScheduleWindow = ScheduleWindow()

    // API / MCP / extension
    public var apiPort: Int = 47913
    public var interceptBrowserDownloads: Bool = true
    public var interceptMinSizeMB: Int = 1

    // ===== engine & networks =====
    public var proxyURL: String = ""                      // "", "http://host:port", "socks5://host:port"
    public var networkDataCapGB: [String: Double] = [:]   // interface → monthly cap in GB (missing/0 = none)
    public var networkCapResetDay: Int = 1
    public var batteryMode: Bool = false                  // slow down when on battery
    public var batterySpeedLimit: Int64 = 2 << 20
    // ===== end engine =====

    // ===== torrents =====
    public var torrentBlocklistURL: String = ""
    public var torrentStreamPlayer: String = "auto"       // auto, iina, vlc, quicktime
    public var torrentEncryptionMode: String = "prefer"   // prefer, require, off (torrentEncryption=false still means off)
    public var torrentSearchSources: [TorznabSource] = [] // Torznab / Jackett / Prowlarr, none by default
    // ===== end torrents =====

    // ===== video =====
    public var splitByChapters: Bool = false
    public var translateSubtitlesTo: String = ""          // "" = off, e.g. "ta"
    public var autoTranscribe: Bool = false
    public var whisperModel: String = ""                  // path to a ggml model; "" = auto
    // ===== end video =====

    // ===== automation =====
    public var renameTemplate: String = ""                // "" = off, e.g. "{title}-{date}-{quality}"
    public var afterDownloadUnzip: Bool = false
    public var afterDownloadScript: String = ""
    public var afterDownloadActions: AfterActions = AfterActions()   // copy/move/iCloud/AirDrop/cloud/delete-archive (unzip + script are above)
    public var rules: [DownloadRule] = []
    // ===== end automation =====

    // ===== remote =====
    public var remoteEnabled: Bool = false
    public var remotePort: Int = 47914
    public var remoteToken: String = ""
    // ===== end remote =====

    // ===== editors =====
    public var resolveImportOnDone: Bool = false
    // ===== end editors =====

    // ===== panel & UI =====
    public var panelSize: String = "small"                // small, medium
    public var panelOpenDelay: Double = 0.2
    public var shelfAutoClearDays: Int = 0
    public var language: String = "system"                // system, en, ta
    public var hotkeys: [String: String] = [:]
    public var eventSounds: [String: String] = [:]
    // ===== end panel & UI =====

    public init() {}

    public static let defaultCategories: [CategoryRule] = [
        CategoryRule(name: "Videos", symbol: "film", extensions: ["mp4", "mkv", "webm", "mov", "avi", "m4v", "flv", "wmv", "ts", "m3u8"], subfolder: "Videos"),
        CategoryRule(name: "Music", symbol: "music.note", extensions: ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "alac"], subfolder: "Music"),
        CategoryRule(name: "Software", symbol: "shippingbox", extensions: ["dmg", "pkg", "app", "exe", "msi", "iso", "img", "apk", "ipa", "deb", "rpm"], subfolder: "Software"),
        CategoryRule(name: "Archives", symbol: "doc.zipper", extensions: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"], subfolder: "Archives"),
        CategoryRule(name: "Documents", symbol: "doc.text", extensions: ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "epub", "csv", "md", "pages", "key", "numbers"], subfolder: "Documents"),
        CategoryRule(name: "Images", symbol: "photo", extensions: ["jpg", "jpeg", "png", "gif", "webp", "heic", "svg", "tiff", "bmp", "raw", "psd"], subfolder: "Images"),
        CategoryRule(name: "Torrents", symbol: "arrow.triangle.branch", extensions: [], subfolder: "Torrents"),
    ]

    public func category(forFilename name: String, kind: JobKind) -> CategoryRule? {
        if kind == .torrent { return categories.first { $0.name == "Torrents" } }
        if kind == .audio { return categories.first { $0.name == "Music" } }
        if kind == .video { return categories.first { $0.name == "Videos" } }
        let ext = (name as NSString).pathExtension.lowercased()
        return categories.first { $0.extensions.contains(ext) }
    }

    public func folder(for category: CategoryRule?) -> String {
        guard sortIntoCategoryFolders, let c = category, !c.subfolder.isEmpty else { return downloadFolder }
        return (downloadFolder as NSString).appendingPathComponent(c.subfolder)
    }

    public func isNetworkEnabled(_ name: String) -> Bool { networkEnabled[name] ?? true }
}

extension AppSettings {
    /// Reads a settings file, also one written by version 2, whose names for a few settings were different.
    public static func read(_ data: Data) -> AppSettings? {
        guard var o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        for (old, new) in ["notchEnabled": "linkCardEnabled", "notchShowProgress": "menuBarShowsProgress",
                           "notchLinkCardSeconds": "linkCardSeconds", "notchSize": "panelSize"] {
            if o[new] == nil, let v = o[old] { o[new] = v }
        }
        if var h = o["hotkeys"] as? [String: Any], let v = h.removeValue(forKey: "toggleNotch") {
            if h["togglePanel"] == nil { h["togglePanel"] = v }
            o["hotkeys"] = h
        }
        if let a = o["accent"] as? String, !markerColours.contains(a) { o["accent"] = markerColours[0] }
        if o["duplicateAction"] as? String == "ask" { o["duplicateAction"] = "rename" }
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        return JSONMerge.decode(AppSettings.self, from: d, defaults: AppSettings())
    }

    /// Highlighter colours; the first is the app's own.
    public static let markerColours = ["yellow", "lime", "mint", "sky", "peach", "lilac"]
}

public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore()
    private let lock = NSLock()
    private var value: AppSettings

    private init() {
        value = (try? Data(contentsOf: Paths.settingsFile)).flatMap(AppSettings.read) ?? AppSettings()
    }

    public var current: AppSettings {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    public func update(_ change: (inout AppSettings) -> Void) {
        lock.lock()
        change(&value)
        let snapshot = value
        lock.unlock()
        save(snapshot)
    }

    public func replace(_ s: AppSettings) {
        lock.lock(); value = s; lock.unlock()
        save(s)
    }

    private func save(_ s: AppSettings) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: Paths.settingsFile, options: .atomic) }
    }
}
