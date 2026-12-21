import AppKit
import AVFoundation
import Combine
import MasterCore
import SwiftUI

/// One part of the video to save.
struct ClipSegment: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double
    var label: String = ""
    var length: Double { max(0, end - start) }
}

/// A time typed into a field and not confirmed yet. It belongs to one end of one clip.
struct ClipDraft: Equatable {
    enum Edge { case start, end }
    var clip: UUID
    var edge: Edge
    var time: Double
}

/// The playhead lives on its own, so playing redraws only the playhead and the clock.
@MainActor
final class ClipPlayhead: ObservableObject {
    @Published var time: Double = 0
}

@MainActor
final class ClipModel: ObservableObject {
    let url: String
    let requestedStart: Double?
    let playhead = ClipPlayhead()
    @Published var title: String?
    @Published var info: LinkInfo?
    @Published var loading = true
    @Published var error: String?
    @Published var addError: String?
    @Published var player: AVPlayer?
    @Published var previewReady = false
    @Published var previewFailed = false
    @Published var duration: Double = 0
    @Published var playing = false
    @Published var loop = true
    @Published var thumbs: [CGImage] = []
    @Published var audioOnly = false
    @Published var quality = SettingsStore.shared.current.defaultQuality
    @Published var audioFormat = SettingsStore.shared.current.defaultAudioFormat
    /// "" = the original sound.
    @Published var audioLanguage = ""
    @Published var precise = SettingsStore.shared.current.preciseClips
    @Published var adding = false
    @Published var clips: [ClipSegment] = []
    @Published var selected: UUID?
    @Published var splitChapters = SettingsStore.shared.current.splitByChapters
    @Published var chapterPicks: Set<Int> = []
    /// Taken over before anything else happens to the clips; dropped when that end is set another way.
    @Published private(set) var draft: ClipDraft?
    /// Goes up when an end was set from outside its field, so the field shows the real time again.
    @Published private(set) var edits = 0
    /// Closes the window (set by ClipWindow).
    var close: () -> Void = {}

    /// The first clip is only a suggestion until the person changes it.
    private var untouched = true
    private var observer: Any?
    private var statusWatch: AnyCancellable?
    private var work: [Task<Void, Never>] = []
    private var ended = false
    private var seeking = false
    private var seekNext: Double?
    private var lastTick = 0.0
    private var endWatch: NSObjectProtocol?
    private var playAfterSeek = false
    /// The video played to its very end and stopped there.
    private var atEnd = false

    init(url: String, startAt: Double?, title: String?, info: LinkInfo?) {
        self.url = url
        self.requestedStart = startAt
        self.title = title
        self.info = info
    }

    var current: Double { playhead.time }
    var index: Int? { clips.firstIndex { $0.id == selected } }
    var clip: ClipSegment? { index.map { clips[$0] } }
    func name(_ i: Int) -> String { "Clip \(i + 1)" }

    // MARK: loading

    func start() {
        guard !ended else { return }
        work.append(Task { [weak self] in await self?.load() })
    }

    func retry() {
        freePlayer()
        info = nil
        start()
    }

    func load() async {
        loading = true
        error = nil
        do {
            let i: LinkInfo
            if let existing = info { i = existing } else { i = try await LinkResolver.resolve(url) }
            guard !ended else { return }
            show(i)
            if canClip, let p = i.previewURL, let u = URL(string: p) { await openPreview(u, headers: i.previewHeaders ?? [:]) }
            guard !ended else { return }
            if canClip, clips.isEmpty { firstClip() }
        } catch {
            guard !ended else { return }
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    func show(_ i: LinkInfo) {
        info = i
        title = i.title ?? title
        duration = i.duration ?? 0
        if let q = i.qualities.first, let want = Int(quality), q < want { quality = "best" }
    }

    func firstClip() {
        let asked = max(0, requestedStart ?? 0)
        let s = duration > 0 ? min(asked, max(0, duration - 1)) : asked
        let c = ClipSegment(start: s, end: duration > 0 ? min(duration, s + 30) : s + 30)
        clips = [c]
        selected = c.id
        untouched = true
        seek(c.start)
    }

    /// Links that are not one finished video say so instead of offering a timeline.
    var cannotClip: (say: String, advice: String)? {
        guard let info else { return nil }
        switch info.kind {
        case .playlist: return ("This link is a playlist.", "To cut a clip, open one of its videos and copy that link. To save whole videos, add the playlist instead.")
        case .torrent: return ("This link is a torrent.", "Clips can only be cut from videos on a website. You can download the whole torrent instead.")
        default: return info.isLive ? ("This video is live right now.", "Clips can be cut after the stream has ended. You can record it from now on instead.") : nil
        }
    }
    var canClip: Bool { info != nil && cannotClip == nil }

    private func openPreview(_ u: URL, headers: [String: String]) async {
        let asset = AVURLAsset(url: u, options: headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredMaximumResolution = CGSize(width: 1280, height: 720)   // a preview needs no 4K
        let pl = AVPlayer(playerItem: item)
        previewReady = false
        previewFailed = false
        player = pl
        statusWatch = item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] s in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { return }
                if s == .readyToPlay { self.previewReady = true }
                if s == .failed { self.freePlayer(); self.previewFailed = true }
            }
        }
        observer = pl.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        // A clip that ends with the video never reaches its end while playing: the player stops first.
        endWatch = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        if duration <= 0, let d = try? await asset.load(.duration).seconds, d.isFinite, !ended { duration = d }
        guard !ended, player === pl else { return }
        work.append(Task { [weak self] in await self?.makeThumbnails(asset) })
    }

    /// 14 small frames for the timeline, for finding your way.
    private func makeThumbnails(_ asset: AVAsset) async {
        guard duration > 0 else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 90)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        let n = 14, length = duration
        var out: [CGImage] = []
        for k in 0..<n {
            let t = CMTime(seconds: length * (Double(k) + 0.5) / Double(n), preferredTimescale: 600)
            guard !Task.isCancelled, let (cg, _) = try? await gen.image(at: t), !Task.isCancelled, !ended else { return }
            out.append(Self.grey(cg))
        }
        thumbs = out
    }

    private static func grey(_ i: CGImage) -> CGImage {
        guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return i }
        c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return c.makeImage() ?? i
    }

    // MARK: playing

    private func tick(_ t: Double) {
        let now = (player?.rate ?? 0) > 0
        if playing != now { playing = now }
        guard now, t.isFinite, !seeking else { return }
        let before = lastTick
        lastTick = t
        playhead.time = t
        // Loop only when the playhead runs over the end, so you can also play outside the clip.
        if loop, let c = clip, c.length > 0.2, before >= c.start - 0.1, before < c.end, t >= c.end - 0.02 { seek(c.start) }
    }

    private func reachedEnd() {
        guard player != nil else { return }
        if loop, let c = clip, c.length > 0.2, lastTick >= c.start - 0.1, lastTick <= c.end + 0.1 {
            playAfterSeek = true
            seek(c.start)
        } else {
            playing = false
            atEnd = true
        }
    }

    func seek(_ t: Double) {
        atEnd = false
        let c = max(0, duration > 0 ? min(t, duration) : t)
        playhead.time = c
        lastTick = c
        guard player != nil else { return }
        // While dragging, finish one seek before starting the next.
        if seeking { seekNext = c } else { run(seekTo: c) }
    }

    private func run(seekTo t: Double) {
        guard let p = player else { seeking = false; return }
        seeking = true
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let n = self.seekNext { self.seekNext = nil; self.run(seekTo: n); return }
                    self.seeking = false
                    if self.playAfterSeek { self.playAfterSeek = false; self.player?.play(); self.playing = true }
                }
            }
        }
    }

    func togglePlay() {
        guard let p = player else { return }
        playAfterSeek = false
        if p.rate > 0 { p.pause() } else {
            if loop, let c = clip, abs(current - c.end) < 0.06 { seek(c.start) }
            else if atEnd || (duration > 0 && current >= duration - 0.05) { seek(clip?.start ?? 0) }
            p.play()
        }
        playing = p.rate > 0
    }

    func pause() { playAfterSeek = false; player?.pause(); playing = false }
    func nudge(_ d: Double) { seek(current + d) }

    // MARK: editing

    // MARK: typed times

    /// What is being typed into a field of the chosen clip; nil when it is not a time, or not a new one.
    func type(_ time: Double?, _ edge: ClipDraft.Edge) {
        if let time, let id = selected { draft = ClipDraft(clip: id, edge: edge, time: time) }
        else if draft?.edge == edge { draft = nil }
    }

    /// Puts a typed time on the clip it was typed for.
    func commitDraft() {
        guard let d = draft else { return }
        draft = nil
        guard clips.contains(where: { $0.id == d.clip }) else { return }
        let chosen = selected
        selected = d.clip
        if d.edge == .start { setStart(d.time) } else { setEnd(d.time) }
        selected = chosen
    }

    /// One end is being set by a button, key or drag: its typed time is void, a typed time for the other end counts first.
    private func settle(_ edge: ClipDraft.Edge) {
        if draft?.edge == edge { draft = nil } else { commitDraft() }
        edits += 1
    }

    private func change(_ edit: (inout ClipSegment) -> Void) {
        guard let i = index else { return }
        untouched = false
        edit(&clips[i])
    }

    /// Start here. Past the clip's end, the whole clip moves here.
    func setStart(_ t: Double) {
        guard canClip else { return }
        settle(.start)
        guard let c = clip else { addClip(at: t); return }
        let top = duration > 0 ? duration : .infinity
        let s = max(0, min(t, top - 0.1))
        change { $0.start = s; if s > c.end - 0.1 { $0.end = min(top, s + max(0.1, c.length)) } }
    }

    /// End here. Before the clip's start, the whole clip moves here.
    func setEnd(_ t: Double) {
        guard canClip else { return }
        settle(.end)
        guard let c = clip else { addClip(at: max(0, t - 30)); return }
        let e = max(0.1, duration > 0 ? min(t, duration) : t)
        change { $0.end = e; if e < c.start + 0.1 { $0.start = max(0, e - max(0.1, c.length)) } }
    }

    /// Dragging one end: it stops just before the other.
    func drag(start t: Double) { settle(.start); change { $0.start = max(0, min(t, $0.end - 0.1)) }; if let c = clip { seek(c.start) } }
    func drag(end t: Double) { settle(.end); change { $0.end = max($0.start + 0.1, duration > 0 ? min(t, duration) : t) }; if let c = clip { seek(c.end) } }

    func rename(_ s: String) { change { $0.label = s } }

    func select(_ id: UUID, jump: Bool = true) {
        commitDraft()
        selected = id
        if jump, let c = clip { seek(c.start) }
    }

    /// A new clip at the playhead; right after the clip under the playhead if there is one.
    func addClip(at t: Double? = nil) {
        guard canClip else { return }
        commitDraft()
        var s = t ?? current
        if t == nil, let last = clips.filter({ $0.start <= s && s < $0.end }).max(by: { $0.end < $1.end }) { s = last.end }
        if duration > 0 { s = min(s, max(0, duration - 1)) }
        let c = ClipSegment(start: s, end: duration > 0 ? min(duration, s + 30) : s + 30)
        untouched = false
        clips.append(c)
        selected = c.id
        seek(s)
        Sounds.haptic()
    }

    func removeSelected() {
        commitDraft()
        guard let i = index else { return }
        untouched = false
        clips.remove(at: i)
        selected = clips.isEmpty ? nil : clips[min(i, clips.count - 1)].id
    }

    func removeAll() { draft = nil; untouched = false; clips = []; selected = nil }

    /// One chapter sets the chosen clip; several become one clip each, named after the chapter.
    func useChapters(_ picks: [Chapter]) {
        guard let first = picks.first else { return }
        commitDraft()
        edits += 1
        if picks.count == 1, index != nil {
            let titles = Set(info?.chapters.map(\.title) ?? [])
            // A name that came from another chapter follows along; a typed one stays.
            change { $0.start = first.start; $0.end = first.end; if titles.contains($0.label) { $0.label = first.title } }
            seek(first.start)
            return
        }
        if untouched { clips = [] }
        let new = picks.map { ClipSegment(start: $0.start, end: $0.end, label: $0.title) }
        clips += new
        untouched = false
        selected = new.first?.id
        seek(first.start)
    }

    var usable: [ClipSegment] { clips.filter { $0.length >= 0.2 } }
    var canDownload: Bool { canClip && !adding }

    // MARK: ending

    private func freePlayer() {
        statusWatch = nil
        if let o = observer { player?.removeTimeObserver(o) }
        observer = nil
        if let e = endWatch { NotificationCenter.default.removeObserver(e) }
        endWatch = nil
        playAfterSeek = false
        atEnd = false
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playing = false
        previewReady = false
        seeking = false
        seekNext = nil
    }

    func teardown() {
        ended = true
        work.forEach { $0.cancel() }
        work = []
        draft = nil
        freePlayer()
        thumbs = []
        close = {}
    }

    func download(full: Bool) async {
        commitDraft()
        guard canDownload, full || !usable.isEmpty else { return }
        adding = true
        addError = nil
        defer { adding = false }
        var o = AddOptions()
        o.info = info
        o.source = .manual
        o.allowDuplicate = true
        var v = VideoOptions()
        let s = SettingsStore.shared.current
        v.quality = quality
        if !audioLanguage.isEmpty { v.audioLanguage = audioLanguage }
        v.container = s.defaultContainer
        v.preciseCut = precise
        v.subtitles = s.embedSubtitles
        v.subtitleLanguages = s.subtitleLanguages
        let parts = usable
        if full {
            v.sponsorBlock = s.sponsorBlock
            if !(info?.chapters.isEmpty ?? true) { v.splitChapters = splitChapters }
        } else if parts.count == 1, let c = parts.first, c.label.trimmingCharacters(in: .whitespaces).isEmpty {
            v.clipStart = c.start
            v.clipEnd = c.end
        } else {
            v.clips = parts.map { c in
                let l = c.label.trimmingCharacters(in: .whitespaces)
                return ClipRange(start: c.start, end: c.end, label: l.isEmpty ? nil : l)
            }
        }
        if audioOnly { v.audioFormat = audioFormat; o.kind = .audio } else { o.kind = .video }
        o.video = v
        do {
            let j = try await DownloadManager.shared.add(url: url, options: o)
            Sounds.play(.added)
            CornerCard.shared.flash(full ? "Downloading" : (parts.count > 1 ? "Cutting \(parts.count) clips" : "Cutting clip"), detail: j.title, symbol: "scissors")
            close()
        } catch {
            addError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Times the way people write them.
enum ClipTime {
    /// 124 → "2:04.00"
    static func text(_ s: Double) -> String {
        let h = Int((max(0, s.isFinite ? s : 0) * 100).rounded())
        let sec = h / 100
        return sec >= 3600 ? String(format: "%d:%02d:%02d.%02d", sec / 3600, sec / 60 % 60, sec % 60, h % 100)
            : String(format: "%d:%02d.%02d", sec / 60, sec % 60, h % 100)
    }

    /// "1:23.4", "83.4" or "1:02:03" → seconds; nil when it is not a time.
    static func parse(_ t: String) -> Double? {
        let parts = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        let n = parts.compactMap { Double($0) }
        guard !n.isEmpty, n.count == parts.count, n.count <= 3, n.allSatisfy({ $0 >= 0 && $0 < 1e7 }) else { return nil }
        return n.reduce(0) { $0 * 60 + $1 }
    }

    /// 196 → "3 min 16 s"
    static func length(_ s: Double) -> String {
        if s < 10 { return String(format: "%.1f s", s) }
        let t = Int(s.rounded())
        if t < 60 { return "\(t) s" }
        if t < 3600 { return t % 60 == 0 ? "\(t / 60) min" : "\(t / 60) min \(t % 60) s" }
        return "\(t / 3600) h \(t / 60 % 60) min"
    }
}
