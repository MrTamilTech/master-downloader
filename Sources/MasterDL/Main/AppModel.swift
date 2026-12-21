import AppKit
import MasterCore
import SwiftUI
import UserNotifications

/// The word tabs at the top of the window.
enum Page: String, CaseIterable, Identifiable {
    case downloads, search, feeds, stats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .search: "Torrent search"
        case .feeds: "Feeds"
        case .stats: "Stats"
        }
    }
}

/// "Show: …" in the bottom bar.
enum ShowFilter: Hashable {
    case all, active, completed, failed, scheduled
    case kind(JobKind)
    case look(FileLook)
    case category(String)

    var title: String {
        switch self {
        case .all: "Everything"
        case .active: "Active"
        case .completed: "Finished"
        case .failed: "Failed"
        case .scheduled: "Scheduled"
        case .kind(.video): "Videos"
        case .kind(.audio): "Music"
        case .kind(.torrent): "Torrents"
        case .kind(.file): "Files"
        case .look(let l): l.title
        case .category(let c): c
        }
    }

    func matches(_ j: Job) -> Bool {
        switch self {
        case .all: true
        case .active: j.status.isActive || [.queued, .choosing, .seeding].contains(j.status)
        case .completed: j.status == .completed || j.status == .seeding
        case .failed: j.status == .failed
        case .scheduled: j.status == .scheduled
        case .kind(let k): j.kind == k
        case .look(let l): FileLook(j) == l
        case .category(let c): j.category == c
        }
    }
}

/// Pending "add this link" request shown in the Add sheet.
struct AddRequest: Identifiable {
    let id = UUID()
    var text: String
    var mode: QuickMode = .ask
}

enum QuickMode { case ask, best, audio }

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var page: Page = .downloads
    @Published var filter: ShowFilter = .all
    @Published var search = ""
    @Published var picked = Picking()
    /// Choosing several downloads: a click ticks a card, and the bottom bar shows what can be done with them.
    @Published var picking = false
    /// The one row that is open.
    @Published var expanded: String?
    /// Set to scroll the list to a download.
    @Published var scrollTo: String?
    @Published var addRequest: AddRequest?
    /// The download that is getting a new link.
    @Published var newLink: Job?
    @Published var toast: String?
    private(set) var toastAction: (title: String, run: @MainActor () -> Void)?

    let manager = DownloadManager.shared
    private var toastTask: Task<Void, Never>?

    var selection: Set<String> {
        get { picked.ids }
        set { var p = Picking(); if newValue.count == 1 { p.set(newValue.first) } else { p.ids = newValue }; picked = p }
    }

    /// Opens the window at one download, expanded.
    func show(_ id: String) {
        bringToFront()
        page = .downloads
        filter = .all
        search = ""
        picking = false
        picked.set(id)
        expanded = id
        scrollTo = id
    }

    func filtered(_ jobs: [Job]) -> [Job] {
        var list = filter == .all ? jobs : jobs.filter(filter.matches)
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter { j in [j.title, j.url, j.filename ?? "", j.site ?? ""].contains { $0.localizedCaseInsensitiveContains(q) } }
        }
        return list
    }

    func showToast(_ s: String, action: (title: String, run: @MainActor () -> Void)? = nil) {
        toast = s
        toastAction = action
        AccessibilityNotification.Announcement(s).post()
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: action == nil ? 2_800_000_000 : 6_000_000_000)
            if !Task.isCancelled { self.toast = nil; self.toastAction = nil }
        }
    }

    /// Takes finished downloads off the list (the files stay), with a way back.
    func clearFinished() {
        let gone = manager.clearFinished(completed: true, failed: false)
        guard !gone.isEmpty else { showToast("Nothing finished to clear"); return }
        showToast("Cleared \(Say.count(gone.count, "download")) from the list. The files stay.", action: ("Undo", { [weak self] in
            self?.manager.restore(gone)
            self?.toast = nil
        }))
    }

    func stopPicking() { picking = false; picked.set(nil) }

    /// Ticks or unticks one card. The first tick starts choosing.
    func tick(_ id: String) {
        if !picking { picking = true; expanded = nil; picked.set(nil) }
        picked.click(id, in: [], flags: .command)
    }

    /// Takes downloads off the list. The files stay. Finished ones can come back.
    func removeFromList(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        jobs.forEach { manager.remove($0.id) }
        picking = false
        let say = jobs.count == 1 ? "Removed “\(jobs[0].title)” from the list" : "Removed \(jobs.count) downloads from the list"
        guard jobs.allSatisfy(\.keepsFile) else { showToast(say); return }
        showToast(say + ". \(jobs.count == 1 ? "The file stays" : "The files stay").", action: ("Undo", { [weak self] in
            self?.manager.restore(jobs)
            self?.toast = nil
        }))
    }

    /// Takes downloads off the list and moves their files to the Trash, after asking.
    func trash(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        let one = jobs.count == 1
        guard Ask.yes(one ? "Move “\(jobs[0].title)” to the Trash?" : "Move the files of \(jobs.count) downloads to the Trash?",
                      "\(one ? "The download leaves" : "The downloads leave") the list too. You can take the files back out of the Trash.", button: "Move to Trash") else { return }
        jobs.forEach { manager.remove($0.id, deleteFiles: true) }
        picking = false
    }

    func setSpeedLimit(_ v: Int64) {
        SettingsStore.shared.update { $0.globalSpeedLimit = v }
        manager.applySettings()
    }

    // MARK: entry points (clipboard, menu bar, browser, URL schemes)

    func bringToFront() {
        MainWindow.shared.show()     // also brings the Dock icon back after a quit to the menu bar
    }

    func openAdd(_ text: String = "") {
        bringToFront()
        addRequest = AddRequest(text: text)
    }

    /// From the browser extension / API: open the right UI for a link.
    func open(url: String, action: String, startAt: Double?, title: String?, referrer: String?, cookies: String?) {
        switch action {
        case "clip":
            ClipWindow.open(url: url, startAt: startAt, title: title)
        case "options":
            openAdd(url)
        default:
            quickAdd(url, mode: .best, source: .browser, referrer: referrer, cookies: cookies)
        }
    }

    /// One-click download (menu bar, clipboard, menus).
    func quickAdd(_ url: String, mode: QuickMode, source: JobSource, referrer: String? = nil, cookies: String? = nil,
                  info: LinkInfo? = nil, quality: String? = nil, clip: (Double, Double)? = nil) {
        Task {
            var o = AddOptions()
            o.source = source
            o.referrer = referrer
            o.cookies = cookies
            o.info = info
            let s = SettingsStore.shared.current
            var v = VideoOptions()
            v.quality = quality ?? s.defaultQuality
            v.container = s.defaultContainer
            v.preciseCut = s.preciseClips
            v.subtitles = s.embedSubtitles
            v.subtitleLanguages = s.subtitleLanguages
            v.sponsorBlock = s.sponsorBlock
            if mode == .audio { v.audioFormat = s.defaultAudioFormat; o.kind = .audio }
            if let clip { v.clipStart = clip.0; v.clipEnd = clip.1 }
            o.video = v
            do {
                let j = try await manager.add(url: url, options: o)
                Sounds.play(.added)
                CornerCard.shared.flash("Downloading", detail: j.title, symbol: Theme.icon(for: j))
            } catch let d as DuplicateError {
                CornerCard.shared.flash("Already downloaded", detail: d.existing.title, symbol: "checkmark.circle")
                showToast(d.localizedDescription)
            } catch {
                Sounds.play(.failed)
                CornerCard.shared.flash("Couldn't download", detail: error.localizedDescription, symbol: "exclamationmark.triangle")
                showToast(error.localizedDescription)
            }
        }
    }

    func handleURL(_ url: URL) {
        let s = url.absoluteString
        if url.scheme == "magnet" {
            if SettingsStore.shared.current.torrentAskFiles { openAdd(s) } else { quickAdd(s, mode: .best, source: .manual) }
        } else if url.scheme == "masterdl" {
            // masterdl://add?url=…   masterdl://clip?url=…&t=12
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let target = comps?.queryItems?.first { $0.name == "url" }?.value ?? ""
            let t = comps?.queryItems?.first { $0.name == "t" }?.value.flatMap(Double.init)
            if url.host == "clip" { ClipWindow.open(url: target, startAt: t, title: nil) } else { openAdd(target) }
        } else if url.isFileURL, url.pathExtension.lowercased() == "torrent" {
            openAdd(url.path)
        } else if ["http", "https"].contains(url.scheme ?? "") {
            openAdd(s)
        }
    }

    // MARK: notifications

    func notify(_ job: Job, failed: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = failed ? "Download failed" : (job.kind == .torrent ? "Torrent finished" : "Download complete")
        c.body = failed ? "\(job.title)\n\(job.error ?? "")" : job.title
        c.userInfo = ["path": job.outputPath ?? ""]
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.id, content: c, trigger: nil))
    }

    func reveal(_ job: Job) {
        if let p = job.outputPath, FileManager.default.fileExists(atPath: p) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: job.folder))
        }
    }

    func openFile(_ job: Job) {
        guard let p = job.outputPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: p))
    }
}

/// A question with one clear verb and Cancel.
@MainActor
enum Ask {
    static func yes(_ title: String, _ text: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: button).hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}

enum Sounds {
    enum Kind: CaseIterable {
        case added, done, failed, clipReady, caught

        /// Key in `AppSettings.eventSounds`.
        var id: String {
            switch self {
            case .added: "added"
            case .done: "finished"
            case .failed: "failed"
            case .clipReady: "clipReady"
            case .caught: "linkCaught"
            }
        }
        var title: String {
            switch self {
            case .added: "Download added"
            case .done: "Download finished"
            case .failed: "Download failed"
            case .clipReady: "Clip ready"
            case .caught: "Link caught"
            }
        }
        var symbol: String {
            switch self {
            case .added: "plus.circle"
            case .done: "checkmark.circle"
            case .failed: "exclamationmark.triangle"
            case .clipReady: "scissors"
            case .caught: "link"
            }
        }
        var defaultSound: String {
            switch self {
            case .added: "Pop"
            case .done: "Glass"
            case .failed: "Basso"
            case .clipReady: "Hero"
            case .caught: "Tink"
            }
        }
    }

    /// Names of the macOS system sounds (/System/Library/Sounds/*.aiff), sorted.
    static let systemSounds: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return files.filter { $0.hasSuffix(".aiff") }.map { ($0 as NSString).deletingPathExtension }.sorted()
    }()

    /// The sound chosen for an event: a system sound name, "none", or the built-in default.
    static func chosen(_ k: Kind, in s: AppSettings = SettingsStore.shared.current) -> String {
        s.eventSounds[k.id] ?? k.defaultSound
    }

    static func play(_ k: Kind) {
        let s = SettingsStore.shared.current
        guard s.sounds else { return }
        if s.quietDuringCalls && inCall() && k != .failed { return }
        preview(chosen(k, in: s))
    }

    /// Plays a system sound by name (used by the settings preview button); "none" is silent.
    static func preview(_ name: String) {
        guard name != "none", !name.isEmpty else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// Conferencing app in front, or the screen is being shared: stay silent.
    static func inCall() -> Bool {
        let callApps = ["us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.apple.FaceTime", "com.cisco.webexmeetingsapp", "com.tinyspeck.slackmacgap"]
        if let b = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, callApps.contains(b) { return true }
        return false
    }

    static func haptic() {
        guard SettingsStore.shared.current.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
