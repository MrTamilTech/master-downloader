import AppKit
import MasterCore
import SwiftUI

// MARK: settings

/// Torrents page, second half: privacy, player and search sources.
struct TorrentSettingsSection: View {
    @ObservedObject var model: SettingsModel
    @State private var address = SettingsStore.shared.current.torrentBlocklistURL
    @State private var blocklistBusy = false
    @State private var blocklistInfo = TorrentSettingsSection.blocklistSummary()
    @State private var tested: [String: String] = [:]

    var body: some View {
        SetHead("Privacy")
        SetRow(.encryption, note: model.s.torrentEncryption && model.s.torrentEncryptionMode == "require" ? "People without encryption are refused, so downloads can be slower" : nil) {
            Pick(label: SettingID.encryption.info.title, selection: encryptionMode, options: [("prefer", "Prefer"), ("require", "Require"), ("off", "Off")])
        }
        // Saved on Return or Update, so a half-typed address is never fetched.
        SetField(id: .blocklist, note: "Torrents refuse the addresses in this list", text: $address, prompt: "https://", onSubmit: updateBlocklist)
        HStack(spacing: 14) {
            Button(blocklistBusy ? "Updating" : "Update") { updateBlocklist() }.buttonStyle(.inkSoft).disabled(blocklistBusy)
            SetNote(blocklistInfo, bad: blocklistInfo.hasPrefix("Could not"))
        }
        .padding(.top, 10)
        .onDisappear { saveAddress() }
        Rule().padding(.top, 10)
        SetHelp(.helpBlocklist, Guides.blocklist)

        SetHead("Playing")
        SetRow(.player, note: playerHint) {
            Pick(label: SettingID.player.info.title, selection: $model.s.torrentStreamPlayer,
                 options: [("auto", "Automatic"), ("iina", "IINA"), ("vlc", "VLC"), ("quicktime", "QuickTime Player")])
        }

        VStack(alignment: .leading, spacing: 0) {
            SetHead(SettingID.searchSources.info.title)
            SetNote(SettingID.searchSources.info.note + ".")
            ForEach($model.s.torrentSearchSources) { $src in source($src) }
            Button("Add a source") { model.s.torrentSearchSources.append(TorznabSource()) }.buttonStyle(.inkSoft).padding(.vertical, 12)
            Rule()
        }
        .anchor(.searchSources)
        SetHelp(.helpSearch, Guides.torrentSearch)
    }

    private func source(_ src: Binding<TorznabSource>) -> some View {
        let s = src.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                WordField(label: "Name of the source", text: src.name, prompt: "Name, such as Jackett")
                Button("Test") { test(s) }.buttonStyle(.inkText).disabled(s.url.isEmpty)
                Button("Remove") { model.s.torrentSearchSources.removeAll { $0.id == s.id } }.buttonStyle(.inkDanger).accessibilityLabel("Remove \(s.name)")
            }
            WordField(label: "Torznab address", text: src.url, prompt: "Torznab address", code: true)
            SecureField("", text: src.apiKey, prompt: Text("API key").foregroundStyle(Ink.dim)).inkField().accessibilityLabel("API key")
            if let t = tested[s.id] { SetNote(t, bad: !t.hasPrefix("Works") && t != "Testing") }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rule() }
    }

    private func test(_ s: TorznabSource) {
        tested[s.id] = "Testing"
        Task {
            let r = await TorznabClient.search([s], query: "ubuntu")
            tested[s.id] = r.errors.first.map { "No answer from \($0). Check that the helper app is running, and the address and key." }
                ?? "Works. A search for ubuntu found \(r.results.count) results."
        }
    }

    private var encryptionMode: Binding<String> {
        Binding(
            get: { model.s.torrentEncryption ? model.s.torrentEncryptionMode : "off" },
            set: { v in
                if v != "off" { model.s.torrentEncryptionMode = v }
                model.s.torrentEncryption = v != "off"
            })
    }

    private var playerHint: String {
        let found = [("iina", "IINA"), ("vlc", "VLC")].filter { TorrentPlayer.isInstalled($0.0) }.map(\.1)
        return found.isEmpty ? "IINA and VLC are not installed. QuickTime Player plays only mp4 and mov"
            : "Installed: \(found.joined(separator: " and ")). Automatic tries IINA, then VLC, then QuickTime Player"
    }

    private func saveAddress() {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if a != model.s.torrentBlocklistURL { model.s.torrentBlocklistURL = a }
    }

    private func updateBlocklist() {
        guard !blocklistBusy else { return }
        saveAddress()
        blocklistBusy = true
        Task {
            _ = await TorrentBlocklist.refresh()
            while TorrentBlocklist.isUpdating { try? await Task.sleep(nanoseconds: 500_000_000) }   // the engine may have started it first
            blocklistInfo = Self.blocklistSummary()
            blocklistBusy = false
        }
    }

    static func blocklistSummary() -> String {
        if let e = TorrentBlocklist.lastError { return "Could not update: \(e)" }
        guard SettingsStore.shared.current.torrentBlocklistURL.isEmpty == false else { return "No blocklist in use" }
        guard let d = TorrentBlocklist.lastUpdated else { return "Not downloaded yet" }
        return "\(TorrentBlocklist.ruleCount.formatted()) rules, updated \(d.formatted(.relative(presentation: .named)))"
    }
}

// MARK: job menu + player

/// Extra context-menu items for a torrent job (e.g. Play now).
struct TorrentJobActions: View {
    let job: Job

    var body: some View {
        if job.kind == .torrent {
            let videos = Torrent.videoFiles(job)
            if let first = videos.first {
                Button("Play now") { TorrentPlayer.play(job, file: first) }
                if videos.count > 1 {
                    ForEach(videos.prefix(12)) { f in
                        Button("Play \((f.path as NSString).lastPathComponent)") { TorrentPlayer.play(job, file: f) }
                    }
                }
            }
        }
    }
}

@MainActor
enum TorrentPlayer {
    static func appURL(_ id: String) -> URL? {
        let names: [String: String] = ["iina": "IINA.app", "vlc": "VLC.app", "quicktime": "QuickTime Player.app"]
        guard let n = names[id] else { return nil }
        let dirs = ["/Applications", NSHomeDirectory() + "/Applications", "/System/Applications", "/System/Applications/Utilities"]
        return dirs.map { URL(fileURLWithPath: $0).appendingPathComponent(n) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func isInstalled(_ id: String) -> Bool { appURL(id) != nil }

    /// auto → IINA, then VLC, then QuickTime (mp4 / m4v / mov only).
    static func choose(setting: String, fileName: String) -> (URL?, String?) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let qtOK = ["mp4", "m4v", "mov"].contains(ext)
        switch setting {
        case "iina", "vlc":
            if let u = appURL(setting) { return (u, nil) }
            return (nil, "\(setting == "iina" ? "IINA" : "VLC") is not installed. Pick another player in Settings, Torrents.")
        case "quicktime":
            if !qtOK { return (nil, "QuickTime Player cannot play .\(ext) files. Choose IINA or VLC in Settings, Torrents.") }
            return (appURL("quicktime"), nil)
        default:
            if let u = appURL("iina") ?? appURL("vlc") { return (u, nil) }
            if qtOK, let u = appURL("quicktime") { return (u, nil) }
            return (nil, "Install IINA or VLC to play .\(ext) files while they download.")
        }
    }

    static func play(_ job: Job, file: TorrentFileEntry) {
        let name = (file.path as NSString).lastPathComponent
        Task {
            do {
                let (app, problem) = choose(setting: SettingsStore.shared.current.torrentStreamPlayer, fileName: name)
                guard let app else { throw NSError(domain: "MasterDL", code: 1, userInfo: [NSLocalizedDescriptionKey: problem ?? "No player found"]) }
                let url = try await DownloadManager.shared.streamTorrentFile(job.id, fileIndex: file.index)
                try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                let a = NSAlert()
                a.messageText = "Can't play \(name)"
                a.informativeText = error.localizedDescription
                a.runModal()
            }
        }
    }
}
