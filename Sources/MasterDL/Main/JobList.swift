import MasterCore
import SwiftUI

/// The list, cut into "Now" and days.
struct JobGroups: Identifiable {
    var id: String { title }
    var title: String
    var note: String
    var jobs: [Job]

    static func make(_ all: [Job]) -> [JobGroups] {
        var now: [Job] = [], days: [Date: [Job]] = [:]
        let cal = Calendar.current
        for j in all { if j.isNow { now.append(j) } else { days[cal.startOfDay(for: j.listDate), default: []].append(j) } }
        var out: [JobGroups] = []
        if !now.isEmpty {
            now.sort { a, b in
                let x = rank(a.status), y = rank(b.status)
                return x != y ? x < y : a.priority != b.priority ? a.priority > b.priority : a.createdAt < b.createdAt
            }
            out.append(JobGroups(title: "Now", note: nowNote(now), jobs: now))
        }
        for d in days.keys.sorted(by: >) {
            let js = days[d]!.sorted { $0.listDate > $1.listDate }
            let size = js.reduce(Int64(0)) { $0 + ($1.status == .failed || $1.status == .canceled ? 0 : $1.size ?? 0) }
            out.append(JobGroups(title: name(d), note: Say.count(js.count, "file") + (size > 0 ? ", " + Format.bytes(size) : ""), jobs: js))
        }
        return out
    }

    /// What needs the person first, then what runs, then what waits.
    private static func rank(_ s: JobStatus) -> Int {
        switch s {
        case .choosing: 0
        case .failed: 1
        case .downloading, .probing, .processing: 2
        case .queued: 3
        case .paused: 4
        default: 5
        }
    }

    private static func nowNote(_ jobs: [Job]) -> String {
        func n(_ f: (JobStatus) -> Bool) -> Int { jobs.filter { f($0.status) }.count }
        let run = n(\.isActive), wait = n { $0 == .queued }, paused = n { $0 == .paused }, failed = n { $0 == .failed }, ask = n { $0 == .choosing }
        let left = jobs.filter { $0.status == .downloading }.compactMap(\.eta).filter { $0.isFinite && $0 > 0 }.max()
        var p: [String] = []
        if ask > 0 { p.append("\(ask) \(ask == 1 ? "needs" : "need") you") }
        if failed > 0 { p.append("\(failed) failed") }
        if run > 0 { p.append("\(run) running") }
        if wait > 0 { p.append("\(wait) waiting") }
        if run == 0, paused > 0 { p.append("\(paused) paused") }
        if let left { p.append(Say.about(left)) }
        return p.joined(separator: ", ")
    }

    private static func name(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return cal.isDate(d, equalTo: Date(), toGranularity: .year)
            ? d.formatted(.dateTime.weekday(.wide).day().month(.wide)) : d.formatted(.dateTime.day().month(.wide).year())
    }
}

struct JobList: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel
    @FocusState private var focused: Bool
    /// True only while the page comes up: later (a search that finds something again) the keyboard stays where it is.
    @State private var fresh = true
    @State private var first = FirstClick()

    var body: some View {
        let groups = JobGroups.make(app.filtered(feed.jobs))
        let ids = groups.flatMap { $0.jobs.map(\.id) }
        content(groups, ids)
            .onAppear { DispatchQueue.main.async { fresh = false } }
            // Only rows that can be seen stay picked, also after a filter, a search or another page.
            .onChange(of: ids, initial: true) { _, new in app.picked.keep(new) }
    }

    @ViewBuilder private func content(_ groups: [JobGroups], _ ids: [String]) -> some View {
        if ids.isEmpty {
            if feed.jobs.isEmpty { EmptyDownloads() } else { NothingMatches() }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines(groups)) { l in
                            switch l {
                            case .title(let g, let first):
                                GroupTitle(title: g.title, note: g.note)
                                    .padding(.leading, JobRow.gutter).padding(.trailing, 20)
                                    .padding(.top, first ? 16 : 26).padding(.bottom, 9)
                                    .accessibilityAddTraits(.isHeader)
                            case .job(let j): row(j, ids)
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
                .onChange(of: app.scrollTo, initial: true) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                    app.scrollTo = nil
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat]) { key($0, ids, proxy) }
                .onDeleteCommand { removePicked(ids) }
                .onAppear { if fresh, app.search.isEmpty { focused = true } }
                .onReceive(NotificationCenter.default.publisher(for: .focusList)) { _ in focused = true }
            }
        }
    }

    /// Titles and rows in one flat list: a row that moves from "Now" to "Today" stays the same row.
    private enum Line: Identifiable {
        case title(JobGroups, first: Bool), job(Job)
        var id: String { switch self { case .title(let g, _): "title " + g.title; case .job(let j): j.id } }
    }

    private func lines(_ groups: [JobGroups]) -> [Line] {
        groups.enumerated().flatMap { i, g in [Line.title(g, first: i == 0)] + g.jobs.map(Line.job) }
    }

    private func row(_ j: Job, _ ids: [String]) -> some View {
        let open = app.expanded == j.id
        return VStack(alignment: .leading, spacing: 0) {
            JobRow(job: j, nets: feed.networks, picked: app.picked.ids.contains(j.id), open: open)
                .onTapGesture { click(j, ids) }
                .contextMenu { JobMenu(jobs: targets(j)) }
                .accessibilityAction(named: open ? "Hide details" : "Show details") { toggle(j.id) }
            if open {
                ExpandedJob(job: j, nets: JobNets(job: j, live: feed.networks), beat: feed.beat)
                    .padding(.leading, JobRow.gutter + 12).padding(.trailing, 20).padding(.top, 12).padding(.bottom, 22)
            }
        }
        .padding(.bottom, 6)
    }

    /// A right click on a picked row means all picked rows.
    private func targets(_ j: Job) -> [Job] {
        app.picked.ids.contains(j.id) && app.picked.ids.count > 1 ? feed.jobs.filter { app.picked.ids.contains($0.id) } : [j]
    }

    private func toggle(_ id: String) { app.expanded = app.expanded == id ? nil : id }

    private func click(_ j: Job, _ ids: [String]) {
        focused = true
        let (count, flags) = Click.now
        if count > 1, flags.isEmpty {
            // The rows may have moved since the first click: only its own row counts, and it goes back to how it was.
            guard count == 2, first.id == j.id, j.canOpen else { return }
            first.later?.cancel()
            app.expanded = first.before
            AppModel.shared.openFile(j)
            return
        }
        first.later?.cancel()
        app.picked.click(j.id, in: ids, flags: flags)
        guard flags.isEmpty else { first.id = nil; return }
        first.id = j.id
        first.before = app.expanded
        // Closing a row above moves this one away from the pointer, so wait for a possible second click.
        if j.canOpen, let o = app.expanded, o != j.id, let a = ids.firstIndex(of: o), let b = ids.firstIndex(of: j.id), a < b {
            first.later = Task {
                try? await Task.sleep(nanoseconds: UInt64(NSEvent.doubleClickInterval * 1_000_000_000))
                if !Task.isCancelled, app.picked.ids == [j.id] { app.expanded = j.id }
            }
        } else { toggle(j.id) }
    }

    /// The click that a double-click started with.
    private final class FirstClick { var id: String?; var before: String?; var later: Task<Void, Never>? }

    /// Someone is writing in a field of this window (a tracker address, the bar).
    private var typing: Bool { NSApp.keyWindow?.firstResponder is NSText }

    private func key(_ k: KeyPress, _ ids: [String], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !typing else { return .ignored }
        let only = app.picked.ids.count == 1 ? app.picked.ids.first : nil
        switch k.key {
        case .upArrow, .downArrow:
            if let id = app.picked.move(k.key == .upArrow ? -1 : 1, in: ids, extend: k.modifiers.contains(.shift)) { proxy.scrollTo(id) }
        case .home: if let f = ids.first { app.picked.set(f); proxy.scrollTo(f) }
        case .end: if let l = ids.last { app.picked.set(l); proxy.scrollTo(l) }
        case .space: guard let only else { return .ignored }; toggle(only)
        case .rightArrow: guard let only else { return .ignored }; app.expanded = only
        case .leftArrow: app.expanded = nil
        case .escape:
            if app.expanded != nil { app.expanded = nil } else if !app.picked.ids.isEmpty { app.picked.set(nil) } else { return .ignored }
        case .return:
            let files = feed.jobs.filter { app.picked.ids.contains($0.id) && $0.canOpen }
            if files.isEmpty, let only { app.expanded = only } else { files.forEach { app.openFile($0) } }
        case .deleteForward: removePicked(ids)
        default:
            if k.characters == "a", k.modifiers.contains(.command) { app.picked.all(ids) } else { return .ignored }
        }
        return .handled
    }

    private func removePicked(_ ids: [String]) {
        let gone = app.picked.ids.intersection(ids)
        guard !typing, !gone.isEmpty else { return }
        gone.forEach { DownloadManager.shared.remove($0) }
        app.showToast("Removed \(Say.count(gone.count, "download")) from the list")
    }
}

// MARK: nothing to list

struct NothingMatches: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        VStack(spacing: 10) {
            Text(app.search.isEmpty ? "No downloads under \(app.filter.title)" : "Nothing matches “\(app.search)”").font(Type.heading).lineLimit(1)
            Button("Show everything") { app.search = ""; app.filter = .all }.buttonStyle(.inkSoft)
        }
        .foregroundStyle(Ink.text).padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// First run: the ways to add something, each with the button that does it.
struct EmptyDownloads: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nothing downloaded yet").font(Type.title).padding(.bottom, 6)
                Text("Files, videos, playlists and torrents all start the same way: with a link.").font(Type.body).foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 18)
                way("Copy a link anywhere", "A small card appears in the corner of the screen. Pick a quality there and it downloads.")
                way("Paste it here", "Press ⌘V in this window, or paste into the line at the bottom.") {
                    Button("Add a link") { app.openAdd() }.buttonStyle(.inkPrimary)
                }
                way("Drop it here", "Drag a link or a .torrent file onto this window.") {
                    Button("Choose a .torrent file") { chooseTorrent() }.buttonStyle(.inkSoft)
                }
                HowTo(title: "Download from Chrome with one click", steps: ExtensionHelp.steps)
            }
            .foregroundStyle(Ink.text)
            .frame(maxWidth: 560)
            .padding(.horizontal, 20).padding(.top, 40).padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
    }

    private func way<B: View>(_ title: String, _ note: String, @ViewBuilder button: () -> B = { EmptyView() }) -> some View {
        SettingRow(title: title, note: note) { button() }
    }

    private func chooseTorrent() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "torrent") ?? .data]
        p.allowsMultipleSelection = true
        if p.runModal() == .OK, !p.urls.isEmpty { app.openAdd(p.urls.map(\.path).joined(separator: "\n")) }
    }
}

@MainActor
enum ExtensionHelp {
    /// The extension folder: inside the app, or in the source folder for debug builds.
    static var folder: URL? {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return [Bundle.main.resourceURL?.appendingPathComponent("Extension"), source.appendingPathComponent("Extension/chrome")]
            .compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
    }

    static var steps: [Step] {
        [
            Step("Open this page in Chrome. Edge, Brave and Arc have the same page.", copy: "chrome://extensions"),
            Step("Turn on Developer mode, at the top right of that page."),
            Step("Show the extension folder, then drag it onto the Chrome page.", button: ("Show the extension folder", {
                if let f = folder { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                else { AppModel.shared.showToast("The extension folder is missing. Install the app again.") }
            })),
            Step("Keep Master Downloader open. A download button now appears on videos, and downloads started in Chrome come here."),
        ]
    }
}
