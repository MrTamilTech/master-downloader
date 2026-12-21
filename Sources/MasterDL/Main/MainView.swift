import MasterCore
import SwiftUI
import UniformTypeIdentifiers

/// One column: words on top, the page, one bar at the bottom.
struct MainView: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel
    @AppStorage("accent") private var accentName = SettingsStore.shared.current.accent
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            TopLine().zIndex(1)
            UpdateBanner()
            Group {
                switch app.page {
                case .downloads: JobList()
                case .search: TorrentSearchPage()
                case .feeds: FeedsPage()
                case .stats: StatsPage()
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 76) }      // the bar floats over the end of a page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .id(accentName)        // a new marker colour redraws the page
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    toast
                    Group { if app.picking, app.page == .downloads { SelectionBar() } else { CommandBar() } }
                        .padding(.horizontal, 16).padding(.bottom, 14)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Backdrop().ignoresSafeArea())
        .tint(Tint.blue.glow)
        .sheet(item: $app.addRequest) { req in
            AddSheet(initial: req.text)
                .environmentObject(DownloadManager.shared)
                .environmentObject(app)
        }
        .sheet(item: $app.newLink) { NewLinkSheet(job: $0) }
        .onDrop(of: [.url, .fileURL, .plainText], isTargeted: $dropping) { providers in
            LinkText.read(providers) { text in AppModel.shared.openAdd(text) }
            return true
        }
        .overlay {
            if dropping {
                VStack(spacing: 6) {
                    Text("Drop to add").font(Type.title)
                    Text("Links, text with links, or .torrent files").font(Type.body).foregroundStyle(Ink.dim)
                }
                .foregroundStyle(Ink.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Backdrop(clear: false).opacity(0.94))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Tint.blue.fill, lineWidth: 5).padding(14))
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 620, minHeight: 420)
    }

    @ViewBuilder private var toast: some View {
        if let t = app.toast {
            HStack(spacing: 16) {
                Text(t).font(Type.body).foregroundStyle(Ink.bg).lineLimit(2)
                if let a = app.toastAction {
                    Button { a.run() } label: { Text(a.title).font(Type.heading).foregroundStyle(Ink.bg).underline() }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Capsule().fill(Ink.text))
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
    }
}

/// Finding links in what people type, paste or drop.
enum LinkText {
    static func hasLink(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return isTorrentPath(t) || !Links.extract(from: t).isEmpty
    }

    /// A whole link, with its "https://" or "magnet:". "youtube.com" alone can also be a search.
    static func isWhole(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return isTorrentPath(t) || (t.range(of: #"(https?|ftp)://|magnet:\?"#, options: [.regularExpression, .caseInsensitive]) != nil && hasLink(t))
    }

    static func isTorrentPath(_ s: String) -> Bool { s.hasPrefix("/") && s.lowercased().hasSuffix(".torrent") }

    /// Everything dropped at once, one link or path per line.
    static func read(_ providers: [NSItemProvider], done: @escaping @MainActor (String) -> Void) {
        Task { @MainActor in
            var lines: [String] = []
            for p in providers {
                if p.canLoadObject(ofClass: URL.self) {
                    let u: URL? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) } }
                    if let u { lines.append(u.isFileURL ? u.path : u.absoluteString) }
                } else if p.canLoadObject(ofClass: String.self) {
                    let s: String? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) } }
                    if let s { lines.append(s) }
                }
            }
            guard !lines.isEmpty else { return }
            let text = lines.joined(separator: "\n")
            if hasLink(text) || lines.contains(where: isTorrentPath) { done(text) }
            else { AppModel.shared.showToast("There is no link or .torrent file in what you dropped") }
        }
    }
}

// MARK: top line

struct TopLine: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel
    @State private var width: CGFloat = 860

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(Page.allCases) { p in
                    let on = app.page == p
                    Button { app.page = p } label: {
                        Text(p.title).font(on ? Type.heading : Type.body).foregroundStyle(on ? Ink.text : Ink.dim)
                            .padding(.horizontal, width > 760 ? 13 : 9).frame(height: 28)
                            .background { if on { Capsule().fill(Ink.raise).shadow(color: .black.opacity(0.16), radius: 4, y: 1) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3).background(Capsule().fill(Ink.softer))
            Spacer(minLength: 0)
            if feed.speed > 0 {
                if width >= 860 { SpeedLine(values: feed.recent).frame(width: 74, height: 24) }
                Text(Format.speed(feed.speed)).font(.system(size: 17, weight: .bold)).foregroundStyle(Ink.text).monospacedDigit()
                    .help(feed.limit > 0 ? "Total download speed, limited to \(Format.limit(feed.limit))" : "Total download speed")
            }
            if feed.limit > 0, width >= 760 {
                Text("limit \(Format.limit(feed.limit))").font(Type.body).foregroundStyle(Ink.dim).monospacedDigit()
                    .help("No more than this for all downloads together. Change it under More.")
            }
            if feed.jobs.contains(where: \.canPause) {
                WordOrIcon(symbol: "pause.fill", title: "Pause all", words: width >= 760, tint: .amber) { DownloadManager.shared.pauseAll() }
            } else if feed.jobs.contains(where: { $0.status == .paused || $0.status == .failed }) {
                WordOrIcon(symbol: "play.fill", title: "Resume all", words: width >= 760, tint: .green) { DownloadManager.shared.resumeAll() }
            }
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 102).padding(.trailing, 20)
        .frame(height: 52)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// The last minute of speed as a glowing line.
struct SpeedLine: View {
    var values: [Double]
    var body: some View {
        Canvas { ctx, size in
            guard let top = values.max(), top > 0, values.count > 1 else { return }
            let pts = values.enumerated().map { CGPoint(x: 2 + (size.width - 4) * CGFloat($0.offset) / CGFloat(values.count - 1), y: size.height - 4 - (size.height - 8) * CGFloat($0.element / top)) }
            var p = Path()
            p.move(to: pts[0])
            for (a, b) in zip(pts, pts.dropFirst()) {
                let mid = (a.x + b.x) / 2
                p.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }
            ctx.addFilter(.shadow(color: Tint.sky.glow.opacity(0.9), radius: 4))
            ctx.stroke(p, with: .linearGradient(Gradient(colors: [Tint.sky.glow, Color(nsColor: NSColor(hex: Tint.sky.b))]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: bottom bar

struct CommandBar: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel
    @FocusState private var typing: Bool
    @State private var showNetworks = false
    @State private var width: CGFloat = 860

    private var isLink: Bool { !app.search.isEmpty && LinkText.hasLink(app.search) }

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "link").foregroundStyle(Ink.dim).accessibilityHidden(true)
                TextField("", text: $app.search)
                    .background(alignment: .leading) {      // a field's own prompt is too pale on glass
                        if app.search.isEmpty { Text(width >= 760 ? "Paste a link, or type to find a download" : "Paste a link, or find one").foregroundStyle(Ink.dim).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
                    }
                    .textFieldStyle(.plain).font(Font.system(size: 14)).foregroundStyle(Ink.text)
                    .focused($typing)
                    .onSubmit(submit)
                    .onChange(of: app.search, changed)
                    .onExitCommand { if app.search.isEmpty { typing = false } else { app.search = "" } }
                    .accessibilityLabel("Paste a link, or type to find a download")
                if !isLink, !app.search.isEmpty {
                    Button("Clear") { app.search = "" }.buttonStyle(.inkText).padding(.trailing, 4)
                } else if !isLink, width >= 760 {
                    Text("⌘V").font(Type.small).foregroundStyle(Ink.dim)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Ink.raise))
                        .help("Copy a link anywhere, then press ⌘V here")
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14).frame(height: 38).background(Capsule().fill(Ink.softer))
            Button { isLink ? add() : app.openAdd() } label: { Label("Add link", systemImage: "plus") }.buttonStyle(.glow(.blue, size: 38)).fixedSize()
                .help("Download a link, several links or a torrent")
            WordOrIcon(symbol: "wifi", title: "Networks", words: width >= 860) { showNetworks.toggle() }
                .popover(isPresented: $showNetworks, arrowEdge: .top) { NetworksPopover().environmentObject(feed) }
                .help("Which networks to download over")
            WordOrIcon(symbol: "gearshape", title: "Settings", words: width >= 860) { SettingsOpener.show() }
            MoreMenu()
        }
        .padding(.horizontal, 11)
        .frame(height: 58)
        .glassBar()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .focusBar)) { _ in typing = true }
    }

    /// A pasted link goes straight to Add; a typed one waits for Return.
    private func changed(_ old: String, _ new: String) {
        guard new.count - old.count > 5, LinkText.isWhole(new) else {
            if !new.isEmpty, app.page != .downloads { app.page = .downloads }        // where the found rows are
            return
        }
        // A one-line field flattens a pasted list: take the list itself when it is what was pasted.
        let board = NSPasteboard.general.string(forType: .string) ?? ""
        let flat = { (s: String) in s.components(separatedBy: .whitespacesAndNewlines).joined() }
        app.search = ""
        app.openAdd(flat(board) == flat(new) ? board : new)
    }

    private func submit() {
        let t = app.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if LinkText.isWhole(t) { add() } else {
            app.page = .downloads
            if let first = JobGroups.make(app.filtered(feed.jobs)).first?.jobs.first?.id {
                app.picked.set(first)
                NotificationCenter.default.post(name: .focusList, object: nil)
            }
        }
    }

    private func add() {
        let t = app.search.trimmingCharacters(in: .whitespacesAndNewlines)
        app.search = ""
        app.openAdd(t)
    }
}

extension Notification.Name {
    static let focusList = Notification.Name("MasterDLFocusList")
    static let pickAll = Notification.Name("MasterDLPickAll")
}

/// Takes the place of the bottom bar while downloads are being chosen.
struct SelectionBar: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel
    @State private var asking = false
    @State private var width: CGFloat = 860

    var body: some View {
        let jobs = feed.jobs.filter { app.picked.ids.contains($0.id) }
        let size = jobs.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        let files = jobs.filter(\.canOpen)
        HStack(spacing: 9) {
            Tick(on: !jobs.isEmpty).padding(.leading, 6).accessibilityHidden(true)
            Text(jobs.isEmpty ? "Tick what you want" : "\(jobs.count) selected").font(Type.name).foregroundStyle(Ink.text).monospacedDigit().fixedSize()
            if size > 0, width > 720 { Text(Format.bytes(size)).font(Type.body).foregroundStyle(Ink.dim).monospacedDigit().fixedSize() }
            Button("Select all") { NotificationCenter.default.post(name: .pickAll, object: nil) }.buttonStyle(.glass()).fixedSize()
            Spacer(minLength: 0)
            Group {
                WordOrIcon(symbol: "arrow.up.forward.app", title: "Open", words: width > 860, tint: .green) { files.forEach(app.openFile) }.disabled(files.isEmpty)
                WordOrIcon(symbol: "folder", title: "Show in Finder", words: width > 860, tint: .blue) { JobMenu(jobs: jobs).reveal() }
                Menu { JobMenu(jobs: jobs) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.glassRound()).menuIndicator(.hidden).fixedSize().help("More for these downloads").accessibilityLabel("More")
                Button { asking = true } label: { Label(jobs.isEmpty ? "Remove" : "Remove \(jobs.count)", systemImage: "trash") }.buttonStyle(.glow(.red, size: 38)).fixedSize()
                    .popover(isPresented: $asking, arrowEdge: .top) { RemoveChoice(jobs: jobs) { asking = false } }
            }
            .disabled(jobs.isEmpty)
        }
        .padding(.horizontal, 11)
        .frame(height: 58)
        .glassBar()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct ShowMenu: View {
    var words = true
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel

    var body: some View {
        Menu {
            item(.all)
            Divider()
            item(.active); item(.completed); item(.failed); item(.scheduled)
            Section("Type") {
                item(.kind(.video)); item(.kind(.audio)); item(.kind(.torrent)); item(.kind(.file))
            }
            Section("Category") {
                ForEach(categories, id: \.self) { item(.category($0)) }
            }
        } label: {
            if words { Text("Show: \(app.filter == .all ? "everything" : app.filter.title.lowercased())") } else { Image(systemName: "line.3.horizontal.decrease") }
        }
            .menuStyle(.button).buttonStyle(GlowButton(tint: app.filter == .all ? nil : .blue, round: !words)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Show: \(app.filter == .all ? "everything" : app.filter.title)")
            .help("Choose which downloads to list")
    }

    private var categories: [String] {
        let own = SettingsStore.shared.current.categories.map(\.name).filter { !["Videos", "Music", "Torrents"].contains($0) }
        let other = feed.jobs.contains { $0.category == "Other" } && !own.contains("Other")
        return own + (other ? ["Other"] : [])
    }

    private func item(_ f: ShowFilter) -> some View {
        let n = feed.jobs.filter(f.matches).count
        return Toggle(n > 0 ? "\(f.title) (\(n))" : f.title, isOn: Binding(get: { app.filter == f }, set: { _ in app.filter = f; app.page = .downloads }))
    }
}

struct MoreMenu: View {
    @EnvironmentObject var feed: WindowFeed
    @EnvironmentObject var app: AppModel

    var body: some View {
        Menu {
            Button("Add links…") { app.openAdd() }
            Button("Create torrent…") { TorrentActions.showCreateTorrent() }
            Divider()
            Menu("Speed limit for everything: \(feed.limit == 0 ? "none" : Format.limit(feed.limit))") {
                SpeedChoices(current: feed.limit, steps: [256 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20, 25 << 20]) { app.setSpeedLimit($0 ?? 0) }
            }
            Button("Pause all") { DownloadManager.shared.pauseAll() }
            Button("Resume all") { DownloadManager.shared.resumeAll() }
            Divider()
            Button("Clear finished from the list") { app.clearFinished() }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(.glassRound()).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            .help("Create a torrent, limit the speed, clear finished downloads")
    }
}

/// Menu items for a speed limit, with the current one ticked.
struct SpeedChoices: View {
    var current: Int64
    var steps: [Int64]
    var set: (Int64?) -> Void

    var body: some View {
        Toggle("No limit", isOn: Binding(get: { current == 0 }, set: { _ in set(nil) }))
        ForEach(steps.contains(current) || current == 0 ? steps : (steps + [current]).sorted(), id: \.self) { v in
            Toggle(Format.limit(v), isOn: Binding(get: { current == v }, set: { _ in set(v) }))
        }
    }
}

// MARK: networks

/// Every network: on or off, its speed now, what it carried today, and the last two minutes.
struct NetworksPopover: View {
    @EnvironmentObject var feed: WindowFeed
    @State private var settings = SettingsStore.shared.current

    var body: some View {
        let today = DataCap.shared.todayUsage()
        let sum = today.values.reduce(0, +)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Networks").font(Type.heading)
                Text(settings.multiNetwork ? "Every network that is on downloads at the same time." : "Only the first network is used.")
                    .font(Type.small).foregroundStyle(Ink.dim)
            }
            if feed.networks.isEmpty { Text("No network found. Check your Wi-Fi or cable.").font(Type.body).foregroundStyle(Ink.dim) }
            ForEach(feed.networks) { n in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.displayName).font(Type.body).lineLimit(1)
                        Text(line(n, today: today[n.name] ?? 0)).font(Type.small).foregroundStyle(Ink.dim).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    InkToggle("Use \(n.displayName)", on: Binding(get: { settings.isNetworkEnabled(n.name) }, set: { v in
                        settings.networkEnabled[n.name] = v
                        SettingsStore.shared.update { $0.networkEnabled[n.name] = v }
                        DownloadManager.shared.applySettings()
                    }))
                }
                .opacity(settings.multiNetwork || n.id == feed.networks.first?.id ? 1 : 0.45)
            }
            if feed.networks.count > 1 {
                SwitchLine("Use all networks together", on: Binding(get: { settings.multiNetwork }, set: { v in
                    settings.multiNetwork = v
                    SettingsStore.shared.update { $0.multiNetwork = v }
                    DownloadManager.shared.applySettings()
                }))
            }
            if sum > 0 {
                Rule()
                HStack {
                    Text("Downloaded today").foregroundStyle(Ink.dim)
                    Spacer()
                    Text(Format.bytes(sum)).fontWeight(.semibold).monospacedDigit()
                }
                .font(Type.body)
            }
            Rule()
            NetworkLiveGraph()
        }
        .foregroundStyle(Ink.text)
        .padding(18)
        .frame(width: 320)
    }

    /// "9.6 MB/s, 1.6 GB today" while busy, else today's total or the address.
    private func line(_ n: NetworkInterfaceInfo, today: Int64) -> String {
        let used = today > 0 ? Format.bytes(today) + " today" : nil
        let s = feed.jobs.reduce(0.0) { $0 + ($1.status == .downloading ? $1.networks?[n.name]?.speed ?? 0 : 0) }
        let cap = DataCap.shared.capReached(n.name) ? "data cap reached" : nil
        return [s > 0 ? Format.speed(s) : nil, used ?? (s > 0 ? nil : n.addresses.first), cap].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Just the switch; the words are for VoiceOver.
struct InkToggle: View {
    var name: String
    @Binding var on: Bool
    init(_ name: String, on: Binding<Bool>) { self.name = name; _on = on }
    var body: some View { Toggle(isOn: $on) { EmptyView() }.toggleStyle(.ink).accessibilityLabel(name) }
}

/// Words left, switch right.
struct SwitchLine: View {
    var title: String
    @Binding var on: Bool
    init(_ title: String, on: Binding<Bool>) { self.title = title; _on = on }
    var body: some View {
        HStack {
            Text(title).font(Type.body).foregroundStyle(Ink.text)
            Spacer(minLength: 8)
            InkToggle(title, on: $on)
        }
    }
}
