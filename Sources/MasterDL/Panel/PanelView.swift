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
            Rule()
            PanelFooter()
        }
        .frame(width: MenuPanel.width)
        .fixedSize(horizontal: false, vertical: true)
        .floatingPaper()
        .overlay {
            if model.dropping { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.mark, lineWidth: 3).allowsHitTesting(false) }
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
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(model.speed > 0 ? Format.speed(model.speed) : active > 0 ? "Starting" : "Nothing running")
                .font(Type.title).monospacedDigit().foregroundStyle(Ink.text).lineLimit(1).fixedSize()
            Text(Self.count(list)).font(Type.body).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1)
            Spacer(minLength: 0)
            clearing
            if canPause {
                Button("Pause all") { m.pauseAll() }.buttonStyle(.inkText).fixedSize()
            } else if canResume {
                Button("Resume all") { m.resumeAll() }.buttonStyle(.inkText).fixedSize()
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
            LazyVStack(spacing: 4) {
                ForEach(list.prefix(20)) { RunningRow(job: $0) }
                if list.count > 20 {
                    Button("\(list.count - 20) more in the window") { PanelActions.openWindow() }.buttonStyle(QuietWord()).padding(.top, 4)
                }
            }
        }
    }

    private func justFinished(_ list: [Job]) -> some View {
        let few = MenuPanel.isMedium ? 6 : 3
        return VStack(alignment: .leading, spacing: 4) {
            GroupTitle(title: "Just finished", note: "Drag out, or click to open").padding(.horizontal, 4).padding(.bottom, 2)
            ForEach(list.prefix(allFinished ? 20 : few)) { FinishedRow(job: $0) }
            MoreLine(total: min(20, list.count), few: few, all: $allFinished)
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
                .background(Ink.soft)
                .opacity(on ? 1 : 0)
            }
            .background(on ? Ink.soft : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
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
        .frame(height: 32)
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

private struct RunningRow: View {
    let job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkerRow(name: job.title, trailing: PanelText.status(job), strokes: JobNets(job: job, live: DownloadManager.shared.networks).strokes, compact: true)
                .modifier(RowWords(words: words))
                .onDrag { NSItemProvider(object: job.outputPath.map { URL(fileURLWithPath: $0) as NSURL } ?? job.url as NSString) }
                .help(PanelText.tip(job))
            if job.status == .failed, let e = job.error {
                Text(e).font(Type.small).foregroundStyle(Ink.bad).lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.bottom, 4)
            }
        }
        .contextMenu { PanelJobMenu(job: job) }
    }

    private var words: [RowWord] {
        let m = DownloadManager.shared
        var w: [RowWord] = []
        switch job.status {
        case .downloading, .queued, .probing, .seeding, .processing: w.append(RowWord(title: "Pause") { m.pause(job.id) })
        case .paused, .scheduled: w.append(RowWord(title: "Resume") { m.resume(job.id) })
        case .failed: w.append(RowWord(title: "Try again") { m.retry(job.id) })
        case .choosing: w.append(RowWord(title: "Choose files") { PanelActions.openWindow(select: job.id) })
        default: break
        }
        w.append(RowWord(title: "Show in Finder") { AppModel.shared.reveal(job) })
        if !job.status.isActive { w.append(RowWord(title: "Remove", help: "Remove from the list. The file stays") { m.remove(job.id) }) }
        return w
    }
}

private struct FinishedRow: View {
    let job: Job
    @State private var copied = false

    var body: some View {
        PlainRow(name: job.title, note: job.status == .canceled ? "Canceled" : job.totalBytes.map { $0 > 1000 ? Format.bytes($0) : "Done" } ?? "Done", words: words) {
            if let p = job.outputPath { PanelActions.open(p) } else { AppModel.shared.reveal(job) }
        }
        .onDrag { NSItemProvider(object: job.outputPath.map { URL(fileURLWithPath: $0) as NSURL } ?? job.url as NSString) }
        .help(job.title)
        .contextMenu { PanelJobMenu(job: job) }
    }

    private var words: [RowWord] {
        var w: [RowWord] = []
        if let p = job.outputPath {
            w.append(RowWord(title: copied ? "Copied" : "Copy", help: "Copy the file, then paste it in Finder or any app") {
                PanelActions.copyFiles([p])
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
            })
        }
        w.append(RowWord(title: "Show in Finder") { AppModel.shared.reveal(job) })
        w.append(RowWord(title: "Remove", help: "Remove from the list. The file stays") { DownloadManager.shared.remove(job.id) })
        return w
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
        .clipShape(RoundedRectangle(cornerRadius: 3))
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
        .background { if over { RoundedRectangle(cornerRadius: 6).fill(Theme.mark.opacity(0.35)).padding(-6) } }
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
            TextField("Paste a link", text: $text).textFieldStyle(.plain).font(Type.body).foregroundStyle(Ink.text)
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
            Button("Open window") { PanelActions.openWindow() }.buttonStyle(.inkText).fixedSize()
        }
        .padding(.horizontal, 16).frame(height: 46)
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
