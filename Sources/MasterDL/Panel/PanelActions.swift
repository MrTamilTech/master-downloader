import AppKit
import MasterCore
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Things dropped on the menu bar item or the panel:
/// files go to the Shelf (.torrent is added as a download), links get the link card.
@MainActor
enum PanelDrop {
    static let types: [UTType] = [.fileURL, .url, .plainText]

    static func take(files: [URL], onShelf: Bool) {
        let torrents = onShelf ? [] : files.filter { $0.pathExtension.lowercased() == "torrent" }
        let rest = files.filter { !torrents.contains($0) }
        if !torrents.isEmpty { AppModel.shared.openAdd(torrents.map(\.path).joined(separator: "\n")) }
        guard !rest.isEmpty else { return }
        Shelf.shared.add(rest)
        if torrents.isEmpty { MenuPanel.shared.show(.shelf) }
    }

    static func take(text: String) {
        let links = Links.extract(from: text)
        if links.count == 1 { CornerCard.shared.offer(link: links[0]) } else if !links.isEmpty { AppModel.shared.openAdd(text) }
    }

    /// Menu bar item.
    static func take(_ pb: NSPasteboard) -> Bool {
        if let f = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !f.isEmpty {
            take(files: f, onShelf: false)
            return true
        }
        if let u = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !u.isEmpty {
            take(text: u.map(\.absoluteString).joined(separator: "\n"))
            return true
        }
        guard let s = pb.string(forType: .string), !Links.extract(from: s).isEmpty else { return false }
        take(text: s)
        return true
    }

    /// Panel (SwiftUI).
    static func take(_ providers: [NSItemProvider], onShelf: Bool) -> Bool {
        // Files are collected first: several torrents belong in one Add window.
        let dropped = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !dropped.isEmpty {
            Task { @MainActor in
                var files: [URL] = []
                for p in dropped {
                    let u: URL? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) } }
                    if let u, u.isFileURL { files.append(u) }
                }
                take(files: files, onShelf: onShelf)
            }
            return true
        }
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || p.canLoadObject(ofClass: URL.self) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        if url.isFileURL { take(files: [url], onShelf: onShelf) } else { take(text: url.absoluteString) }
                    }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s else { return }
                    Task { @MainActor in take(text: s) }
                }
            }
        }
        return true
    }
}

/// The macOS share sheet, opened from the panel at the pointer. Kept alive here so a share in progress survives the panel closing.
@MainActor
enum PanelShare {
    private(set) static var open = false
    private static var picker: NSSharingServicePicker?
    private static let watcher = Watcher()

    static func show(_ paths: [String]) {
        guard !paths.isEmpty, let view = NSApp.windows.first(where: { $0 is FloatPanel && $0.canBecomeKey && $0.isVisible })?.contentView, let w = view.window else { return }
        let p = NSSharingServicePicker(items: paths.map { URL(fileURLWithPath: $0) })
        p.delegate = watcher
        picker = p
        open = true
        var at = view.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        at.x = min(max(at.x, 10), view.bounds.width - 10)
        at.y = min(max(at.y, 10), view.bounds.height - 10)
        p.show(relativeTo: NSRect(x: at.x - 1, y: at.y - 1, width: 2, height: 2), of: view, preferredEdge: .minY)
    }

    private final class Watcher: NSObject, NSSharingServicePickerDelegate {
        func sharingServicePicker(_ p: NSSharingServicePicker, didChoose service: NSSharingService?) {
            MainActor.assumeIsolated { PanelShare.open = false }
        }
    }
}

@MainActor
enum PanelActions {
    static func openSettings() {
        MenuPanel.shared.close()
        SettingsOpener.show()
    }

    static func openWindow(select id: String? = nil) {
        MenuPanel.shared.close()
        AppModel.shared.bringToFront()
        if let id { AppModel.shared.selection = [id] }
    }

    static func copyFiles(_ paths: [String]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        ClipboardWatcher.shared.ignoreNextChange()
        Sounds.haptic()
    }

    static func open(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else {
            CornerCard.shared.flash("File not found", detail: "It was moved or deleted", symbol: "questionmark", tint: .red)
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    static func finder(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    /// Moves every completed download's file to the Trash and removes it from the list (asks first).
    static func deleteCompletedFiles() {
        let m = DownloadManager.shared
        let all = m.jobs.filter { $0.status == .completed && $0.outputPath != nil }
        let done = all.filter { $0.kind != .torrent }
        let skipped = all.count - done.count
        guard !done.isEmpty else { return }
        guard ask("Move \(done.count) downloaded file\(done.count == 1 ? "" : "s") to the Trash?",
                  "They are removed from the list too. You can put them back from the Trash."
                      + (skipped > 0 ? " \(skipped) torrent\(skipped == 1 ? "" : "s") \(skipped == 1 ? "is" : "are") kept." : ""),
                  button: "Move to Trash") else { return }
        for j in done { m.remove(j.id, deleteFiles: true) }
        Sounds.haptic()
    }

    static func trash(_ job: Job) {
        guard ask("Move \u{201C}\(job.title)\u{201D} to the Trash?", "It is removed from the list too. You can put the file back from the Trash.", button: "Move to Trash") else { return }
        DownloadManager.shared.remove(job.id, deleteFiles: true)
    }

    static func trash(_ jobs: [Job]) {
        guard jobs.count != 1 else { trash(jobs[0]); return }
        guard !jobs.isEmpty, ask("Move the files of \(jobs.count) downloads to the Trash?", "They are removed from the list too. You can put the files back from the Trash.", button: "Move to Trash") else { return }
        jobs.forEach { DownloadManager.shared.remove($0.id, deleteFiles: true) }
    }

    static func clearCopied() {
        let n = ClipboardHistory.shared.items.filter { !$0.pinned }.count
        guard n > 0 else { return }
        if ask("Clear \(n) copied item\(n == 1 ? "" : "s")?", "This can't be undone. Pinned items stay.", button: "Clear") { ClipboardHistory.shared.clear() }
        MenuPanel.shared.show(.clipboard)
    }

    /// Closes the panel first, so it does not cover the question.
    private static func ask(_ title: String, _ info: String, button: String) -> Bool {
        MenuPanel.shared.close()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// Quick Look for Shelf files.
final class QuickLooker: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLooker()
    private var urls: [URL] = []

    static func isPreview(_ w: NSWindow) -> Bool { w is QLPreviewPanel }

    func show(_ urls: [URL]) {
        self.urls = urls
        guard let p = QLPreviewPanel.shared() else { return }
        NSApp.activate(ignoringOtherApps: true)
        p.dataSource = self
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { urls[index] as NSURL }
}

/// Plain words for the numbers in the panel.
enum PanelText {
    static func left(_ s: Double?) -> String {
        guard let s, s.isFinite, s > 0 else { return "" }
        let t = Int(s)
        if t < 60 { return "\(max(1, t)) s" }
        if t < 3600 { return "\(t / 60) min \(t % 60) s" }
        return t < 86_400 ? "\(t / 3600) h \(t / 60 % 60) min" : "over a day"
    }

    /// Right side of a running row.
    static func status(_ j: Job) -> String {
        switch j.status {
        case .downloading:
            // Merging, cutting, recording: the engine's own words say more than a percentage.
            if let d = j.detail, j.kind == .video || j.kind == .audio, !d.hasPrefix("Downloading") { return d }
            let eta = left(j.eta)
            if j.totalBytes == nil { return j.downloadedBytes > 0 ? Format.bytes(j.downloadedBytes) : "Starting" }
            return "\(Int(j.progress * 100))%" + (eta.isEmpty ? "" : "   " + eta)
        case .failed: return "Failed"
        case .paused: return j.totalBytes == nil ? "Paused" : "\(Int(j.progress * 100))%   Paused"
        default: return j.detail ?? j.status.label
        }
    }

    /// Tooltip: the full name and everything the row has no room for.
    static func tip(_ j: Job) -> String {
        var l = [j.title]
        if j.status == .downloading, j.speed > 0 { l.append(Format.speed(j.speed)) }
        if let t = j.totalBytes, t > 1000, j.status != .completed { l.append("\(Format.bytes(j.downloadedBytes)) of \(Format.bytes(t))") }
        return l.joined(separator: "\n")
    }

    static func link(_ s: String) -> String {
        if s.lowercased().hasPrefix("magnet:") {
            let name = URLComponents(string: s)?.queryItems?.first { $0.name == "dn" }?.value
            return name?.replacingOccurrences(of: "+", with: " ") ?? "Magnet link"
        }
        var t = s
        for p in ["https://", "http://", "www."] where t.lowercased().hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        return t.hasSuffix("/") ? String(t.dropLast()) : t
    }
}
