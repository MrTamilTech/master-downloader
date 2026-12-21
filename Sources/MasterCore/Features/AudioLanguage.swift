import Foundation

/// A video with several spoken languages (dubbed by the maker or the site).
public struct AudioLanguage: Hashable, Sendable {
    /// As yt-dlp names it: "en", "hi", "es-419".
    public var code: String
    public var original: Bool

    /// Every language the video has sound in, the original first, then by code.
    public static func list(_ formats: [MediaFormat]) -> [AudioLanguage] {
        var best: [String: Int] = [:]
        for f in formats where f.hasAudio {
            guard let l = safe(f.language) else { continue }
            let marked = f.note?.lowercased().contains("original") == true ? 10 : f.languagePreference ?? 0
            best[l] = max(best[l] ?? .min, marked)
        }
        let original = best.filter { $0.value > 0 }.max { $0.value < $1.value }?.key
        return best.keys.sorted { ($0 == original ? 0 : 1, $0) < ($1 == original ? 0 : 1, $1) }.map { AudioLanguage(code: $0, original: $0 == original) }
    }

    /// The code, if it is one. It becomes part of a yt-dlp format filter and a file name.
    static func safe(_ s: String?) -> String? {
        guard let s, (2...20).contains(s.count), s != "und", s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }), s.first != "-" else { return nil }
        return s
    }
}
