import AppKit
import MasterCore
import SwiftUI

// MARK: General

struct GeneralPage: View {
    @ObservedObject var model: SettingsModel
    @State private var login = LoginItem.isOn
    @State private var loginError = ""

    private var overwrites: Bool { model.s.duplicateAction == "overwrite" }

    var body: some View {
        SetRow(.downloadFolder) { FolderPick(label: "download folder", path: $model.s.downloadFolder, canClear: false) }
        SetSwitch(.sortFolders, $model.s.sortIntoCategoryFolders)
        SetRow(.duplicates, note: overwrites ? "The new file replaces the old one, and the old one is gone" : "The new file gets a number, like \u{201C}photo (2).jpg\u{201D}") {
            // Older versions also stored "ask", which always kept both.
            Pick(label: SettingID.duplicates.info.title, selection: Binding(get: { overwrites ? "overwrite" : "rename" }, set: { model.s.duplicateAction = $0 }),
                 options: [("rename", "Keep both"), ("overwrite", "Overwrite")])
        }
        SetSwitch(.openWhenDone, $model.s.openWhenDone)
        SetSwitch(.revealWhenDone, $model.s.revealWhenDone)
        SetRow(.concurrent) { NumberBox(SettingID.concurrent.info.title, $model.s.maxConcurrentDownloads, in: 1...20) }

        SetHead("Schedule")
        SetSwitch(.schedule, $model.s.schedule.enabled)
        SetRow(.scheduleHours) {
            HStack(spacing: 8) {
                TimePicker(title: "Start", minutes: $model.s.schedule.startMinute)
                Text("to").font(Type.body).foregroundStyle(Ink.dim)
                TimePicker(title: "Stop", minutes: $model.s.schedule.stopMinute)
            }
        }
        .modifier(Dimmed(off: !model.s.schedule.enabled))
        SetRow(.whenQueueDone) {
            Pick(label: SettingID.whenQueueDone.info.title, selection: $model.s.schedule.whenDone,
                 options: [("none", "Do nothing"), ("sleep", "Sleep"), ("shutdown", "Shut down"), ("quit", "Quit the app")])
        }
        .modifier(Dimmed(off: !model.s.schedule.enabled))

        SetHead("App")
        SetRow(.openAtLogin, note: LoginItem.possible ? nil : "Works once Master Downloader is in the Applications folder and opened from there") {
            PlainSwitch(SettingID.openAtLogin.info.title, Binding(get: { login }, set: setLogin))
        }
        .disabled(!LoginItem.possible)
        .onAppear { login = LoginItem.isOn }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = LoginItem.isOn }
        if LoginItem.waitsForApproval {
            SetNote("macOS wants you to allow this. Switch Master Downloader on in Login Items.")
            Button("Open Login Items") { LoginItem.openSettings() }.buttonStyle(.inkSoft).padding(.bottom, 12)
        }
        if !loginError.isEmpty { SetNote(loginError, bad: true) }
        SetSwitch(.dockIcon, Binding(get: { model.s.showDockIcon }, set: { on in
            model.s.showDockIcon = on
            let w = NSApp.keyWindow
            NSApp.setActivationPolicy(on ? .regular : .accessory)
            // Leaving the Dock hides the app's windows: bring this one back.
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true); w?.makeKeyAndOrderFront(nil) }
        }))
        SetSwitch(.updates, $model.s.checkForUpdates)
        UpdateLine()

        SetHead("Sounds")
        SetSwitch(.sounds, $model.s.sounds)
        SetSwitch(.quietCalls, $model.s.quietDuringCalls)
        SetSwitch(.haptics, $model.s.haptics)
        VStack(alignment: .leading, spacing: 0) {
            Text(SettingID.eventSounds.info.title).font(Type.name).foregroundStyle(Ink.text).padding(.top, 30).padding(.bottom, 2)
            ForEach(Sounds.Kind.allCases, id: \.id) { k in
                let current = Sounds.chosen(k, in: model.s)
                SettingRow(title: k.title) {
                    HStack(spacing: 14) {
                        Button("Play") { Sounds.preview(current) }.buttonStyle(.inkText).disabled(current == "none").accessibilityLabel("Play the sound for \(k.title)")
                        Pick(label: "Sound for \(k.title)", selection: Binding(get: { current }, set: { model.s.eventSounds[k.id] = $0 }),
                             options: [("none", "None")] + Sounds.systemSounds.map { ($0, $0) })
                    }
                }
            }
        }
        .anchor(.eventSounds)
        .modifier(Dimmed(off: !model.s.sounds))
    }

    private func setLogin(_ on: Bool) {
        loginError = LoginItem.set(on) ?? ""
        login = LoginItem.isOn
        model.s.launchAtLogin = login || LoginItem.waitsForApproval
    }
}

/// Rows that only matter while something above them is on.
struct Dimmed: ViewModifier {
    let off: Bool
    func body(content: Content) -> some View { content.disabled(off).opacity(off ? 0.45 : 1) }
}

struct TimePicker: View {
    let title: String
    @Binding var minutes: Int
    var body: some View {
        DatePicker(title, selection: Binding(
            get: { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0) }),
                   displayedComponents: .hourAndMinute)
            .datePickerStyle(.field).labelsHidden().fixedSize().accessibilityLabel(title)
    }
}

// MARK: Networks

struct NetworksPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var engine = EngineState.shared   // battery, caps and usage; changes only while downloading
    @State private var networks = DownloadManager.shared.networks
    @State private var forgot = false

    /// Networks that are switched off or capped but not plugged in now, so they can still be changed.
    private var absent: [String] {
        let here = Set(networks.map(\.name))
        let set = model.s.networkEnabled.filter { !$0.value }.map(\.key) + model.s.networkDataCapGB.filter { $0.value > 0 }.map(\.key)
        return Set(set).subtracting(here).sorted()
    }

    private func note(_ n: NetworkInterfaceInfo) -> String {
        if engine.capReached.contains(n.name) { return "Monthly cap reached. Not used until day \(model.s.networkCapResetDay)" }
        let today = DataCap.shared.todayUsage()[n.name] ?? 0
        return today > 0 ? "\(Format.bytes(today)) today" : "Nothing today"
    }

    var body: some View {
        VStack(spacing: 0) {
            if networks.isEmpty { SetNote("No network found. Connect to Wi-Fi, plug in a cable, or share your phone's connection over USB.") }
            ForEach(networks) { n in
                SettingRow(title: n.displayName, note: note(n)) { networkSwitch(n.name, n.displayName) }
            }
            ForEach(absent, id: \.self) { name in
                let cap = model.s.networkDataCapGB[name] ?? 0
                SettingRow(title: "Network \(name)", note: "Not connected." + (cap > 0 ? " Monthly cap \(cap.formatted()) GB" : "")) { networkSwitch(name, "Network \(name)") }
            }
        }
        .anchor(.networkList)
        .onReceive(DownloadManager.shared.$networks.removeDuplicates()) { networks = $0 }
        SetSwitch(.combine, $model.s.multiNetwork)
        SetRow(.perFile) { NumberBox(SettingID.perFile.info.title, $model.s.maxStreamsPerDownload, in: 1...64) }
        SetRow(.perNetwork) { NumberBox(SettingID.perNetwork.info.title, $model.s.streamsPerNetwork, in: 1...32) }
        SetRow(.speedLimit) {
            Pick.speed(SettingID.speedLimit.info.title, $model.s.globalSpeedLimit, [512 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20, 25 << 20, 50 << 20], none: "No limit")
        }
        SetSwitch(.battery, $model.s.batteryMode, note: engine.onBattery ? "Your Mac is on battery now" : "Your Mac is plugged in now")
        SetRow(.batterySpeed) {
            Pick.speed(SettingID.batterySpeed.info.title, $model.s.batterySpeedLimit, [512 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20], none: nil)
        }
        .modifier(Dimmed(off: !model.s.batteryMode))
        SetSwitch(.hedging, $model.s.hedging)
        SetRow(.retries) { NumberBox(SettingID.retries.info.title, $model.s.retryLimit, in: 1...30) }
        SetRow(.forgetServers) { Button(forgot ? "Forgotten" : "Forget") { HostMemory.reset(); forgot = true }.buttonStyle(.inkSoft) }
        EngineSettingsSection(model: model, networks: networks)
    }

    private func networkSwitch(_ name: String, _ label: String) -> some View {
        PlainSwitch(label, Binding(get: { model.s.isNetworkEnabled(name) }, set: { model.s.networkEnabled[name] = $0 }))
    }
}

// MARK: Video and clips

struct VideoPage: View {
    @ObservedObject var model: SettingsModel
    @State private var tools = DownloadManager.shared.tools
    @State private var installing = false
    @State private var said = ""

    private static let standardTemplate = AppSettings().filenameTemplate

    /// Browsers yt-dlp can read. Arc was offered before, but yt-dlp refuses it.
    private static let browsers = ["chrome", "safari", "firefox", "brave", "edge", "vivaldi", "opera"]

    var body: some View {
        SetRow(.quality) {
            Pick(label: SettingID.quality.info.title, selection: $model.s.defaultQuality,
                 options: [("best", "Best available"), ("2160", "4K")] + ["1440", "1080", "720", "480", "360"].map { ($0, $0 + "p") })
        }
        SetRow(.container) {
            Pick(label: SettingID.container.info.title, selection: $model.s.defaultContainer,
                 options: [("mp4", "MP4"), ("mkv", "MKV"), ("webm", "WebM"), ("any", "Original, unchanged")])
        }
        SetRow(.audioFormat) {
            Pick(label: SettingID.audioFormat.info.title, selection: $model.s.defaultAudioFormat, options: ["mp3", "m4a", "opus", "flac", "wav"].map { ($0, $0.uppercased()) })
        }
        SetSwitch(.preciseClips, $model.s.preciseClips)
        SetRow(.fragments) { NumberBox(SettingID.fragments.info.title, $model.s.concurrentFragments, in: 1...32) }
        SetField(id: .fileTemplate, note: "Example: " + VideoNames.preview(model.s.filenameTemplate), text: $model.s.filenameTemplate, prompt: Self.standardTemplate)
        if !model.s.filenameTemplate.hasSuffix(".%(ext)s") {
            SetNote("Keep .%(ext)s at the end, or files are saved without a type and may not open.", bad: true)
        }
        if model.s.filenameTemplate != Self.standardTemplate {
            Button("Back to the standard name") { model.s.filenameTemplate = Self.standardTemplate }.buttonStyle(.inkText).padding(.vertical, 6)
        }
        SetHelp(.helpTemplate, Guides.videoNames)

        SetHead("Sign-in videos")
        SetRow(.cookies) {
            Pick(label: SettingID.cookies.info.title, selection: $model.s.cookiesBrowser,
                 options: [("", "None")] + Self.browsers.map { ($0, $0.capitalized) }, other: { "\($0.capitalized), not supported" })
        }
        if !model.s.cookiesBrowser.isEmpty && !Self.browsers.contains(model.s.cookiesBrowser) {
            SetNote("yt-dlp cannot read \(model.s.cookiesBrowser.capitalized), so video downloads fail with this choice. Sign in to the site in another browser and choose that one.", bad: true)
        }
        SetHelp(.helpCookies, Guides.cookies(model.s.cookiesBrowser))

        VideoSettingsSection(model: model)

        SetHead("Tools")
        SetRow(.ytdlp, note: tools.ytdlp.map { "Version \(tools.ytdlpVersion ?? "unknown"), \(($0 as NSString).abbreviatingWithTildeInPath)" } ?? "Not installed. Videos need it") {
            Button(installing ? "Working" : tools.ytdlp == nil ? "Install" : "Update") { updateYtdlp() }.buttonStyle(.inkSoft).disabled(installing)
        }
        if !said.isEmpty { SetNote(said) }
        SetSwitch(.ytdlpDaily, $model.s.autoUpdateYtdlp)
        SetRow(.ffmpeg) { toolPath(tools.ffmpeg) }
        SetRow(.jsRuntime) { toolPath(tools.jsRuntime) }
        SetHelp(.helpYtdlp, Guides.ytdlp(update: updateYtdlp))
            .onReceive(DownloadManager.shared.$tools) { tools = $0 }
    }

    private func toolPath(_ p: String?) -> some View {
        Text(p.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not installed").font(Type.body).foregroundStyle(p == nil ? Ink.bad : Ink.dim)
            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .trailing).textSelection(.enabled)
    }

    private func updateYtdlp() {
        guard !installing else { return }
        installing = true
        said = ""
        Task {
            do { said = try await VideoEngine.shared.installOrUpdateYtdlp() } catch {
                said = "yt-dlp could not be updated: \(error.localizedDescription) Check the internet connection and try again."
            }
            installing = false
            DownloadManager.shared.refreshTools()
        }
    }
}

/// Shows what a yt-dlp name template turns into, with sample values.
enum VideoNames {
    static let sample = ["title": "Big Buck Bunny", "id": "aqz-KE-bpKQ", "ext": "mp4", "uploader": "Blender", "channel": "Blender", "upload_date": "20141110",
                         "height": "1080", "resolution": "1920x1080", "duration_string": "10:35", "extractor": "youtube", "playlist_index": "3"]

    static func preview(_ template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"%\((\w+)\)([^A-Za-z%]*)[A-Za-z]"#) else { return template }
        var out = template
        for m in re.matches(in: template, range: NSRange(template.startIndex..., in: template)).reversed() {
            guard let all = Range(m.range, in: template), let key = Range(m.range(at: 1), in: template), let cut = Range(m.range(at: 2), in: template) else { continue }
            var v = sample[String(template[key])] ?? "NA"   // yt-dlp writes NA for words it does not know
            if template[cut].hasPrefix("."), let n = Int(template[cut].dropFirst()) { v = String(v.prefix(n)) }
            out.replaceSubrange(all, with: v)
        }
        return out.replacingOccurrences(of: "%%", with: "%")
    }
}

// MARK: Torrents

struct TorrentsPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        SetRow(.torrentDown) { Pick.speed("Torrent download limit", $model.s.torrentDownloadLimit, [1 << 20, 5 << 20, 10 << 20], none: "No limit") }
        SetRow(.torrentUp) { Pick.speed("Torrent upload limit", $model.s.torrentUploadLimit, [64 << 10, 256 << 10, 1 << 20, 5 << 20], none: "No limit") }
        SetSwitch(.torrentFiles, $model.s.torrentAskFiles)

        SetHead("Sharing")
        SetSwitch(.stopSeeding, $model.s.torrentStopSeedingWhenDone)
        Group {
            SetRow(.seedRatio) { NumberBox(SettingID.seedRatio.info.title, $model.s.torrentSeedRatio, in: 0...5, step: 0.25, digits: 2) }
            SetRow(.seedMinutes) { NumberBox(SettingID.seedMinutes.info.title, $model.s.torrentSeedMinutes, in: 0...1440, step: 15, unit: "min") }
        }
        .modifier(Dimmed(off: model.s.torrentStopSeedingWhenDone))

        SetHead("Finding people")
        SetRow(.torrentPort) { NumberBox("Torrent port", $model.s.torrentPort, in: 1...65535) }
        SetSwitch(.dht, $model.s.torrentDHT)
        SetSwitch(.lsd, $model.s.torrentLSD)
        SetSwitch(.upnp, $model.s.torrentUPnP)
        SetSwitch(.torrentNetworks, $model.s.torrentMultiNetwork)
        TorrentSettingsSection(model: model)
    }
}

// MARK: Copied links

struct CopiedPage: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmClear = false

    var body: some View {
        SetSwitch(.catchLinks, $model.s.watchClipboard)
        SetSwitch(.autoStart, $model.s.clipboardAutoStart).modifier(Dimmed(off: !model.s.watchClipboard))

        SetHead("Corner card")
        SetSwitch(.linkCard, Binding(get: { model.s.linkCardEnabled }, set: { on in
            model.s.linkCardEnabled = on
            if on { CornerCard.shared.start() } else { CornerCard.shared.stop() }
        }))
        Group {
            SetRow(.cardCorner) {
                Pick(label: "Card corner", selection: $model.s.linkCardCorner,
                     options: [("bottomRight", "Bottom right"), ("bottomLeft", "Bottom left"), ("topRight", "Top right"), ("topLeft", "Top left")])
            }
            SetRow(.cardSeconds) { NumberBox(SettingID.cardSeconds.info.title, $model.s.linkCardSeconds, in: 3...30, unit: "s") }
            SetRow(.cardPreview) {
                Button("Show the card") { CornerCard.shared.flash("Master Downloader", detail: "This is how messages appear", symbol: "arrow.down") }.buttonStyle(.inkSoft)
            }
        }
        .modifier(Dimmed(off: !model.s.linkCardEnabled))

        SetHead("Menu bar")
        SetSwitch(.menuProgress, $model.s.menuBarShowsProgress)
        SetRow(.panelSize) { Choice(selection: $model.s.panelSize, options: [("small", "Small"), ("medium", "Medium")]) }
        SetSwitch(.panelHover, $model.s.panelOpensOnHover)
        SetRow(.panelDelay) {
            NumberBox(SettingID.panelDelay.info.title, Binding(get: { (model.s.panelOpenDelay * 1000).rounded() }, set: { model.s.panelOpenDelay = $0 / 1000 }), in: 0...600, step: 20, unit: "ms")
        }
        .modifier(Dimmed(off: !model.s.panelOpensOnHover))
        SetRow(.shelfClear) {
            Pick(label: SettingID.shelfClear.info.title, selection: $model.s.shelfAutoClearDays, options: [(0, "Never"), (1, "1 day"), (7, "7 days"), (30, "30 days")], other: { "\($0) days" })
        }
        SetNote((HotKeyAction.togglePanel.combo(in: model.s.hotkeys).map { "\($0.display) opens or closes the panel from anywhere." } ?? "The panel has no keyboard shortcut now.") + " Change it under Shortcuts.")

        SetHead("Copied items")
        SetSwitch(.history, $model.s.clipboardHistory)
        SetRow(.historySize) { NumberBox(SettingID.historySize.info.title, $model.s.clipboardHistoryLimit, in: 20...2000, step: 20) }
            .modifier(Dimmed(off: !model.s.clipboardHistory))
        SetRow(.clearHistory) { Button("Clear") { confirmClear = true }.buttonStyle(.inkSoft) }
            .confirmationDialog("Clear copied items?", isPresented: $confirmClear) {
                Button("Clear", role: .destructive) { ClipboardHistory.shared.clear() }
            } message: { Text("Everything except pinned items is removed from the list. This cannot be undone.") }
        SetRow(.clipPrivacy) { EmptyView() }
    }
}

// MARK: Look

struct LookPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SettingID.marker.info.title).font(Type.heading).foregroundStyle(Ink.text)
            Text(SettingID.marker.info.note).font(Type.small).foregroundStyle(Ink.dim).padding(.top, 3)
            Choice(selection: $model.s.colourByType, options: [(true, "By kind of file"), (false, "One colour")]).padding(.top, 12)
            HStack(spacing: 10) {
                ForEach(Theme.accents, id: \.self) { a in
                    let on = model.s.accent == a
                    Button { model.s.accent = a } label: {
                        Text(a.capitalized).font(on ? Type.heading : Type.body).foregroundStyle(Ink.onMark)
                            .frame(maxWidth: .infinity).frame(height: 34)
                            .background(Capsule().fill(Theme.accent(a)))
                            .padding(4)
                            .overlay(Capsule().strokeBorder(on ? Ink.text : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 12).padding(.horizontal, -4).modifier(Dimmed(off: model.s.colourByType))
            HStack(spacing: 14) {
                FileTile(.video, size: 40)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Sample video.mp4").font(Type.heading).foregroundStyle(Ink.text)
                    GlowBar(value: 0.7, tint: Theme.bar(.video), moving: true).frame(height: 11)
                }
            }
            .padding(.bottom, 4)
        }
        .padding(14).card(14).padding(.top, 12).padding(.bottom, 8)
        .anchor(.marker)
        SetRow(.theme) {
            Choice(selection: Binding(get: { model.s.theme }, set: { t in
                model.s.theme = t
                NSApp.appearance = t == "light" ? NSAppearance(named: .aqua) : t == "dark" ? NSAppearance(named: .darkAqua) : nil
            }), options: [("system", "Same as the Mac"), ("light", "Light"), ("dark", "Dark")])
        }
    }
}
