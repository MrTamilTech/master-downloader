import AppKit
import MasterCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum TorrentActions {
    private static var window: NSWindow?

    /// File menu → "Create Torrent…".
    static func showCreateTorrent() {
        if let w = window, w.isVisible {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let host = NSHostingController(rootView: CreateTorrentView())
        let w = NSWindow(contentViewController: host)
        w.title = "Create a torrent"
        w.titlebarAppearsTransparent = true
        w.backgroundColor = NSColor(Ink.bg)
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 520, height: 560))
        w.center()
        window = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { window = nil }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

struct CreateTorrentView: View {
    @State private var source: URL?
    @State private var trackers = ""
    @State private var comment = ""
    @State private var isPrivate = false
    @State private var startSeeding = true
    @State private var busy = false
    @State private var message: String?
    @State private var failed = false
    @State private var created: URL?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Make a .torrent file from something on this Mac, send it to people, and they download it from you while you share it.")
                    .font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
                SettingRow(title: source?.lastPathComponent ?? "File or folder", note: source.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? "Nothing chosen yet") {
                    Button(source == nil ? "Choose…" : "Change…", action: choose).buttonStyle(source == nil ? .inkPrimary : .inkSoft)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("Trackers").font(Type.heading)
                    Text(isPrivate ? "A private torrent needs at least one tracker. One address per line."
                        : "Addresses that help people find each other, one per line. Leave it empty and they find each other without one.")
                        .font(Type.small).foregroundStyle(isPrivate && trackerList.isEmpty ? Ink.bad : Ink.dim).fixedSize(horizontal: false, vertical: true)
                    TextEditor(text: $trackers).font(Type.code).scrollContentBackground(.hidden).frame(height: 62)
                        .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Ink.soft)).accessibilityLabel("Trackers, one per line")
                }
                .padding(.vertical, 12)
                Rule()
                SettingRow(title: "Comment", note: "Shown to people who open it.") {
                    TextField("", text: $comment, prompt: Text("Optional")).inkField().frame(width: 230).accessibilityLabel("Comment")
                }
                SettingRow(title: "Private", note: "Only people on your tracker can find it.") { InkToggle("Private", on: $isPrivate) }
                SettingRow(title: "Start sharing right away", note: "Others can download it only while this Mac shares it.") {
                    InkToggle("Start sharing right away", on: $startSeeding)
                }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                if let message { Text(message).font(Type.body).foregroundStyle(failed ? Ink.bad : Ink.dim).lineLimit(3) }
                Spacer(minLength: 0)
                if let created {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([created]) }.buttonStyle(.inkSoft)
                }
                Button(busy ? "Creating" : "Create…", action: create)
                    .buttonStyle(.inkPrimary).keyboardShortcut(.defaultAction)
                    .disabled(source == nil || busy || (isPrivate && trackerList.isEmpty))
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .foregroundStyle(Ink.text).background(Backdrop())
        .frame(width: 520, height: 560)
    }

    private var trackerList: [String] { trackers.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = "Choose"
        if p.runModal() == .OK { source = p.url; message = nil; created = nil }
    }

    private func create() {
        guard let src = source else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = src.lastPathComponent + ".torrent"
        save.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        save.directoryURL = src.deletingLastPathComponent()
        guard save.runModal() == .OK, let out = save.url else { return }

        var req = TorrentEngine.CreateRequest(source: src.path, output: out.path)
        req.trackers = trackerList
        req.isPrivate = isPrivate
        req.comment = comment
        let seed = startSeeding
        busy = true; failed = false; created = nil
        message = "Reading \(src.lastPathComponent)"
        Task {
            do {
                let r = try await Task.detached(priority: .userInitiated) { try TorrentEngine.createTorrent(req) }.value
                created = URL(fileURLWithPath: r.path)
                message = "Created \(out.lastPathComponent) with \(Say.count(r.files, "file")), \(Format.bytes(r.totalSize))"
                if seed {
                    var o = AddOptions()
                    o.folder = src.deletingLastPathComponent().path
                    o.kind = .torrent
                    o.allowDuplicate = true
                    _ = try await DownloadManager.shared.add(url: r.path, options: o)
                    message = (message ?? "") + ". Sharing it now."
                }
            } catch {
                failed = true
                message = error.localizedDescription
            }
            busy = false
        }
    }
}
