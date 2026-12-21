import AppKit
import MasterCore
import SwiftUI
import UserNotifications

@main
struct MasterDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        // scripts/install-mac.sh asks this before it replaces the old app: an answer means every bundled library loads on this Mac.
        if CommandLine.arguments.contains("--version") { print(APIServer.version); exit(0) }
    }

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(DownloadManager.shared)
                .environmentObject(AppModel.shared)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Links…") { AppModel.shared.bringToFront(); if AppModel.shared.addRequest == nil { AppModel.shared.openAdd() } }
                    .keyboardShortcut("n")
                Button("Create Torrent…") { TorrentActions.showCreateTorrent() }
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { i, p in
                    Button("Show \(p.title)") { MainWindow.shared.show(); AppModel.shared.page = p }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
                Button("Find a Download") { MainWindow.shared.show(); AppModel.shared.page = .downloads; DispatchQueue.main.async { NotificationCenter.default.post(name: .focusBar, object: nil) } }
                    .keyboardShortcut("f")
                Divider()
                Button("Show Menu Bar Panel") { MenuPanel.shared.toggle() }
            }
        }
    }
}

extension Notification.Name { static let focusBar = Notification.Name("MasterDLFocusBar") }

/// Paste anywhere in the window (not in a text field) adds the copied links.
final class LinkWindow: NSWindow {
    @objc func paste(_ sender: Any?) {
        // With the Add sheet open this would throw away what was chosen in it.
        guard AppModel.shared.addRequest == nil, AppModel.shared.newLink == nil, attachedSheet == nil else { return }
        let b = NSPasteboard.general
        let files = (b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).filter { $0.pathExtension.lowercased() == "torrent" }
        let text = files.isEmpty ? b.string(forType: .string) ?? "" : files.map(\.path).joined(separator: "\n")
        if files.isEmpty, !LinkText.hasLink(text) {
            AppModel.shared.showToast("There is no link on the clipboard")
        } else { AppModel.shared.openAdd(text) }
    }
}

/// The main window is created by hand so the menu bar, the corner card and the API can all summon it.
/// Closing it throws the whole view tree away: nothing is drawn in the background.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    static let shared = MainWindow()
    private(set) var window: NSWindow?

    func show() {
        if window == nil { window = make() }
        // Back from the menu bar: the Dock icon returns (unless it is turned off in Settings).
        if SettingsStore.shared.current.showDockIcon { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        WindowFeed.shared.visible = true
        window?.makeKeyAndOrderFront(nil)
    }

    func make() -> NSWindow {
        let host = NSHostingController(rootView: MainView()
            .environmentObject(WindowFeed.shared)
            .environmentObject(DownloadManager.shared)
            .environmentObject(AppModel.shared))
        host.sizingOptions = [.minSize]
        let w = LinkWindow(contentViewController: host)
        w.identifier = NSUserInterfaceItemIdentifier("main")
        w.title = "Master Downloader"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        // An empty toolbar only makes the title bar as tall as our own top line.
        w.toolbar = NSToolbar(identifier: "main")
        w.toolbarStyle = .unified
        w.titlebarSeparatorStyle = .none
        w.backgroundColor = NSColor(Ink.bg)
        w.setContentSize(NSSize(width: 860, height: 720))
        w.contentMinSize = NSSize(width: 620, height: 420)
        w.isReleasedWhenClosed = false
        w.center()
        w.setFrameAutosaveName("MasterDownloaderWindow")
        w.delegate = self
        return w
    }

    func windowDidChangeOcclusionState(_ n: Notification) {
        WindowFeed.shared.visible = window?.occlusionState.contains(.visible) ?? false
    }

    func windowWillClose(_ n: Notification) {
        guard let w = window, n.object as? NSWindow === w else { return }
        WindowFeed.shared.visible = false
        AppModel.shared.addRequest = nil
        AppModel.shared.newLink = nil
        w.saveFrame(usingName: "MasterDownloaderWindow")
        w.setFrameAutosaveName("")
        w.delegate = nil
        window = nil
        // After AppKit is done closing it, drop the views even if something still holds the window.
        DispatchQueue.main.async { w.contentViewController = nil }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Opened by macOS at login: start quietly in the menu bar.
    private var openedAtLogin: Bool {
        let e = NSAppleEventManager.shared().currentAppleEvent
        return e?.eventID == kAEOpenApplication && e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let quiet = openedAtLogin || CommandLine.arguments.contains("--background")
        // Info.plist starts us without the allocator's cache of large blocks, which held over 100 MB after a
        // fast download. Helper programs such as ffmpeg keep the normal behaviour.
        unsetenv("MallocLargeCache")
        // With a mouse, macOS draws a solid white track beside every list, which cuts through the glass.
        // Thin bars that show while scrolling, unless the person asked for them always.
        if UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleShowScrollBars"] as? String != "Always" {
            UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars")
        }
        // The bundled OpenSSL looks for root certificates in Homebrew's folder, which most Macs do not have:
        // clips and https trackers would fail there. macOS keeps its own list here.
        setenv("SSL_CERT_FILE", "/etc/ssl/cert.pem", 0)
        guard EngineExtras.appDidLaunch() else { AppQuit.now(); return }
        Automation.start()
        AutoUI.install()
        EditorBridge.start()
        let s = SettingsStore.shared.current
        NSApp.setActivationPolicy(s.showDockIcon ? .regular : .accessory)
        applyAppearance()

        let m = DownloadManager.shared
        m.onJobFinished = { job in
            Sounds.play(job.video?.isClip == true ? .clipReady : .done)
            AppModel.shared.notify(job)
            CornerCard.shared.flash("Done", detail: job.title, symbol: "checkmark.circle.fill", tint: .green)
            let st = SettingsStore.shared.current
            if st.openWhenDone { AppModel.shared.openFile(job) }
            if st.revealWhenDone { AppModel.shared.reveal(job) }
        }
        m.onJobFailed = { job in
            Sounds.play(.failed)
            AppModel.shared.notify(job, failed: true)
            CornerCard.shared.flash("Failed", detail: job.title, symbol: "exclamationmark.triangle.fill", tint: .red)
        }
        m.onNeedsChoice = { job in
            CornerCard.shared.flash("Choose files", detail: job.title, symbol: "checklist", tint: .yellow)
            AppModel.shared.show(job.id)
        }
        m.onQueueDrained = {
            PowerActions.queueFinished()
        }

        APIServer.shared.onOpen = { url, action, start, title, referrer, cookies in
            AppModel.shared.open(url: url, action: action, startAt: start, title: title, referrer: referrer, cookies: cookies)
        }
        APIServer.shared.start()
        RemoteServer.shared.start()

        MenuPanel.shared.start()
        CornerCard.shared.start()
        HotKeys.shared.apply()
        ClipboardWatcher.shared.start()

        // A bare debug binary (no .app bundle) has no notification center; it would crash.
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURLEvent(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        // SwiftUI opens the Settings scene at launch when an app has no other window scene: close it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            Self.closeStraySettings()
            if !quiet { MainWindow.shared.show() }
        }

        if s.autoUpdateYtdlp || Tools.ytdlp == nil { ToolUpdater.scheduleDaily() }
        UpdateNotice.shared.start()
    }

    func applyAppearance() {
        switch SettingsStore.shared.current.theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let u = URL(string: s) else { return }
        AppModel.shared.handleURL(u)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { AppModel.shared.handleURL($0) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainWindow.shared.show()
            // SwiftUI also opens the Settings scene on a reopen with no windows: close it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Self.closeStraySettings(); MainWindow.shared.show() }
        }
        return true
    }

    static func closeStraySettings() {
        // The Settings window: ours is titled "Settings"; macOS may still call it by the app name.
        for w in NSApp.windows {
            let id = w.identifier?.rawValue.lowercased() ?? ""
            if id.contains("settings") || String(describing: type(of: w)).contains("Settings") || w.title == "Settings" { w.close() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quit from the Dock or ⌘Q keeps downloads running: the windows close, the Dock icon goes,
    /// and the app stays in the menu bar. A real quit: the menu bar panel, "quit when
    /// done", or logout / restart / shut down (macOS adds a quit reason to those).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let systemQuit = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        if AppQuit.requested || systemQuit { return .terminateNow }
        for w in NSApp.windows where w.isVisible && w.styleMask.contains(.titled) { w.close() }
        NSApp.setActivationPolicy(.accessory)
        CornerCard.shared.flash("Still running", detail: "Quit from the menu bar icon", symbol: "arrow.down.to.line", tint: .white)
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        DownloadManager.shared.shutdown()
        ClipboardHistory.shared.save()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let path = response.notification.request.content.userInfo["path"] as? String ?? ""
        if !path.isEmpty {
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
    }
}

/// A real quit (everything else only hides the app to the menu bar).
@MainActor
enum AppQuit {
    static var requested = false
    static func now() { requested = true; NSApp.terminate(nil) }
}

/// "When everything is done": sleep / shut down / quit (Schedule settings).
@MainActor
enum PowerActions {
    static func queueFinished() {
        let s = SettingsStore.shared.current.schedule
        guard s.enabled else { return }
        switch s.whenDone {
        case "sleep": run("tell application \"System Events\" to sleep")
        case "shutdown": run("tell application \"System Events\" to shut down")
        case "quit": AppQuit.now()
        default: break
        }
    }

    private static func run(_ script: String) {
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
    }
}

/// Keeps yt-dlp fresh (sites change often).
enum ToolUpdater {
    @MainActor static func scheduleDaily() {
        // First launch on a Mac without yt-dlp: fetch it from yt-dlp's GitHub releases.
        if Tools.ytdlp == nil {
            Task.detached(priority: .utility) {
                _ = try? await VideoEngine.shared.installOrUpdateYtdlp()
                await DownloadManager.shared.refreshTools()
            }
            return
        }
        let key = "lastYtdlpUpdate"
        let last = UserDefaults.standard.double(forKey: key)
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        // Only self-update our own managed copy; Homebrew's copy is updated by brew.
        guard FileManager.default.isExecutableFile(atPath: Paths.bin.appendingPathComponent("yt-dlp_macos").path) else { return }
        Task.detached(priority: .background) {
            _ = try? await VideoEngine.shared.installOrUpdateYtdlp()
            await DownloadManager.shared.refreshTools()
        }
    }
}
