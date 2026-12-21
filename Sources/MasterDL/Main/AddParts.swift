import AppKit
import MasterCore
import SwiftUI

// Small parts shared by the Add sheet and the clip editor.

/// Tick box with words.
struct AddCheck: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.isOn ? AnyShapeStyle(Tint.blue.fill) : AnyShapeStyle(Ink.soft))
                    .strokeBorder(c.isOn ? .clear : Ink.dim.opacity(0.65))
                    .frame(width: 17, height: 17)
                    .overlay {
                        if c.isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) }
                    }
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                c.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

/// One option line: dim label on the left, the control, and a plain explanation under it.
struct AddLine<Control: View>: View {
    var label: String
    var note = ""
    @ViewBuilder var control: Control
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(Type.body).foregroundStyle(Ink.dim).frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) { control }
                if !note.isEmpty { Text(note).font(Type.small).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// A `Choice` that keeps the most used options in view and puts the rest behind "More".
struct AddChoice: View {
    @Binding var selection: String
    /// In display order.
    var options: [(value: String, title: String)]
    var limit: Int

    private static let useful = ["best", "1080", "2160", "720", "480", "1440", "360", "4320", "240"]

    private var shown: [(value: String, title: String)] {
        guard options.count > limit else { return options }
        func rank(_ v: String) -> Int { v == selection ? -1 : Self.useful.firstIndex(of: v) ?? 99 }
        let keep = Set(options.map(\.value).sorted { rank($0) < rank($1) }.prefix(limit))
        return options.filter { keep.contains($0.value) }
    }

    var body: some View {
        let visible = shown
        let rest = options.filter { o in !visible.contains { $0.value == o.value } }
        HStack(spacing: 6) {
            Choice(selection: $selection, options: visible)
            if !rest.isEmpty {
                Menu("More") {
                    ForEach(rest, id: \.value) { o in Button(o.title) { selection = o.value } }
                }
                .menuStyle(.button).buttonStyle(.inkText).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More sizes")
            }
        }
    }
}

enum AddFormats {
    static let audio: [(value: String, title: String)] = [("mp3", "MP3"), ("m4a", "M4A"), ("opus", "Opus"), ("flac", "FLAC"), ("wav", "WAV")]
    static let container: [(value: String, title: String)] = [("mp4", "MP4"), ("mkv", "MKV"), ("webm", "WebM"), ("any", "Original")]
    private static let standard = [4320, 2160, 1440, 1080, 720, 480, 360, 240]

    /// "Hindi", "Spanish (Latin America)"; the code itself when macOS has no name for it.
    static func language(_ code: String) -> String { Locale(identifier: "en").localizedString(forIdentifier: code) ?? code }

    /// The original first; that one is what you get when nothing is chosen.
    static func languages(_ list: [AudioLanguage]) -> [(value: String, title: String)] {
        (list.contains(where: \.original) ? [] : [(value: "", title: "The usual one")]) + list.map { (value: $0.original ? "" : $0.code, title: language($0.code) + ($0.original ? " (original)" : "")) }
    }

    /// Roughly what a video takes, from the sizes the site gives. nil when it gives none.
    static func size(_ formats: [MediaFormat], quality: String, container: String, audioOnly: Bool) -> Int64? {
        let sound = formats.filter { $0.hasAudio && !$0.hasVideo }.compactMap(\.size).max()
        if audioOnly { return sound }
        let pictures = formats.filter { $0.hasVideo && $0.size != nil }
        let limit = Int(quality) ?? .max
        guard let h = pictures.compactMap(\.height).filter({ $0 <= limit }).max() ?? pictures.compactMap(\.height).min() else { return nil }
        var same = pictures.filter { $0.height == h }
        let h264 = same.filter { ($0.vcodec ?? "").hasPrefix("avc") }
        if container == "mp4", !h264.isEmpty { same = h264 }
        guard let best = same.max(by: { $0.size! < $1.size! }) else { return nil }
        return best.size! + (best.hasAudio ? 0 : sound ?? 0)
    }

    /// Site names as people know them.
    static func site(_ s: String) -> String { s == "Youtube" ? "YouTube" : s }

    static func name(_ q: Int) -> String { q >= 4320 ? "8K" : q >= 2160 ? "4K" : q >= 1440 ? "2K" : "\(q)p" }

    /// "Best" plus every standard size the video has. Unknown sizes (playlists) offer the whole range.
    static func qualities(_ heights: [Int], selected: String) -> [(value: String, title: String)] {
        let top = heights.max() ?? 0
        var list = heights.isEmpty ? standard.filter { (360...2160).contains($0) } : standard.filter { top >= $0 * 9 / 10 }
        if list.isEmpty { list = Array(heights.prefix(6)) }
        if let s = Int(selected), !list.contains(s) { list = (list + [s]).sorted(by: >) }
        return [(value: "best", title: "Best")] + list.map { (value: String($0), title: name($0)) }
    }
}

/// What went wrong with a link, in words a person can act on.
struct AddTrouble {
    var say: String
    var advice: String
    var needsSettings = false
    var settingsPage: SettingID = .cookies

    /// `adding`: the link is fine, but the download could not be created.
    init(_ raw: String, adding: Bool = false) {
        let l = raw.lowercased()
        func has(_ words: String...) -> Bool { words.contains { l.contains($0) } }
        let browser = SettingsStore.shared.current.cookiesBrowser
        if has("is not installed") {
            say = "A helper tool for videos is missing."
            advice = "Open Settings, choose \u{201C}Video and clips\u{201D}, and press \u{201C}Install\u{201D} next to yt-dlp. Then come back and try again."
            settingsPage = .ytdlp
            needsSettings = true
        } else if has("cookie"), has("could not", "failed to", "not permitted", "permission denied", "unsupported browser") {
            say = "The sign-in of \(browser.isEmpty ? "your browser" : browser.capitalized) could not be read."
            advice = "Open Settings, choose \u{201C}Video and clips\u{201D}, and pick another browser under \u{201C}Use my sign-in from\u{201D}. Safari only works after you allow Master Downloader in System Settings, Privacy & Security, Full Disk Access."
            needsSettings = true
        } else if has("sign in", "log in", "login", "logged in", "logged-in", "cookies", "private video", "members-only", "members only", "join this channel",
                      "age-restricted", "age restricted", "confirm your age", "not a bot", "registered users", "authentication required") {
            say = "This video needs you to be signed in."
            advice = browser.isEmpty
                ? "Sign in to the site in your browser first. Then open Settings, choose \u{201C}Video and clips\u{201D}, and pick that browser under \u{201C}Use my sign-in from\u{201D}. Come back and press \u{201C}Try again\u{201D}."
                : "Master Downloader uses your sign-in from \(browser.capitalized). Check that the video plays there. If you are signed in with another browser, pick it in Settings, \u{201C}Video and clips\u{201D}, \u{201C}Use my sign-in from\u{201D}."
            needsSettings = true
        } else if has("offline", "could not find the server", "hostname could not be found", "failed to resolve", "network is unreachable") {
            say = "The site could not be reached."
            advice = "Check your internet connection and the spelling of the link, then try again."
        } else if has("video unavailable", "has been removed", "not available", "no longer available") {
            say = "This video is not available."
            advice = "It may have been deleted, or it is blocked in your country. Open the link in your browser to check."
        } else if has("unsupported url", "no downloadable file", "no video") {
            say = "No file or video was found on this page."
            advice = "Copy the link of the file or the video itself, not of the page around it."
        } else if has("http 404", "http error 404") {
            say = "The site says this file does not exist."
            advice = "The link may be old or cut off. Copy it again from the page."
        } else if has("http 403", "http error 403") {
            say = "The site refused this link."
            advice = "It may have expired. Open the page again and copy a fresh link."
        } else {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = s.range(of: "; please report") { s = String(s[..<r.lowerBound]) }
            say = s.isEmpty ? "This link could not be read." : s
            advice = adding ? "Nothing was added. Change your choices or try again."
                : "Open the link in your browser to check that it works, then try again."
        }
    }
}

/// The message, what to do, and the buttons that do it.
struct AddTroubleView: View {
    var raw: String
    var adding = false
    var retry: (() -> Void)?
    @State private var details = false

    var body: some View {
        let t = AddTrouble(raw, adding: adding)
        VStack(alignment: .leading, spacing: 7) {
            Text(t.say).font(Type.heading).foregroundStyle(Ink.bad).fixedSize(horizontal: false, vertical: true)
            Text(t.advice).font(Type.body).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                if t.needsSettings {
                    Button("Open Settings") { SettingsNav.shared.go(t.settingsPage); SettingsOpener.show() }.buttonStyle(.inkSoft)
                }
                if let retry { Button("Try again", action: retry).buttonStyle(.inkSoft) }
                if t.say != raw { Button(details ? "Hide details" : "Show details") { details.toggle() }.buttonStyle(.inkText) }
            }
            if details { CopyBox(text: raw) }
        }
    }
}
