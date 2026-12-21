import AppKit
import Combine
import MasterCore
import SwiftUI

/// What the main window draws. It copies the download list at most once a second, at once when something
/// is added, removed or changes state, and not at all while the window is closed or covered.
@MainActor
final class WindowFeed: ObservableObject {
    static let shared = WindowFeed()
    @Published private(set) var jobs: [Job] = []
    private(set) var networks: [NetworkInterfaceInfo] = []
    private(set) var speed: Double = 0
    private(set) var limit: Int64 = 0
    /// Total speed at the last redraws, newest last.
    private(set) var recent: [Double] = []
    /// Goes up by one with every redraw; views that ask the torrent engine for more refresh on it.
    private(set) var beat = 0

    /// False while nobody can see the window.
    var visible = false { didSet { if visible != oldValue { visible ? start() : stop() } } }

    private var sub: AnyCancellable?
    private var queued = false
    private var later: Task<Void, Never>?
    private var last = Date.distantPast

    var running: Int { jobs.reduce(0) { $0 + ($1.status == .downloading ? 1 : 0) } }
    func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    /// Redraw now (after something the person did).
    func now() { if visible { copy() } }

    private func start() {
        sub = DownloadManager.shared.objectWillChange.sink { [weak self] _ in MainActor.assumeIsolated { self?.poke() } }
        copy()
    }

    private func stop() {
        sub = nil
        recent = []
        later?.cancel(); later = nil
    }

    private func poke() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.queued = false
            guard self.visible else { return }
            // The engine ticks every second even when nothing runs; that is no reason to redraw.
            if !self.changedShape(), !DownloadManager.shared.jobs.contains(where: { $0.status.isActive || $0.status == .seeding }), self.speed == DownloadManager.shared.totalSpeed, !self.changedWords() { return }
            let wait = 1 - Date().timeIntervalSince(self.last)
            if wait <= 0.02 || self.changedShape() { self.copy(); return }
            guard self.later == nil else { return }
            self.later = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.later = nil
                self.copy()
            }
        }
    }

    private func changedShape() -> Bool {
        let m = DownloadManager.shared, new = m.jobs
        if new.count != jobs.count || m.networks != networks || SettingsStore.shared.current.globalSpeedLimit != limit { return true }
        for (a, b) in zip(new, jobs) where a.id != b.id || a.status != b.status || a.priority != b.priority || a.queueOrder != b.queueOrder
            || a.sequential != b.sequential || a.speedLimit != b.speedLimit || a.title != b.title { return true }
        return false
    }

    /// Anything shown about downloads that are not running.
    private func changedWords() -> Bool {
        for (a, b) in zip(DownloadManager.shared.jobs, jobs) where a.updatedAt != b.updatedAt || a.detail != b.detail || a.error != b.error
            || a.progress != b.progress || a.totalBytes != b.totalBytes || a.scheduledAt != b.scheduledAt || a.torrentFiles != b.torrentFiles
            || a.outputPath != b.outputPath || a.outputPaths != b.outputPaths || a.checksumResult != b.checksumResult
            || a.transcribeStatus != b.transcribeStatus || a.transcriptPath != b.transcriptPath || a.subtitlePaths != b.subtitlePaths { return true }
        return false
    }

    private func copy() {
        later?.cancel(); later = nil
        last = Date()
        beat += 1
        let m = DownloadManager.shared
        networks = m.networks
        speed = m.totalSpeed
        recent = speed > 0 ? recent.suffix(29) + [speed] : []
        limit = SettingsStore.shared.current.globalSpeedLimit
        jobs = m.jobs
    }

}

// MARK: words

/// Plain words for numbers and states.
enum Say {
    static func left(_ s: Double?) -> String {
        guard let s, s.isFinite, s > 0 else { return "" }
        let t = Int(s.rounded(.up))
        if t < 60 { return "\(t) s" }
        if t < 3600 { return "\(t / 60) min \(t % 60) s" }
        if t < 86_400 { return "\(t / 3600) h \(t / 60 % 60) min" }
        return "\(t / 86_400) days"
    }

    static func about(_ s: Double) -> String {
        if s < 60 { return "under a minute left" }
        if s < 3600 { return "about \(Int((s / 60).rounded(.up))) min left" }
        if s < 86_400 { return "about \(Int((s / 3600).rounded())) h left" }
        return "more than a day left"
    }

    static func speed(_ v: Double) -> String { v > 0 ? Format.speed(v) : "0 KB/s" }

    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }

    static func clock(_ d: Date) -> String {
        if !Calendar.current.isDateInToday(d), abs(d.timeIntervalSinceNow) > 86_400 { return d.formatted(.dateTime.day().month(.abbreviated)) }
        return time(d)
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func full(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }

    /// "today at 23:00", "14 Dec at 23:00"
    static func start(_ d: Date?) -> String {
        guard let d else { return "Starts later" }
        let t = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return "Starts at \(t)" }
        if Calendar.current.isDateInTomorrow(d) { return "Starts tomorrow at \(t)" }
        return "Starts \(d.formatted(.dateTime.day().month(.abbreviated))) at \(t)"
    }

    static func source(_ s: JobSource) -> String {
        switch s {
        case .manual: "by hand"
        case .clipboard: "from a copied link"
        case .browser: "from the browser"
        case .mcp: "by an AI tool"
        case .cli: "from the command line"
        case .api: "by a feed or another app"
        case .notch: "from the menu bar panel"
        case .playlist: "from a playlist"
        }
    }

    static func state(_ s: JobStatus) -> String {
        switch s {
        case .queued: "Waiting"
        case .probing: "Checking the link"
        case .choosing: "Waiting for you to choose files"
        case .processing: "Finishing"
        case .seeding: "Sharing"
        case .completed: "Finished"
        default: s.label
        }
    }
}

extension Job {
    var retrying: Bool { status == .paused && detail?.hasPrefix("Retrying soon") == true }
    /// Belongs under "Now": not done yet, or failed today.
    var isNow: Bool {
        switch status {
        case .completed, .canceled, .seeding: false
        case .failed: Calendar.current.isDateInToday(updatedAt)
        default: true
        }
    }
    /// The day and time it is listed under.
    var listDate: Date { isNow ? createdAt : completedAt ?? (status == .failed ? updatedAt : createdAt) }
    var canPause: Bool { status.isActive || status == .queued || status == .seeding }
    var canResume: Bool { status == .paused || status == .scheduled }
    var canOpen: Bool { outputPath != nil && (status == .completed || status == .seeding) }
    var badChecksum: Bool { checksumResult == "MISMATCH" }

    /// nil when not known. Videos count in thousandths until the real size is known, with 1000 as the total.
    var size: Int64? {
        if kind == .video || kind == .audio, totalBytes ?? 0 == 1000 { return nil }
        return totalBytes ?? (downloadedBytes > 0 ? downloadedBytes : nil)
    }
    /// "62 MB of 300 MB", or nil while the size is not known.
    var soFar: String? {
        guard size != nil else { return nil }
        return totalBytes.map { "\(Format.bytes(downloadedBytes)) of \(Format.bytes($0))" } ?? Format.bytes(downloadedBytes)
    }
    /// Speed for a running row that also shows the time left.
    var nowSpeed: String? { status == .downloading && video?.isLive != true && speed > 0 && !Say.left(eta).isEmpty ? Format.speed(speed) : nil }

    /// Right side of a row in "Now".
    var nowNote: String {
        let pct = totalBytes ?? 0 > 0 ? "\(Int(progress * 100))%" : downloadedBytes > 0 ? Format.bytes(downloadedBytes) : ""
        func join(_ p: String...) -> String { p.filter { !$0.isEmpty }.joined(separator: "   ") }
        switch status {
        case .downloading:
            if video?.isLive == true { return join("Recording", downloadedBytes > 0 ? Format.bytes(downloadedBytes) : "") }
            let e = Say.left(eta)
            return join(pct, e.isEmpty && speed > 0 ? Format.speed(speed) : e)
        case .probing: return kind == .torrent ? "Finding peers" : "Checking the link"
        case .processing: return "Finishing"
        case .queued:
            let w = SettingsStore.shared.current.schedule
            if !w.allows() { return join(pct == "0%" ? "" : pct, String(format: "Waits until %d:%02d", w.startMinute / 60, w.startMinute % 60)) }
            return join(pct == "0%" ? "" : pct, "Waiting")
        case .paused: return join(pct, retrying ? "Trying again soon" : "Paused")
        case .scheduled: return Say.start(scheduledAt)
        case .choosing: return totalBytes.map { Format.bytes($0) } ?? ""
        case .failed: return "Failed"
        default: return ""
        }
    }

    /// Right side of a finished row: what it is and how big.
    var doneNote: String {
        if status == .canceled { return "Canceled" }
        if status == .failed { return "Failed" }
        if badChecksum { return "Checksum does not match" }
        if status == .seeding { return String(format: "Sharing, ratio %.1f", ratio ?? 0) }
        var p: [String] = []
        if video?.isClip == true { p.append((outputPaths?.count ?? 1) > 1 ? "\(outputPaths!.count) clips" : "Clip") }
        else if kind == .audio || video?.audioFormat != nil { p.append("Audio") }
        else if kind == .video { p.append((outputPaths?.count ?? 1) > 1 ? "\(outputPaths!.count) parts" : "Video") }
        else if kind == .torrent { p.append("Torrent") }
        if let size { p.append(Format.bytes(size)) }
        return p.joined(separator: ", ")
    }

    /// The long status line, as the tooltip of a row.
    var tip: String {
        var p = [title]
        switch status {
        case .downloading:
            p.append([soFar, Say.speed(speed)].compactMap { $0 }.joined(separator: ", "))
            if let d = detail, kind != .file { p.append(d) }
            if let c = connections, c > 0 { p.append(Say.count(c, "connection")) }
            if kind == .torrent, let n = peers { p.append(Say.count(n, "peer")) }
            if let u = uploadSpeed, u > 0 { p.append("Uploading at \(Format.speed(u))") }
        case .seeding:
            p.append(String(format: "Sharing, ratio %.2f", ratio ?? 0) + (peers.map { ", " + Say.count($0, "peer") } ?? ""))
            if let u = uploadSpeed, u > 0 { p.append("Uploading at \(Format.speed(u))") }
        case .completed:
            p.append("Finished \(Say.full(completedAt ?? createdAt))")
            if checksumResult == "match" { p.append("Checksum matches") }
        default:
            p.append(detail ?? Say.state(status))
            if downloadedBytes > 0, let s = soFar { p.append(s) }
        }
        if let s = site, kind != .file { p.append("From \(s)") }
        return p.joined(separator: "\n")
    }
}

// MARK: networks of one download

/// Names, order and marker colours of the networks one download used. The order never changes while it
/// runs (cable first, then by name), so a colour stays with its network.
struct JobNets {
    let job: Job
    let live: [NetworkInterfaceInfo]

    var keys: [String] {
        (job.networks ?? [:]).keys.sorted { rank($0) < rank($1) }
    }

    private func rank(_ k: String) -> (Int, String) {
        let type = job.networkTypes?[k] ?? live.first { $0.name == k }?.type
        return (k == "other" ? 2 : type == "ethernet" ? 0 : 1, k)
    }

    func name(_ k: String) -> String {
        if k == "other" { return "Incoming" }
        return live.first { $0.name == k }?.displayName ?? job.networkNames?[k] ?? (k == "default" ? "Default" : k)
    }

    func color(_ k: String) -> Color {
        let all = keys
        guard let i = all.firstIndex(of: k) else { return Ink.softer }
        return Theme.networks[i % Theme.networks.count]
    }

    /// One stroke per network, together as long as the progress.
    var strokes: [(color: Color, part: Double)] {
        let p = job.progress, nets = job.networks ?? [:], ks = keys
        let total = Double(nets.values.reduce(0) { $0 + $1.bytes })
        guard total > 0 else { return [(Theme.mark, p)] }
        let colors = Theme.marks(ks.count)
        return ks.enumerated().map { (colors[$0.offset], p * Double(nets[$0.element]?.bytes ?? 0) / total) }
    }
}

// MARK: small parts

/// Words that wrap to the next line when there is no room.
struct Flow: Layout {
    var gap: CGFloat = 18
    var line: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        let spots = place(w, subviews)
        return CGSize(width: proposal.width ?? spots.width, height: spots.height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(b.width, subviews).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func place(_ width: CGFloat, _ views: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, most: CGFloat = 0, out: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += rowH + line; rowH = 0 }
            out.append(CGPoint(x: x, y: y))
            x += s.width + gap
            most = max(most, x - gap)
            rowH = max(rowH, s.height)
        }
        return (out, most, y + rowH)
    }
}

/// How many clicks and which keys the click being handled came with.
@MainActor
enum Click {
    static var now: (count: Int, flags: NSEvent.ModifierFlags) {
        guard let e = NSApp.currentEvent else { return (1, []) }
        let mouse = [NSEvent.EventType.leftMouseDown, .leftMouseUp].contains(e.type)      // asking any other event for its clicks raises
        return (mouse ? e.clickCount : 1, e.modifierFlags.intersection([.command, .shift]))
    }
}

/// Click, shift-click, command-click and arrow keys for any list of rows.
struct Picking {
    var ids: Set<String> = []
    private var anchor: String?
    private var head: String?

    var cursor: String? { head ?? ids.first }

    mutating func set(_ id: String?) { ids = id.map { [$0] } ?? []; anchor = id; head = id }

    mutating func click(_ id: String, in list: [String], flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            if ids.remove(id) == nil { ids.insert(id) }
            anchor = id; head = id
        } else if flags.contains(.shift), let a = anchor, let i = list.firstIndex(of: a), let j = list.firstIndex(of: id) {
            ids = Set(list[min(i, j)...max(i, j)]); head = id
        } else { set(id) }
    }

    /// Returns the row to scroll to.
    mutating func move(_ by: Int, in list: [String], extend: Bool) -> String? {
        guard !list.isEmpty else { return nil }
        guard let h = cursor, let i = list.firstIndex(of: h) else { set(by > 0 ? list.first : list.last); return head }
        let to = list[min(max(i + by, 0), list.count - 1)]
        if extend, let a = anchor ?? head, let k = list.firstIndex(of: a), let j = list.firstIndex(of: to) {
            anchor = a; ids = Set(list[min(k, j)...max(k, j)]); head = to
        } else { set(to) }
        return to
    }

    mutating func all(_ list: [String]) { ids = Set(list); anchor = list.first; head = list.last }

    /// Forget rows that are gone.
    mutating func keep(_ list: [String]) {
        guard !ids.isEmpty else { return }
        let left = ids.intersection(list)
        if left.count != ids.count { ids = left }
        if let h = head, !ids.contains(h) { head = nil; anchor = nil }
    }
}

extension View {
    /// A menu that looks like one of our word buttons.
    func inkMenu(_ kind: InkButton.Kind = .text) -> some View {
        menuStyle(.button).buttonStyle(InkButton(kind: kind)).menuIndicator(.hidden).fixedSize()
    }
}

/// Opens the Settings window from anywhere, also from windows SwiftUI did not make.
@MainActor
enum SettingsOpener {
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        for top in NSApp.mainMenu?.items ?? [] {
            guard let sub = top.submenu, let i = sub.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) else { continue }
            sub.performActionForItem(at: i)
            return
        }
    }
}
