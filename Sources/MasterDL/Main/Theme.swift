import MasterCore
import SwiftUI

extension Color {
    /// A colour that follows light and dark mode.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}

/// Every colour in the app. Flat surfaces only: no materials, gradients or glows.
enum Ink {
    static let bg = Color(light: 0xFFFFFF, dark: 0x17181A)
    static let text = Color(light: 0x131416, dark: 0xF1F2F3)
    static let dim = Color(light: 0x5F636A, dark: 0x9A9FA7)
    static let line = Color(light: 0xE3E5E8, dark: 0x2E3034)
    static let soft = Color(light: 0xF3F4F6, dark: 0x222427)
    static let softer = Color(light: 0xE9EBEE, dark: 0x2C2F33)   // hover / pressed on soft
    static let bad = Color(light: 0xC22F2F, dark: 0xFF8A80)
    /// Text on top of a marker stroke: always dark, in both modes.
    static let onMark = Color(light: 0x131416, dark: 0x131416)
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
