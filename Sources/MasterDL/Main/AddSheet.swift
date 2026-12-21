import AppKit
import Combine
import MasterCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AddItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: String
    @Published var info: LinkInfo?
    @Published var error: String?
    @Published var loading = true
    @Published var audioOnly = false
    @Published var quality: String
    @Published var container: String
    @Published var audioFormat: String
    /// "" = the original sound.
    @Published var audioLanguage = ""
    @Published var subtitles: Bool
    @Published var filename = ""
    @Published var checksum = ""
    @Published var entries: Set<Int> = []
    @Published var files: [Bool] = []
    @Published var sequential = false
    @Published var include = true
    @Published var precise = SettingsStore.shared.current.preciseClips
    @Published var splitChapters = SettingsStore.shared.current.splitByChapters
    @Published var liveFromStart = false
    @Published var liveMinutes = ""
    /// Options shown (only matters when there are several links).
    @Published var open = false
    /// Title of the download that already has this link; the person decides what to do.
    @Published var duplicateOf: String?
    @Published var added = false
    @Published var skipped = false
    /// Adding failed although the link itself is fine.
    @Published var addError: String?
    var started = false

    init(url: String) {
        self.url = url
        let s = SettingsStore.shared.current
        quality = s.defaultQuality
        container = s.defaultContainer
        audioFormat = s.defaultAudioFormat
        subtitles = s.embedSubtitles
    }

    func resolve() async {
        started = true
        loading = true
        error = nil
        do {
            fill(try await LinkResolver.resolve(url))
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    func fill(_ i: LinkInfo) {
        info = i
        filename = i.filename ?? ""
        entries = Set(i.entries.map(\.index))
        files = (i.torrentFiles ?? []).map { _ in true }
        if let q = i.qualities.first, let want = Int(quality), q < want { quality = "best" }
    }

    /// Bytes this will take, as far as the site tells.
    var need: Int64 {
        guard let info else { return 0 }
        switch info.kind {
        case .torrent where !files.isEmpty: return zip(info.torrentFiles ?? [], files).reduce(0) { $0 + ($1.1 ? $1.0.size : 0) }
        case .media: return info.isLive ? 0 : AddFormats.size(info.formats, quality: quality, container: container, audioOnly: audioOnly) ?? 0
        case .playlist: return 0
        default: return info.size ?? 0
        }
    }

    var name: String { info?.title ?? info?.filename ?? url }

    /// Something is picked inside a playlist or torrent.
    var hasContent: Bool {
        guard let info else { return false }
        if info.kind == .playlist { return !entries.isEmpty }
        if info.kind == .torrent, !files.isEmpty { return files.contains(true) }
        return true
    }
}

@MainActor
final class AddModel: ObservableObject {
    @Published var items: [AddItem] = []
    @Published var total = 0             // links found in the text, before the limit
    @Published var unreadable = 0        // lines without a link
    @Published var tooMany = false       // a pattern that makes a silly number of links
    private var watchers: [UUID: AnyCancellable] = [:]
    private var checking = 0
    private var closed = false

    static let limit = 300
    /// Links checked at the same time: each video check is a separate program.
    private static let lanes = 6

    var visible: [AddItem] { items.filter { !$0.added && !$0.skipped } }
    /// The sheet holds one link only: it needs no tick box. A link left over from several keeps its own tick.
    var single: Bool { items.count == 1 }
    func isPicked(_ i: AddItem) -> Bool { i.include || single }
    var ready: [AddItem] { visible.filter { isPicked($0) && $0.info != nil && $0.duplicateOf == nil && $0.hasContent } }
    var waiting: Int { visible.filter { isPicked($0) && $0.loading }.count }

    /// Added so far, and how many of those the person has been told about.
    private(set) var added = 0
    private var told = 0

    func markAdded(_ i: AddItem) { i.duplicateOf = nil; i.added = true; added += 1 }

    /// Once no link is being checked: how many new downloads to announce, and whether the sheet can close.
    /// It stays open while a chosen link failed, is a duplicate, or was only now found.
    func settle() -> (announce: Int, close: Bool) {
        guard added > 0, waiting == 0 else { return (0, false) }
        defer { told = added }
        return (added - told, !visible.contains(where: isPicked))
    }

    func read(_ text: String) {
        let found = Self.links(in: text)
        total = found.links.count
        unreadable = found.unreadable
        tooMany = found.tooMany
        let existing = Dictionary(items.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        show(found.links.prefix(Self.limit).map { existing[$0] ?? AddItem(url: $0) })
        pump()
    }

    func show(_ list: [AddItem]) {
        items = list
        watchers = Dictionary(uniqueKeysWithValues: list.map { i in
            (i.id, i.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        })
    }

    private func pump() {
        while !closed, checking < Self.lanes, let next = items.first(where: { !$0.started }) {
            checking += 1
            next.started = true
            Task { [weak self] in
                await next.resolve()
                self?.checking -= 1
                self?.pump()
            }
        }
    }

    func close() { closed = true; watchers = [:] }

    /// One entry per link, batch patterns written out.
    static func links(in text: String) -> (links: [String], unreadable: Int, tooMany: Bool) {
        var out: [String] = [], unreadable = 0, tooMany = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("/") && line.lowercased().hasSuffix(".torrent") { out.append(line); continue }
            // Patterns first: the link detector percent-encodes the brackets.
            var lines = [line]
            if !line.lowercased().contains("magnet:") {
                if patternSize(line) > 10_000 { tooMany = true; continue }
                lines = Links.expandPattern(line)
            }
            if lines.count > 1 {
                let room = max(0, limit - out.count)
                let good = lines.prefix(room).flatMap { Links.extract(from: $0) }
                if good.isEmpty && room > 0 { unreadable += 1 }
                // Past the limit only the number matters.
                out += good + (good.isEmpty ? [] : lines.dropFirst(room))
            } else {
                let good = Links.extract(from: line)
                if good.isEmpty { unreadable += 1 }
                out += good
            }
        }
        var seen = Set<String>()
        return (out.filter { seen.insert($0).inserted }, unreadable, tooMany)
    }

    /// How many links the [01-20] patterns in a line make, without making them.
    static func patternSize(_ s: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+)-(\d+)\]"#) else { return 1 }
        var n = 1.0
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            if let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s), let lo = Double(s[a]), let hi = Double(s[b]), hi >= lo { n *= hi - lo + 1 }
        }
        return Int(min(n, 1e12))
    }
}

struct AddSheet: View {
    let initial: String
    @EnvironmentObject var m: DownloadManager
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: AddModel
    @State private var text = ""
    @State private var folder = ""
    /// Free bytes in the chosen folder; nil until it is known.
    @State private var free: Int64?
    @State private var startMode = 0          // 0 now, 1 paused, 2 schedule
    @State private var scheduleAt = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date()
    @State private var busy = false
    @State private var readTask: Task<Void, Never>?
    @State private var showBatch = false
    @State private var showAdvanced: Bool
    @State private var mirrorsText = ""
    @State private var proxyText = ""
    @FocusState private var editing: Bool

    init(initial: String, model: AddModel? = nil, advanced: Bool = false) {
        self.initial = initial
        _model = StateObject(wrappedValue: model ?? AddModel())
        _showAdvanced = State(initialValue: advanced)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Add downloads").font(Type.title).foregroundStyle(Ink.text)
                    Spacer()
                    Text("Files, videos, playlists, torrents and magnets").font(Type.body).foregroundStyle(Ink.dim)
                }
                linkBox
                linkHelp
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showBatch || model.visible.isEmpty { batchHelp.padding(.bottom, 8) }
                    if model.visible.count > 1 { GroupTitle(title: "\(model.visible.count) links", note: countNote).padding(.vertical, 8) }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.visible) { item in
                            AddRow(item: item, alone: model.single,
                                   again: { Task { await submit(only: item) } },
                                   skip: { item.skipped = true; finish() })
                        }
                    }
                    if !model.visible.isEmpty { advanced }
                }
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            .frame(maxHeight: .infinity)

            footer.padding(.horizontal, 24).padding(.vertical, 14).background(Ink.soft)
        }
        .frame(width: 720, height: 640)
        .background(Backdrop(clear: false))
        .onAppear {
            guard text.isEmpty else { return }
            text = initial
            if initial.isEmpty { editing = true } else { model.read(initial) }
        }
        .task(id: folder) {
            let f = folder.isEmpty ? SettingsStore.shared.current.downloadFolder : folder
            free = await Task.detached { DiskSpace.free(at: f) }.value        // a sleeping disk may take a moment
        }
        .onChange(of: model.waiting) { _, n in if n == 0, !busy { finish() } }
        .onDisappear { readTask?.cancel(); model.close() }
    }

    // MARK: links

    private var linkBox: some View {
        TextEditor(text: $text)
            .font(Type.body).foregroundStyle(Ink.text)
            .scrollContentBackground(.hidden).scrollIndicators(.never)
            .focused($editing)
            .padding(.horizontal, 7).padding(.vertical, 9)
            .frame(height: 70)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Ink.card)).modifier(Rim(radius: 14))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Paste a link here. For several, put each on its own line.").font(Type.body).foregroundStyle(Ink.dim)
                        .padding(.horizontal, 12).padding(.vertical, 9).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Links, one per line")
            .onKeyPress(keys: [.return], phases: .down) { k in
                // Return makes a new line here, so Command-Return downloads.
                guard k.modifiers.contains(.command), !model.ready.isEmpty, !busy else { return .ignored }
                Task { await submit() }
                return .handled
            }
            .onChange(of: text) { _, _ in
                readTask?.cancel()
                readTask = Task {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if !Task.isCancelled { model.read(text) }
                }
            }
    }

    private var linkHelp: some View {
        HStack(spacing: 18) {
            Button("Paste") {
                guard let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
                append(s)
            }
            .help("Adds what you copied as a new line")
            Button("Open a torrent file") { pickTorrent() }
            if !model.visible.isEmpty { Button(showBatch ? "Hide numbered links help" : "Numbered links") { showBatch.toggle() } }
            Spacer(minLength: 0)
            Text(textNote).font(Type.small).foregroundStyle(Ink.bad).lineLimit(1)
        }
        .buttonStyle(.inkText)
    }

    private var textNote: String {
        if model.tooMany { return "That pattern makes more than 10,000 links. Use a smaller range." }
        if model.total > AddModel.limit { return "\(model.total) links found. The first \(AddModel.limit) are used." }
        if model.unreadable > 0 { return model.unreadable == 1 ? "1 line has no link in it" : "\(model.unreadable) lines have no link in them" }
        return ""
    }

    private var countNote: String {
        let bad = model.visible.filter { $0.error != nil }.count
        var p = ["\(model.ready.count) ready"]
        if model.waiting > 0 { p.append("\(model.waiting) being checked") }
        if bad > 0 { p.append(bad == 1 ? "1 problem" : "\(bad) problems") }
        return p.joined(separator: ", ")
    }

    private var batchHelp: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Many files with numbered names").font(Type.heading).foregroundStyle(Ink.text)
            Text("Write the first and last number in square brackets and one line becomes many links. This makes part01.zip to part20.zip:")
                .fixedSize(horizontal: false, vertical: true)
            CopyBox(text: "https://example.com/part[01-20].zip")
            Text("Letters work too. This makes photo-a.jpg to photo-f.jpg:")
            CopyBox(text: "https://example.com/photo-[a-f].jpg")
            Text("[01-20] keeps the leading zero, [1-20] does not. Copy an example, then change the address and the numbers to yours.")
                .fixedSize(horizontal: false, vertical: true)
            Rule().padding(.top, 6)
        }
        .font(Type.body).foregroundStyle(Ink.dim)
        .padding(.top, 4)
    }

    private func append(_ s: String) {
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text += (text.isEmpty ? "" : "\n") + s
    }

    private func pickTorrent() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        if let t = UTType(filenameExtension: "torrent") { p.allowedContentTypes = [t] }
        if p.runModal() == .OK { append(p.urls.map(\.path).joined(separator: "\n")) }
    }

    // MARK: advanced

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { showAdvanced.toggle() } label: {
                HStack {
                    Text("Advanced").font(Type.heading).foregroundStyle(Ink.text)
                    Spacer()
                    Text(showAdvanced ? "Hide" : "Mirrors and proxy").font(Type.body).foregroundStyle(Ink.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showAdvanced {
                AddLine(label: "Mirrors", note: "Other addresses of the same file, one per line. The file is then fetched from all of them at once. Only for files, not for videos or torrents. A mirror is skipped if its file has another size.") {
                    TextEditor(text: $mirrorsText)
                        .font(Type.body).foregroundStyle(Ink.text).scrollContentBackground(.hidden).scrollIndicators(.never)
                        .padding(.horizontal, 5).padding(.vertical, 7).frame(height: 54)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Ink.softer))
                        .accessibilityLabel("Mirrors, one per line")
                }
                AddLine(label: "Example") { CopyBox(text: "https://mirror.example.org/ubuntu.iso\nhttps://mirror2.example.org/ubuntu.iso") }
                if !mirrorsText.isEmpty && model.ready.filter({ $0.info?.kind == .file }).count > 1 {
                    AddLine(label: "") { Text("These mirrors are used for every file in the list. Add files with mirrors one at a time.").font(Type.small).foregroundStyle(Ink.bad) }
                }
                AddLine(label: "Proxy", note: "A server your downloads go through. Only for what you add now. Leave it empty to use the proxy from Settings, if you set one.") {
                    TextField("http://host:port", text: $proxyText).inkField().accessibilityLabel("Proxy")
                }
                if badProxy {
                    AddLine(label: "") { Text("This is not a proxy address. Use one of the forms below.").font(Type.small).foregroundStyle(Ink.bad) }
                }
                AddLine(label: "Examples", note: "Change the host, port, name and password to the ones you were given.") {
                    VStack(spacing: 6) {
                        CopyBox(text: "http://proxy.example.com:8080")
                        CopyBox(text: "socks5://name:password@proxy.example.com:1080")
                    }
                }
            }
        }
        .padding(.vertical, 14)
    }

    private var badProxy: Bool {
        let p = proxyText.trimmingCharacters(in: .whitespaces)
        return !p.isEmpty && ProxySpec.parse(p) == nil
    }

    private var mirrorList: [String]? {
        let list = mirrorsText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") || $0.hasPrefix("ftp://") }
        return list.isEmpty ? nil : list
    }

    // MARK: footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if startMode == 2 {
                HStack(spacing: 10) {
                    Text("Starts at").font(Type.body).foregroundStyle(Ink.dim)
                    DatePicker("Starts at", selection: $scheduleAt, in: Date()..., displayedComponents: [.hourAndMinute, .date]).labelsHidden()
                    Text("The app has to be running at that time.").font(Type.small).foregroundStyle(Ink.dim)
                }
            }
            if let free {
                let need = model.ready.reduce(Int64(0)) { $0 + $1.need }
                Text(need > free ? "Not enough space there: this needs about \(Format.bytes(need)) and \(Format.bytes(free)) is free. Choose another folder or free up some space."
                     : "\(Format.bytes(free)) free there" + (need > 0 ? ", this needs about \(Format.bytes(need))" : ""))
                    .font(need > free ? Type.body : Type.small).foregroundStyle(need > free ? Ink.bad : Ink.dim).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Menu {
                    Button(autoFolder.menu) { folder = "" }
                    Button("Choose a folder…") { pickFolder() }
                } label: {
                    Label("Save to: \(folder.isEmpty ? autoFolder.short : (folder as NSString).lastPathComponent)", systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.button).buttonStyle(.glass(.blue)).menuIndicator(.hidden).fixedSize()
                .help(folder.isEmpty ? autoFolder.help : (folder as NSString).abbreviatingWithTildeInPath)
                Choice(selection: $startMode, options: [(0, "Start now"), (1, "Paused"), (2, "Later")])
                Spacer(minLength: 0)
                Button(model.added > 0 ? "Close" : "Cancel") { dismiss() }.buttonStyle(.inkSoft).keyboardShortcut(.cancelAction)
                Button { Task { await submit() } } label: { Label(busy ? "Adding" : model.ready.count > 1 ? "Download \(model.ready.count)" : "Download", systemImage: "arrow.down.to.line") }
                    .buttonStyle(.glow(.blue, size: 40)).keyboardShortcut(.defaultAction)
                    .disabled(model.ready.isEmpty || busy || badProxy)
            }
        }
    }

    private var autoFolder: (short: String, menu: String, help: String) {
        let s = SettingsStore.shared.current
        let base = (s.downloadFolder as NSString).lastPathComponent
        let path = (s.downloadFolder as NSString).abbreviatingWithTildeInPath
        return s.sortIntoCategoryFolders
            ? ("sorted by type", "Sort by type inside \(base)", "Videos, Music, Software and other folders inside \(path)")
            : (base, "Usual folder (\(base))", path)
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Save here"
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }

    // MARK: adding

    private func options(for item: AddItem, _ info: LinkInfo) -> AddOptions {
        let s = SettingsStore.shared.current
        var o = AddOptions()
        o.info = info
        o.folder = folder.isEmpty ? nil : folder
        o.start = startMode != 1
        if startMode == 2 { o.scheduledAt = scheduleAt }
        o.source = .manual
        var v = VideoOptions()
        v.quality = item.quality
        v.container = item.container
        v.subtitles = item.subtitles
        v.subtitleLanguages = s.subtitleLanguages
        v.preciseCut = item.precise
        v.sponsorBlock = s.sponsorBlock
        if !info.chapters.isEmpty { v.splitChapters = item.splitChapters }
        if info.isLive {
            v.liveFromStart = item.liveFromStart
            if let mins = Double(item.liveMinutes.trimmingCharacters(in: .whitespaces)), mins > 0 { v.liveMaxSeconds = mins * 60 }
        }
        if item.audioOnly { v.audioFormat = item.audioFormat; o.kind = .audio }
        if !item.audioLanguage.isEmpty { v.audioLanguage = item.audioLanguage }
        o.video = v
        if info.kind == .file, !item.filename.isEmpty, item.filename != info.filename { o.filename = FileNames.sanitize(item.filename) }
        let sum = item.checksum.trimmingCharacters(in: .whitespaces)
        if !sum.isEmpty { o.checksum = sum }
        if info.kind == .playlist { o.playlistSelection = Array(item.entries) }
        if info.kind == .torrent, !item.files.isEmpty { o.torrentPriorities = item.files.map { $0 ? 4 : 0 } }
        o.sequential = item.sequential
        if info.kind == .file { o.mirrors = mirrorList }
        let px = proxyText.trimmingCharacters(in: .whitespaces)
        if !px.isEmpty { o.proxy = px }
        return o
    }

    /// Adds everything that is ready, or one link the person wants a second time.
    private func submit(only: AddItem? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        for item in only.map({ [$0] }) ?? model.ready {
            guard let info = item.info else { continue }
            var o = options(for: item, info)
            o.allowDuplicate = only != nil
            item.addError = nil
            do {
                try await m.add(url: item.url, options: o)
                model.markAdded(item)
            } catch let d as DuplicateError {
                item.duplicateOf = d.existing.title
            } catch {
                item.addError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        finish()
    }

    /// Says what was added, and closes the sheet unless a link still needs the person.
    private func finish() {
        let (new, close) = model.settle()
        if new > 0 {
            Sounds.play(.added)
            app.showToast(new == 1 ? "Download added" : "\(new) downloads added")
        }
        if close { dismiss() }
    }
}

/// One link: its name, what it is, and its choices.
struct AddRow: View {
    @ObservedObject var item: AddItem
    var alone: Bool
    var again: () -> Void
    var skip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if !alone {
                    Toggle("", isOn: $item.include).toggleStyle(AddCheck()).accessibilityLabel("Include \(item.name)")
                }
                VStack(alignment: .leading, spacing: 12) {
                    head
                    if let e = item.addError { AddTroubleView(raw: e, adding: true) }
                    if item.duplicateOf != nil { duplicate }
                    else if let info = item.info, alone || item.open { choices(info) }
                    else if item.info == nil, !item.loading {
                        AddTroubleView(raw: item.error ?? "This link could not be read.") { Task { await item.resolve() } }
                    }
                }
            }
            .padding(.vertical, 14).padding(.horizontal, 16)
            .card(18)
            .padding(.bottom, 10)
        }
        .opacity(item.include || alone ? 1 : 0.5)
    }

    private var head: some View {
        HStack(alignment: .center, spacing: 14) {
            FileTile(look, key: preview, size: alone ? 72 : 46, wide: preview != nil && alone ? 124 : nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.info == nil && item.loading ? "Checking this link" : item.info == nil ? (Links.host(item.url) ?? item.url) : item.name)
                    .font(Type.name).foregroundStyle(Ink.text).lineLimit(2)
                Text(item.info.map(facts) ?? item.url).font(Type.body).foregroundStyle(Ink.dim).monospacedDigit()
                    .lineLimit(1).truncationMode(.middle).help(item.url)
            }
            Spacer(minLength: 0)
            if !alone, item.info != nil, item.duplicateOf == nil {
                Button(item.open ? "Done" : "Change") { item.open.toggle() }.buttonStyle(.inkText)
                    .accessibilityLabel("\(item.open ? "Close" : "Change") the choices for \(item.name)")
            }
        }
    }

    private var look: FileLook {
        switch item.info?.kind {
        case .media, .playlist: item.audioOnly ? .audio : .video
        case .torrent: .torrent
        default: item.url.lowercased().hasPrefix("magnet:") ? .torrent : FileLook(name: item.info?.filename ?? item.url)
        }
    }

    private var preview: String? {
        guard SettingsStore.shared.current.proxyURL.isEmpty, let t = item.info?.thumbnail, t.hasPrefix("https://") else { return nil }
        return t
    }

    private var duplicate: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("You already have this: \(item.duplicateOf ?? "")").font(Type.body).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Download again", action: again).buttonStyle(.inkSoft)
                Button("Skip", action: skip).buttonStyle(.inkSoft)
            }
        }
    }

    private func facts(_ i: LinkInfo) -> String {
        var p: [String] = []
        switch i.kind {
        case .media:
            p.append(i.isLive ? "Live now" : "Video")
            if let s = i.site { p.append(AddFormats.site(s)) }
            if let d = i.duration { p.append(Format.duration(d)) }
            if let q = i.qualities.first { p.append("up to \(q)p") }
        case .playlist:
            p.append("Playlist")
            p.append(item.entries.count == i.entries.count ? "\(i.entries.count) videos" : "\(item.entries.count) of \(i.entries.count) videos")
        case .torrent:
            p.append("Torrent")
            if let s = i.size { p.append(Format.bytes(s)) }
            if let f = i.torrentFiles { p.append(f.count == 1 ? "1 file" : "\(f.count) files") } else { p.append("the files show up once it connects") }
        default:
            p.append(i.size.map { Format.bytes($0) } ?? "Size not known")
            p.append(i.resumable ? "can pause and resume, many connections" : "one connection, cannot resume")
            if let s = i.site { p.append(s) }
        }
        if !alone, !item.open, i.kind == .media || i.kind == .playlist {
            p.append(item.audioOnly ? "saving \(item.audioFormat.uppercased())" : "saving \(Int(item.quality).map(AddFormats.name) ?? "best quality")")
        }
        return p.joined(separator: ", ")
    }

    @ViewBuilder private func choices(_ info: LinkInfo) -> some View {
        switch info.kind {
        case .media, .playlist: mediaChoices(info)
        case .torrent: torrentChoices(info)
        default:
            AddLine(label: "Name") { TextField("File name", text: $item.filename).inkField().accessibilityLabel("File name") }
            AddLine(label: "Checksum", note: "Optional. If the site lists a SHA-256, SHA-1 or MD5 code for the file, paste it and the finished file is compared with it.") {
                TextField("sha256:…", text: $item.checksum).inkField().accessibilityLabel("Checksum")
            }
        }
    }

    @ViewBuilder private func mediaChoices(_ info: LinkInfo) -> some View {
        AddLine(label: "Save as") {
            Choice(selection: $item.audioOnly, options: [(false, "Video"), (true, "Audio")])
            if item.audioOnly {
                Choice(selection: $item.audioFormat, options: AddFormats.audio)
            } else {
                AddChoice(selection: $item.quality, options: AddFormats.qualities(info.qualities, selected: item.quality), limit: 5)
            }
        }
        let spoken = AudioLanguage.list(info.formats)
        if spoken.count > 1 {
            AddLine(label: "Sound in") { Pick(label: "Sound in", selection: $item.audioLanguage, options: AddFormats.languages(spoken)) }
        }
        if info.kind == .playlist {
            AddPlaylistList(entries: info.entries, selected: $item.entries)
            Text("The videos are saved in a folder named after the playlist.").font(Type.small).foregroundStyle(Ink.dim)
        }
        if info.isLive { liveChoices }
        if info.kind == .media, !info.isLive {
            AddLine(label: "Only a part", note: item.precise
                    ? "Exact cut starts and ends right where you set it. The ends are re-encoded, so it takes a little longer."
                    : "Fast cut is instant, but it can start a second or two early.") {
                Button("Cut a clip") { ClipWindow.open(url: item.url, startAt: nil, title: info.title, info: info, precise: item.precise) }.buttonStyle(.inkSoft)
                Choice(selection: $item.precise, options: [(false, "Fast cut"), (true, "Exact cut")])
            }
        }
        if !item.audioOnly {
            AddLine(label: "File type", note: item.container == "mp4" ? "MP4 plays everywhere and opens in video editors." : item.container == "any" ? "Keeps the file just as the site has it." : "") {
                Choice(selection: $item.container, options: AddFormats.container)
            }
            AddLine(label: "Subtitles") {
                Toggle(isOn: $item.subtitles) { Text("Put subtitles in the video, if it has any").font(Type.body).foregroundStyle(Ink.text) }.toggleStyle(AddCheck())
            }
            if info.kind == .media, !info.isLive, !info.chapters.isEmpty {
                AddLine(label: "Chapters") {
                    Toggle(isOn: $item.splitChapters) {
                        Text("Also save each of the \(info.chapters.count) chapters as its own file").font(Type.body).foregroundStyle(Ink.text)
                    }
                    .toggleStyle(AddCheck())
                }
            }
        }
    }

    @ViewBuilder private var liveChoices: some View {
        AddLine(label: "Record") {
            Choice(selection: $item.liveFromStart, options: [(false, "From now"), (true, "From the start")])
        }
        AddLine(label: "Stop after", note: badMinutes ? "Type a number, such as 90, or leave it empty." :
                    "Leave it empty to record until you stop it. Choose Stop recording in the download's menu and the file is finished properly, so it plays.") {
            TextField("", text: $item.liveMinutes).inkField().frame(width: 64).accessibilityLabel("Minutes to record")
            Text("minutes").font(Type.body).foregroundStyle(Ink.text)
        }
    }

    private var badMinutes: Bool {
        let t = item.liveMinutes.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && (Double(t) ?? 0) <= 0
    }

    @ViewBuilder private func torrentChoices(_ info: LinkInfo) -> some View {
        AddLine(label: "Order", note: "Downloads from the beginning, so you can watch while it is still running. It can be a little slower.") {
            Toggle(isOn: $item.sequential) { Text("Play while downloading").font(Type.body).foregroundStyle(Ink.text) }.toggleStyle(AddCheck())
        }
        if let files = info.torrentFiles, files.count > 1 {
            let size = zip(files, item.files).reduce(Int64(0)) { $0 + ($1.1 ? $1.0.size : 0) }
            AddTickList(title: "\(item.files.filter { $0 }.count) of \(files.count) files, \(Format.bytes(size))", empty: "Pick at least one file",
                        rows: files.enumerated().map { i, f in AddTick(id: i, name: f.path, note: Format.bytes(f.size)) },
                        isOn: { $0 < item.files.count && item.files[$0] },
                        set: { i, on in if i < item.files.count { item.files[i] = on } },
                        all: { on in item.files = item.files.map { _ in on } })
        }
    }
}

struct AddPlaylistList: View {
    let entries: [PlaylistEntry]
    @Binding var selected: Set<Int>

    var body: some View {
        AddTickList(title: "\(selected.count) of \(entries.count) videos", empty: "Pick at least one video",
                    rows: entries.map { AddTick(id: $0.index, name: "\($0.index). \($0.title)", note: $0.duration.map { Format.duration($0) } ?? "") },
                    isOn: { selected.contains($0) },
                    set: { i, on in if on { selected.insert(i) } else { selected.remove(i) } },
                    all: { selected = $0 ? Set(entries.map(\.index)) : [] })
    }
}

struct AddTick: Identifiable { let id: Int; var name: String; var note: String }

/// Names with tick boxes, "Select all" and "Select none" (playlist videos, torrent files).
struct AddTickList: View {
    var title: String
    var empty: String
    var rows: [AddTick]
    var isOn: (Int) -> Bool
    var set: (Int, Bool) -> Void
    var all: (Bool) -> Void

    var body: some View {
        let none = !rows.contains { isOn($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Text(none ? empty : title).font(Type.heading).foregroundStyle(none ? Ink.bad : Ink.text).monospacedDigit()
                Spacer()
                Button("Select all") { all(true) }
                Button("Select none") { all(false) }
            }
            .buttonStyle(.inkText)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { r in
                        Toggle(isOn: Binding(get: { isOn(r.id) }, set: { set(r.id, $0) })) {
                            HStack(spacing: 12) {
                                Text(r.name).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(r.note).foregroundStyle(Ink.dim)
                            }
                            .font(Type.body).monospacedDigit()
                        }
                        .toggleStyle(AddCheck()).padding(.vertical, 5)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .frame(height: min(190, CGFloat(rows.count) * 26 + 12))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.softer))
        }
    }
}
