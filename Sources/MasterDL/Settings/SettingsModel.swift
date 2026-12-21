import AppKit
import MasterCore
import ServiceManagement
import SwiftUI

/// Edits a copy of the settings and saves on every change.
@MainActor
final class SettingsModel: ObservableObject {
    private var loading = false

    @Published var s: AppSettings = SettingsStore.shared.current {
        didSet {
            guard !loading else { return }
            SettingsStore.shared.replace(s)
            if s.hotkeys != oldValue.hotkeys { HotKeys.shared.apply() }
            DownloadManager.shared.applySettings()
            CornerCard.shared.applySettings(); MenuPanel.shared.applySettings()
            UserDefaults.standard.set(s.accent, forKey: "accent")
        }
    }

    /// Other windows change settings too: take theirs before editing, or our old copy would undo them.
    func reload() {
        loading = true
        s = SettingsStore.shared.current
        loading = false
    }
}

/// Which page is open, and which setting a search just jumped to.
@MainActor
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    @Published var page: SettingsPage = .general
    @Published private(set) var flash: SettingID?
    @Published private(set) var opened: Set<SettingID> = []
    @Published private(set) var jumps = 0
    private(set) var target: SettingID?

    /// Turns to the setting's page, scrolls to it and marks it for a moment. Steps open by themselves.
    func go(_ id: SettingID) {
        page = id.info.page
        if id.isHelp { opened.insert(id) }
        target = id
        flash = id
        jumps += 1
        let n = jumps
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if jumps == n { flash = nil }
        }
    }

    func show(_ p: SettingsPage) { page = p; target = nil; flash = nil }
}

/// "Open at login" through macOS's own login items.
@MainActor
enum LoginItem {
    /// Login items point at an app bundle; a bare binary has none to offer.
    static var possible: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }
    static var isOn: Bool { possible && SMAppService.mainApp.status == .enabled }
    static var waitsForApproval: Bool { possible && SMAppService.mainApp.status == .requiresApproval }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Returns what went wrong, or nil.
    static func set(_ on: Bool) -> String? {
        guard possible else { return "This copy is not running as an app. Open Master Downloader from the Applications folder and try again." }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            if on && waitsForApproval { return nil }
            return "macOS did not accept the change: \(error.localizedDescription) You can also add the app yourself in System Settings, General, Login Items."
        }
    }
}
