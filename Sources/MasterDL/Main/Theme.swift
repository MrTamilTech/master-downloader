import MasterCore
import SwiftUI

extension Color {
    /// A colour that follows light and dark mode.
    init(light: UInt32, dark: UInt32, _ lightAlpha: Double = 1, _ darkAlpha: Double = 1) {
        self.init(nsColor: NSColor(name: nil) { a in
            let night = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: night ? dark : light, night ? darkAlpha : lightAlpha)
        })
    }
}

extension NSColor {
    convenience init(hex v: UInt32, _ alpha: Double = 1) {
        self.init(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
    }
}

/// The quiet colours: words, glass and lines. The loud ones are in `Tint`.
enum Ink {
    static let bg = Color(light: 0xEDF1FF, dark: 0x12142B)                  // solid, under everything
    static let text = Color(light: 0x14172A, dark: 0xF5F6FF)
    static let dim = Color(light: 0x484D65, dark: 0xB6BBD8)
    static let line = Color(light: 0x14172A, dark: 0xFFFFFF, 0.10, 0.12)
    static let card = Color(light: 0xFFFFFF, dark: 0xFFFFFF, 0.60, 0.085)   // one thing of its own: a download, a setting
    static let soft = Color(light: 0xFFFFFF, dark: 0xFFFFFF, 0.58, 0.10)    // fields and quiet buttons
    static let softer = Color(light: 0x14172A, dark: 0xFFFFFF, 0.10, 0.17)  // grooves, hover, pressed
    static let raise = Color(light: 0xFFFFFF, dark: 0xFFFFFF, 0.92, 0.20)   // the chosen one in a groove
    static let bad = Color(light: 0xB80D30, dark: 0xFF8A9B)
    /// Text on top of a marker stroke: always dark, in both modes.
    static let onMark = Color(light: 0x14172A, dark: 0x14172A)
}

/// A pair of colours that make a gradient, its glow, and words that can be read on glass.
struct Tint: Equatable {
    var a: UInt32, b: UInt32
    var word: UInt32, wordDark: UInt32

    static let blue = Tint(a: 0x175CFF, b: 0x1BA9FF, word: 0x1150DD, wordDark: 0x8ABEFF)
    static let red = Tint(a: 0xF0183F, b: 0xFF5A4D, word: 0xC20C32, wordDark: 0xFF8A9B)
    static let amber = Tint(a: 0xF07800, b: 0xFFB300, word: 0x924600, wordDark: 0xFFC061)
    static let green = Tint(a: 0x009F62, b: 0x25CF74, word: 0x006B41, wordDark: 0x5BE6A4)
    static let pink = Tint(a: 0xFF3D7F, b: 0xFF8A3D, word: 0xC20C4E, wordDark: 0xFF8FB4)
    static let purple = Tint(a: 0x8A4DFF, b: 0xE052FF, word: 0x6A2BE0, wordDark: 0xCBA8FF)
    static let sky = Tint(a: 0x1F7BFF, b: 0x19C8FF, word: 0x1150DD, wordDark: 0x8ABEFF)
    static let gold = Tint(a: 0xFF9500, b: 0xFFD02E, word: 0x924600, wordDark: 0xFFC061)
    static let leaf = Tint(a: 0x00B77A, b: 0x7BE03A, word: 0x006B41, wordDark: 0x5BE6A4)
    static let teal = Tint(a: 0x00A3B8, b: 0x36E0D0, word: 0x006374, wordDark: 0x5FE3E0)

    var fill: LinearGradient { LinearGradient(colors: [Color(nsColor: NSColor(hex: a)), Color(nsColor: NSColor(hex: b))], startPoint: .topLeading, endPoint: .bottomTrailing) }
    var glow: Color { Color(nsColor: NSColor(hex: a)) }
    var words: Color { Color(light: word, dark: wordDark) }
}

/// What a download is, as a picture and a colour.
enum FileLook: String, CaseIterable, Identifiable {
    case video, audio, picture, app, archive, torrent, document, other
    var id: String { rawValue }

    private static let kinds: [String: FileLook] = {
        var d: [String: FileLook] = [:]
        for (l, e) in [
            (video, "mp4 mkv mov webm avi m4v ts flv wmv mpg mpeg"), (audio, "mp3 m4a flac wav aac ogg opus aiff wma"),
            (picture, "jpg jpeg png gif webp heic svg tif tiff bmp psd raw"), (app, "dmg pkg iso img exe msi app apk ipa deb rpm appimage xip"),
            (archive, "zip rar 7z tar gz xz bz2 tgz zst"), (document, "pdf doc docx xls xlsx ppt pptx txt md csv epub rtf srt json html key pages numbers"),
        ] { for x in e.split(separator: " ") { d[String(x)] = l } }
        return d
    }()

    init(_ j: Job) {
        switch j.kind {
        case .torrent: self = .torrent
        case .audio: self = .audio
        case .video: self = j.video?.audioFormat != nil ? .audio : .video
        case .file:
            self.init(name: j.outputPath ?? j.filename ?? j.title)
        }
    }

    init(name: String) { self = Self.kinds[(name as NSString).pathExtension.lowercased()] ?? .other }

    var title: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .picture: "Pictures"
        case .app: "Apps"
        case .archive: "Archives"
        case .torrent: "Torrents"
        case .document: "Documents"
        case .other: "Other files"
        }
    }

    var one: String {
        switch self {
        case .picture: "Picture"
        case .app: "App"
        case .archive: "Archive"
        case .torrent: "Torrent"
        case .document: "Document"
        case .other: "File"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .video: "play.fill"
        case .audio: "music.note"
        case .picture: "photo"
        case .app: "opticaldisc"
        case .archive: "shippingbox"
        case .torrent: "point.3.connected.trianglepath.dotted"
        case .document: "doc.text"
        case .other: "doc"
        }
    }

    var tint: Tint {
        switch self {
        case .video: .pink
        case .audio: .purple
        case .picture, .document: .teal
        case .app, .other: .sky
        case .archive: .gold
        case .torrent: .leaf
        }
    }
}

enum Theme {
    /// The highlighter colours people can choose from. Yellow is the app's own.
    static let accents = AppSettings.markerColours

    static func accent(_ name: String) -> Color {
        switch name {
        case "lime": Color(light: 0xD3EE5B, dark: 0xCBE64F)
        case "mint": Color(light: 0xA5ECC4, dark: 0x7FD9A8)
        case "sky": Color(light: 0xA9DCFF, dark: 0x86C8F5)
        case "peach": Color(light: 0xFFC79E, dark: 0xF7B381)
        case "lilac": Color(light: 0xD9C6FF, dark: 0xC3AAF5)
        default: Color(light: 0xFFD93B, dark: 0xFFD93B)
        }
    }

    /// Colours of a download's progress bar: by the kind of file, or the one colour the person chose.
    static func bar(_ look: FileLook) -> Tint {
        let s = SettingsStore.shared.current
        guard !s.colourByType else { return look.tint }
        return switch s.accent {
        case "lime": Tint(a: 0x7CB518, b: 0xD3EE5B, word: 0, wordDark: 0)
        case "mint": .green
        case "sky": .sky
        case "peach": Tint(a: 0xFF7A3D, b: 0xFFC79E, word: 0, wordDark: 0)
        case "lilac": .purple
        default: .gold
        }
    }

    /// One strong colour per network, for its dot and its share.
    static let networks: [Color] = [Tint.sky, .leaf, .gold, .purple, .pink].map(\.glow)

    /// The chosen marker colour.
    static var mark: Color { accent(SettingsStore.shared.current.accent) }

    /// Marker colours for the networks of one download, in order (first = the main marker).
    static func marks(_ count: Int) -> [Color] {
        let own = SettingsStore.shared.current.accent
        let first = accents.contains(own) ? own : "yellow"
        let order = [first] + ["mint", "sky", "peach", "lilac", "lime", "yellow"].filter { $0 != first }
        return (0..<max(0, count)).map { accent(order[$0 % order.count]) }
    }

    static func icon(for job: Job) -> String {
        switch job.kind {
        case .torrent: return "arrow.triangle.branch"
        case .audio: return "music.note"
        case .video: return job.video?.isClip == true ? "scissors" : "play.rectangle"
        case .file: return "doc"
        }
    }
}
