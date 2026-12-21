import AppKit
import ImageIO
import MasterCore
import SwiftUI

/// The panel under the menu bar item: running, just finished, copied, Shelf.
struct PanelView: View {
    @ObservedObject var model: PanelModel
    @ObservedObject private var history = ClipboardHistory.shared
    @ObservedObject private var shelf = Shelf.shared
    var resized: (CGFloat) -> Void
    @State private var contentHeight: CGFloat = 0
    @State private var allFinished = false

    init(model: PanelModel, resized: @escaping (CGFloat) -> Void) {
        self.model = model
        self.resized = resized
    }

    private var running: [Job] { model.jobs.filter { !$0.status.isFinished }.sorted { Self.rank($0) < Self.rank($1) } }
    private var finished: [Job] { model.jobs.filter(\.status.isFinished) }

    var body: some View {
        let running = running, finished = finished
        VStack(spacing: 0) {
            header(running)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        downloads(running).id(PanelSection.downloads)
                        if !finished.isEmpty { justFinished(finished) }
                        CopiedSection(history: history, asked: model.asked == .clipboard).id(PanelSection.clipboard)
                        ShelfSection(shelf: shelf, asked: model.asked == .shelf).id(PanelSection.shelf)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
                .frame(height: min(contentHeight, model.maxHeight - 110))
                .onChange(of: model.asked, initial: true) { _, s in
                    guard let s else { return }
                    DispatchQueue.main.async { reader.scrollTo(s, anchor: .top) }
                }
            }
            if model.picking { PickedFooter(model: model) } else { PanelFooter() }
        }
        .frame(width: MenuPanel.width)
        .fixedSize(horizontal: false, vertical: true)
        .floatingGlass(24)
        .overlay {
            if model.dropping { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Tint.blue.fill, lineWidth: 3).allowsHitTesting(false) }
        }
        .onDrop(of: PanelDrop.types, isTargeted: $model.dropping) { PanelDrop.take($0, onShelf: false) }
        .onExitCommand { MenuPanel.shared.close() }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
    }

    // MARK: header

    private func header(_ list: [Job]) -> some View {
        let active = list.filter(\.status.isActive).count
        let m = DownloadManager.shared
        let canPause = list.contains { ($0.status.isActive && $0.status != .seeding) || $0.status == .queued }
        let canResume = list.contains { $0.status == .paused || $0.status == .failed }
        return HStack(spacing: 9) {
            Text(model.speed > 0 ? Format.speed(model.speed) : active > 0 ? "Starting" : "Nothing running")
                .font(Type.title).monospacedDigit().foregroundStyle(Ink.text).lineLimit(1).fixedSize()
            Text(Self.count(list)).font(Type.body).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1)
            Spacer(minLength: 0)
            if model.picking {
                Button("Select all") { model.picked = Set(model.jobs.map(\.id)) }.buttonStyle(.glass(size: 30)).fixedSize()
                Button("Done") { model.picking = false }.buttonStyle(.glass(size: 30)).fixedSize()
            } else {
                clearing
                if !model.jobs.isEmpty { Button { model.picking = true } label: { Label("Select", systemImage: "checkmark") }.buttonStyle(.glass(.blue, size: 30)).fixedSize() }
                if canPause { IconButton("pause.fill", "Pause all", .glowRound(.amber, size: 30)) { m.pauseAll() } }
                else if canResume { IconButton("play.fill", "Resume all", .glowRound(.green, size: 30)) { m.resumeAll() } }
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
    }

    @ViewBuilder private var clearing: some View {
        if !model.undo.isEmpty {
            Button("Undo clear") { model.undoClear() }.buttonStyle(QuietWord()).fixedSize()
                .help("Put \(model.undo.count) back in the list")
        } else if model.jobs.contains(where: { $0.status.isFinished || $0.status == .failed }) {
            Menu {
                Button("Clear completed") { model.clear(completed: true, failed: false) }
                Button("Clear failed") { model.clear(completed: false, failed: true) }
                Button("Clear completed and failed") { model.clear(completed: true, failed: true) }
                Divider()
                Button("Delete completed files…") { PanelActions.deleteCompletedFiles() }
            } label: { Text("Clear") }
            .menuStyle(.button).buttonStyle(QuietWord()).menuIndicator(.hidden).fixedSize()
            .help("Clear the list. Files stay on disk")
        }
    }

    static func count(_ list: [Job]) -> String {
        let run = list.filter(\.status.isActive).count
        if run > 0 { return "\(run) running" }
        let groups: [(JobStatus, String)] = [(.queued, "waiting"), (.paused, "paused"), (.seeding, "seeding"), (.scheduled, "scheduled"), (.choosing, "waiting for you"), (.failed, "failed")]
        for (s, word) in groups {
            let n = list.filter { $0.status == s }.count
            if n > 0 { return "\(n) \(word)" }
        }
        return ""
    }

    static func rank(_ j: Job) -> Int {
        switch j.status {
        case .downloading, .processing, .probing: 0
        case .choosing: 1
        case .queued, .paused, .scheduled: 2
        case .failed: 3
        default: 4
        }
    }

    // MARK: downloads

    @ViewBuilder private func downloads(_ list: [Job]) -> some View {
        if list.isEmpty {
            Text(model.dropping ? "Drop to download" : "Copy a link, or drop one here.")
                .font(Type.body).foregroundStyle(Ink.dim).padding(.horizontal, 4)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(list.prefix(model.picking ? 200 : 20)) { RunningRow(job: $0, model: model) }
                if list.count > 20, !model.picking {
                    Button("\(list.count - 20) more in the window") { PanelActions.openWindow() }.buttonStyle(QuietWord()).padding(.top, 4)
                }
            }
        }
    }

    private func justFinished(_ list: [Job]) -> some View {
        let few = MenuPanel.isMedium ? 6 : 3
        return VStack(alignment: .leading, spacing: 8) {
            GroupTitle(title: "Just finished", note: "Drag out, or click to open").padding(.horizontal, 4).padding(.bottom, 2)
            ForEach(list.prefix(model.picking ? 200 : allFinished ? 20 : few)) { FinishedRow(job: $0, model: model) }
            if !model.picking { MoreLine(total: min(20, list.count), few: few, all: $allFinished) }
        }
    }
}

// MARK: rows

struct RowWord {
    var title: String
    var help = ""
    var run: @MainActor () -> Void
}

/// Shows what a row can do, in words, when the pointer is on it or the keyboard is in it.
private struct RowWords: ViewModifier {
    var words: [RowWord]
    @State private var hover = false
    @FocusState private var focus: Int?

    func body(content: Content) -> some View {
        let on = hover || focus != nil
        content
            .overlay(alignment: .trailing) {
                HStack(spacing: 12) {
                    ForEach(Array(words.enumerated()), id: \.offset) { i, w in
                        Button(w.title) { w.run() }.buttonStyle(.inkText).focused($focus, equals: i).help(w.help)
                    }
                }
                .fixedSize()
                .padding(.leading, 10).padding(.trailing, 8)
                .frame(maxHeight: .infinity)
                .background(Capsule().fill(Ink.bg).padding(.vertical, 3))
                .opacity(on ? 1 : 0)
            }
            .background(Ink.soft)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .accessibilityActions { ForEach(Array(words.enumerated()), id: \.offset) { _, w in Button(w.title) { w.run() } } }
    }
}

/// Name left, quiet note right; a click (or Return) does the main thing.
private struct PlainRow: View {
    var name: String
    var note = ""
    var picture: String?
    var words: [RowWord]
    var tap: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let picture { CopiedPicture(path: picture) }
            Text(name).font(Type.body.weight(.medium)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(note).font(Type.body).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .modifier(RowWords(words: words))
        .onTapGesture { tap() }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in tap(); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.isEmpty ? name : "\(name), \(note)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
        .accessibilityActions { ForEach(Array(words.enumerated()), id: \.offset) { _, w in Button(w.title) { w.run() } } }
    }
}

/// "Show all 12" / "Show fewer" under a shortened list.
private struct MoreLine: View {
    var total: Int
    var few: Int
    @Binding var all: Bool
    var body: some View {
        if total > few {
            Button(all ? "Show fewer" : "Show all \(total)") { all.toggle() }.buttonStyle(QuietWord()).padding(.horizontal, 8)
        }
    }
}

/// Grey words that darken under the pointer.
struct QuietWord: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(Type.body).foregroundStyle(hover || c.isPressed ? Ink.text : Ink.dim).lineLimit(1)
            .padding(.vertical, 3).contentShape(Rectangle()).onHover { hover = $0 }
    }
}

/// The card of a download in the panel: tick box while choosing, picture, name, one line, buttons.
private struct PanelCard<Line: View, Acts: View>: View {
    let job: Job
    @ObservedObject var model: PanelModel
    var tap: @MainActor () -> Void
    @ViewBuilder var line: Line
    @ViewBuilder var acts: Acts

    var body: some View {
        let on = model.picked.contains(job.id)
        HStack(spacing: 11) {
            if model.picking { Tick(on: on) }
            FileTile(job: job, size: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(job.title).font(Type.heading).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                line
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !model.picking { HStack(spacing: 6) { acts } }
        }
        .padding(.horizontal, 11).padding(.vertical, 10)
        .card(16, glow: job.status.isActive ? Theme.bar(FileLook(job)).glow : nil, picked: on)
        .contentShape(Rectangle())
        .onTapGesture { press() }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in press(); return .handled }
        .onDrag { NSItemProvider(object: job.outputPath.map { URL(fileURLWithPath: $0) as NSURL } ?? job.url as NSString) }
        .help(PanelText.tip(job))
        .contextMenu { PanelJobMenu(job: job) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(job.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityAction { press() }
    }

    private func press() {
        guard model.picking else { tap(); return }
        if model.picked.remove(job.id) == nil { model.picked.insert(job.id) }
    }
}

/// How to remove, as a menu: the panel stays open under it.
private struct PanelRemove: View {
    let job: Job
    var body: some View {
        Menu {
            Button("Remove from list") { DownloadManager.shared.remove(job.id) }
            Button("Remove and move file to Trash…") { PanelActions.trash(job) }
        } label: { Image(systemName: "trash") }
        .menuStyle(.button).buttonStyle(.glassRound(.red, size: 30)).menuIndicator(.hidden).fixedSize()
        .help("Remove").accessibilityLabel("Remove")
    }
}

private struct RunningRow: View {
    let job: Job
    let model: PanelModel

    var body: some View {
        let m = DownloadManager.shared, run = job.status.isActive, known = (job.totalBytes ?? 0) > 0
        PanelCard(job: job, model: model, tap: { PanelActions.openWindow(select: job.id) }) {
            GlowBar(value: job.progress, tint: Theme.bar(FileLook(job)), moving: run, unknown: run && !known, dull: !run).frame(height: 9).accessibilityHidden(true)
            HStack(spacing: 8) {
                Text(PanelText.status(job)).foregroundStyle(job.status == .failed ? Ink.bad : Ink.text).fontWeight(.medium)
                if job.status == .downloading, job.speed > 0, !PanelText.status(job).contains("/s") { Text(Format.speed(job.speed)).foregroundStyle(Ink.dim).fixedSize() }
                Spacer(minLength: 0)
                FolderChip(job: job, brief: true).layoutPriority(-1)
            }
            .font(Type.small).monospacedDigit().lineLimit(1)
            if job.status == .failed, let e = job.error {
                Text(e).font(Type.small).foregroundStyle(Ink.bad).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        } acts: {
            switch job.status {
            case .downloading, .queued, .probing, .seeding, .processing: IconButton("pause.fill", "Pause", .glowRound(.amber, size: 30)) { m.pause(job.id) }
            case .paused, .scheduled: IconButton("play.fill", "Resume", .glowRound(.green, size: 30)) { m.resume(job.id) }
            case .failed: IconButton("arrow.clockwise", "Try again", .glowRound(.green, size: 30)) { m.retry(job.id) }
            case .choosing: IconButton("checklist", "Choose files", .glowRound(.blue, size: 30)) { PanelActions.openWindow(select: job.id) }
            default: EmptyView()
            }
            PanelRemove(job: job)
        }
    }
}

private struct FinishedRow: View {
    let job: Job
    let model: PanelModel
    @State private var copied = false

    var body: some View {
        PanelCard(job: job, model: model, tap: open) {
            HStack(spacing: 8) {
                Text(job.status == .canceled ? "Canceled" : job.size.map { $0 > 1000 ? Format.bytes($0) : "Done" } ?? "Done").foregroundStyle(Ink.dim).fixedSize()
                FolderChip(job: job, brief: true)
            }
            .font(Type.small).monospacedDigit().lineLimit(1)
        } acts: {
            if let p = job.outputPath {
                IconButton(copied ? "checkmark" : "doc.on.doc", "Copy the file, then paste it in Finder or any app", .glassRound(size: 30)) {
                    PanelActions.copyFiles([p])
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                }
                IconButton("arrow.up.forward.app", "Open", .glassRound(.green, size: 30)) { open() }
            }
            IconButton("folder", "Show in Finder", .glassRound(.blue, size: 30)) { AppModel.shared.reveal(job) }
            PanelRemove(job: job)
        }
    }

    private func open() { if let p = job.outputPath { PanelActions.open(p) } else { AppModel.shared.reveal(job) } }
}

/// Takes the place of the footer while downloads are being chosen.
private struct PickedFooter: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        let jobs = model.jobs.filter { model.picked.contains($0.id) }
        let size = jobs.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        HStack(spacing: 9) {
            Text(jobs.isEmpty ? "Tick what you want to remove" : "\(jobs.count) selected").font(Type.name).foregroundStyle(Ink.text)
            if size > 0 { Text(Format.bytes(size)).font(Type.body).foregroundStyle(Ink.dim) }
            Spacer(minLength: 0)
            Menu {
                Button("Remove from list") { model.removePicked() }
                Button(jobs.count > 1 ? "Remove and move files to Trash…" : "Remove and move file to Trash…") { PanelActions.trash(jobs) }
            } label: { Label(jobs.isEmpty ? "Remove" : "Remove \(jobs.count)", systemImage: "trash") }
            .menuStyle(.button).buttonStyle(.glow(.red, size: 38)).menuIndicator(.hidden).fixedSize()
            .disabled(jobs.isEmpty)
        }
        .monospacedDigit()
        .padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 8)
    }
}

/// Right-click menu of a download.
struct PanelJobMenu: View {
    let job: Job

    var body: some View {
        let m = DownloadManager.shared
        if let p = job.outputPath {
            Button("Open") { PanelActions.open(p) }
            Button("Show in Finder") { AppModel.shared.reveal(job) }
            Button("Share…") { PanelShare.show([p]) }
            Button("Add to Shelf") { Shelf.shared.add([URL(fileURLWithPath: p)]) }
        }
        if job.status == .failed { Button("Try again") { m.retry(job.id) } }
        Button("Copy link") { Copying.text(job.url) }
        TorrentJobActions(job: job)
        VideoJobActions(job: job)
        EditorJobActions(job: job)
        Divider()
        Button("Remove from list") { m.remove(job.id) }
        Button("Remove and move file to Trash…", role: .destructive) { PanelActions.trash(job) }
    }
}

// MARK: copied

private struct CopiedSection: View {
    @ObservedObject var history: ClipboardHistory
    var asked: Bool
    @State private var all = false
    @State private var searching = false
    @State private var query = ""
    @State private var keeping = SettingsStore.shared.current.clipboardHistory
    @FocusState private var typing: Bool

    var body: some View {
        let few = MenuPanel.isMedium ? 6 : 3
        if !history.items.isEmpty || !keeping || asked {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Copied").font(Type.heading).foregroundStyle(Ink.text)
                    Spacer(minLength: 0)
                    if !history.items.isEmpty {
                        Text("\(history.items.count) kept").font(Type.body).monospacedDigit().foregroundStyle(Ink.dim)
                        Button(searching ? "Done" : "Search") { searching.toggle(); query = ""; typing = searching }.buttonStyle(QuietWord())
                        if history.items.contains(where: { !$0.pinned }) {
                            Button("Clear") { PanelActions.clearCopied() }.buttonStyle(QuietWord()).help("Clear what you copied. Pinned items stay")
                        }
                    }
                }
                .padding(.horizontal, 4).padding(.bottom, 2)
                if searching { TextField("Search what you copied", text: $query).focused($typing).inkField().padding(.bottom, 4) }
                if !keeping {
                    HStack {
                        Text("Copied things are not being kept.").font(Type.body).foregroundStyle(Ink.dim)
                        Spacer()
                        Button("Keep them") {
                            SettingsStore.shared.update { $0.clipboardHistory = true }
                            ClipboardWatcher.shared.applySettings()
                            keeping = true
                        }.buttonStyle(.inkText)
                    }
                    .padding(.horizontal, 4)
                } else if history.items.isEmpty {
                    Text("Links, text, pictures and files you copy are kept here. Passwords are not.").font(Type.body).foregroundStyle(Ink.dim).padding(.horizontal, 4)
                }
                let list = found
                LazyVStack(spacing: 2) {
                    ForEach(query.isEmpty ? Array(list.prefix(all || asked ? 60 : few)) : list) { ClipRow(item: $0) }
                }
                if !query.isEmpty && list.isEmpty {
                    Text("Nothing copied matches.").font(Type.body).foregroundStyle(Ink.dim).padding(.horizontal, 8)
                } else if query.isEmpty && !asked {
                    MoreLine(total: min(60, list.count), few: few, all: $all)
                }
            }
        }
    }

    private var found: [ClipItem] {
        let sorted = history.items.sorted { ($0.pinned ? 1 : 0, $0.date) > ($1.pinned ? 1 : 0, $1.date) }
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            ($0.text ?? "").localizedCaseInsensitiveContains(query)
                || ($0.fileURLs ?? []).contains { ($0 as NSString).lastPathComponent.localizedCaseInsensitiveContains(query) }
        }
    }
}

private struct ClipRow: View {
    let item: ClipItem
    @State private var copied = false

    private var name: String {
        if item.imagePath != nil { return "Picture" }
        if let f = item.fileURLs { return f.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") }
        let t = String((item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)).replacingOccurrences(of: "\n", with: " ")
        return item.links.first == t || t.lowercased().hasPrefix("magnet:") || t.lowercased().hasPrefix("http") ? PanelText.link(t) : t
    }

    var body: some View {
        PlainRow(name: name, note: copied ? "Copied" : item.pinned ? "Pinned" : item.downloadableLink != nil ? "Get" : "",
                 picture: item.imagePath, words: words) { copyAgain() }
            .help((item.app.map { "Copied from \($0). " } ?? "") + "Click to copy again")
            .contextMenu { ForEach(Array(words.enumerated()), id: \.offset) { _, w in Button(w.title == "Get" ? "Download" : w.title) { w.run() } } }
    }

    private func copyAgain() {
        ClipboardHistory.shared.copy(item)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
    }

    private var words: [RowWord] {
        let h = ClipboardHistory.shared
        var w = [RowWord(title: copied ? "Copied" : "Copy", help: "Copy again") { copyAgain() },
                 RowWord(title: item.pinned ? "Unpin" : "Pin", help: "Pinned items stay when you clear") { h.togglePin(item.id) },
                 RowWord(title: "Remove") { h.remove(item.id) }]
        if let l = item.downloadableLink { w.append(RowWord(title: "Get", help: "Download this link") { CornerCard.shared.offer(link: l) }) }
        return w
    }
}

/// A copied picture is only recognisable by looking at it. Read small, once.
private struct CopiedPicture: View {
    var path: String
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Ink.softer
            if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: 38, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .task(id: path) {
            let p = path
            image = await Task.detached {
                guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary)
            }.value
        }
    }
}

// MARK: shelf

private struct ShelfSection: View {
    @ObservedObject var shelf: Shelf
    var asked: Bool
    @State private var all = false
    @State private var over = false

    var body: some View {
        let few = MenuPanel.isMedium ? 6 : 3
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("Shelf").font(Type.heading).foregroundStyle(Ink.text)
                if !shelf.files.isEmpty {
                    Text("\(shelf.files.count) item\(shelf.files.count == 1 ? "" : "s")").font(Type.body).monospacedDigit().foregroundStyle(Ink.dim)
                }
                Spacer(minLength: 0)
                if shelf.files.isEmpty {
                    Text(over ? "Drop to keep it here" : "Drop files here to keep them handy").font(Type.body).foregroundStyle(Ink.dim)
                } else {
                    Button("Share") { PanelShare.show(shelf.files) }.help("Share all with Messages, Mail, AirDrop and more")
                    Button("Copy") { shelf.copyToPasteboard(shelf.files) }.help("Copy all, then paste in Finder")
                    Button("Zip") { shelf.zip(shelf.files) }.help("Put all in one zip file")
                    Button("Move") { shelf.move(shelf.files) }.help("Move all to a folder")
                    Button("Clear") { shelf.clear() }.help("Empty the Shelf. Files stay on disk")
                }
            }
            .buttonStyle(QuietWord())
            .padding(.horizontal, 4).padding(.bottom, 2)
            LazyVStack(spacing: 2) {
                ForEach(shelf.files.prefix(all || asked ? shelf.files.count : few), id: \.self) { ShelfRow(path: $0) }
            }
            if !asked { MoreLine(total: shelf.files.count, few: few, all: $all) }
        }
        .contentShape(Rectangle())
        .background { if over { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tint.blue.glow.opacity(0.25)).padding(-6) } }
        .onDrop(of: PanelDrop.types, isTargeted: $over) { PanelDrop.take($0, onShelf: true) }
    }
}

private struct ShelfRow: View {
    let path: String

    var body: some View {
        let url = URL(fileURLWithPath: path), shelf = Shelf.shared
        PlainRow(name: url.lastPathComponent, words: [
            RowWord(title: "Quick Look") { QuickLooker.shared.show([url]) },
            RowWord(title: "Share") { PanelShare.show([path]) },
            RowWord(title: "Remove", help: "Take off the Shelf. The file stays") { shelf.remove(path) },
        ]) { PanelActions.open(path) }
            .onDrag { NSItemProvider(object: url as NSURL) }
            .help(path)
            .contextMenu {
                Button("Open") { PanelActions.open(path) }
                Button("Quick Look") { QuickLooker.shared.show([url]) }
                Button("Show in Finder") { PanelActions.finder(path) }
                Button("Share…") { PanelShare.show([path]) }
                Button("AirDrop") { shelf.airDrop([path]) }
                Divider()
                Button("Copy") { shelf.copyToPasteboard([path]) }
                Button("Copy path") { Copying.text(path) }
                Button("Zip") { shelf.zip([path]) }
                Button("Move to…") { shelf.move([path]) }
                Divider()
                Button("Remove from Shelf") { shelf.remove(path) }
            }
    }
}

// MARK: footer

private struct PanelFooter: View {
    @State private var text = ""
    @State private var wrong = false

    var body: some View {
        HStack(spacing: 14) {
            TextField("", text: $text).textFieldStyle(.plain).font(Type.body).foregroundStyle(Ink.text)
                .background(alignment: .leading) {
                    if text.isEmpty { Text("Paste a link").font(Type.body).foregroundStyle(Ink.dim).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .onSubmit(add)
                .onChange(of: text) { wrong = false }
                .accessibilityLabel("Paste a link")
            if wrong { Text("Not a link").font(Type.body).foregroundStyle(Ink.bad).fixedSize() }
            if text.isEmpty {
                Button("Paste") { go(NSPasteboard.general.string(forType: .string) ?? "") }.buttonStyle(QuietWord())
                    .help("Add the link you copied")
            } else {
                Button("Add", action: add).buttonStyle(.inkText)
            }
            Button("Settings") { PanelActions.openSettings() }.buttonStyle(QuietWord()).fixedSize()
            Button("Quit") { AppQuit.now() }.buttonStyle(QuietWord()).fixedSize().help("Stop all downloads and quit")
            Button("Open window") { PanelActions.openWindow() }.buttonStyle(.glow(.blue, size: 30)).fixedSize()
        }
        .padding(.leading, 14).padding(.trailing, 5).frame(height: 40)
        .background(Capsule().fill(Ink.soft)).modifier(Rim(radius: 20))
        .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
    }

    private func add() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let links = Links.extract(from: t)
        if links.count == 1 {
            CornerCard.shared.offer(link: links[0])
            text = ""
        } else if !links.isEmpty || (t.hasPrefix("/") && t.lowercased().hasSuffix(".torrent")) {
            go(t)
        } else {
            wrong = true
        }
    }

    private func go(_ t: String) {
        MenuPanel.shared.close()
        AppModel.shared.openAdd(t)
    }
}
