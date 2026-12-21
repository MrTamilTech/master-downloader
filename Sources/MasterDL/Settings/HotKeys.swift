import AppKit
import Carbon.HIToolbox
import MasterCore
import SwiftUI

/// A key combo such as "cmd+opt+D", stored in `AppSettings.hotkeys`.
struct KeyCombo: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon: cmdKey | optionKey | controlKey | shiftKey

    private static let names: [String: UInt32] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13, "E": 14,
        "R": 15, "Y": 16, "T": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "O": 31, "U": 32, "[": 33, "I": 34, "P": 35, "return": 36, "L": 37, "J": 38,
        "'": 39, "K": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "N": 45, "M": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109,
        "F11": 103, "F12": 111, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    private static let codes: [UInt32: String] = Dictionary(uniqueKeysWithValues: names.map { ($0.value, $0.key) })

    static func keyName(_ code: UInt32) -> String? { codes[code] }

    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }

    init?(_ s: String) {
        var mods: UInt32 = 0
        var key: UInt32?
        for part in s.split(separator: "+").map(String.init) {
            switch part.lowercased() {
            case "cmd", "command": mods |= UInt32(cmdKey)
            case "opt", "option", "alt": mods |= UInt32(optionKey)
            case "ctrl", "control": mods |= UInt32(controlKey)
            case "shift": mods |= UInt32(shiftKey)
            default:
                key = Self.names[part] ?? Self.names[part.uppercased()]
                if key == nil { key = Self.names.first { $0.key.lowercased() == part.lowercased() }?.value }
            }
        }
        guard let key, mods & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: key, modifiers: mods)
    }

    var stored: String {
        var p: [String] = []
        if modifiers & UInt32(cmdKey) != 0 { p.append("cmd") }
        if modifiers & UInt32(optionKey) != 0 { p.append("opt") }
        if modifiers & UInt32(controlKey) != 0 { p.append("ctrl") }
        if modifiers & UInt32(shiftKey) != 0 { p.append("shift") }
        p.append(Self.keyName(keyCode) ?? "?")
        return p.joined(separator: "+")
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        let k = Self.keyName(keyCode) ?? "?"
        let glyph = ["return": "↩", "tab": "⇥", "space": "Space", "left": "←", "right": "→", "up": "↑", "down": "↓"][k] ?? k
        return s + glyph
    }

    init?(event: NSEvent) {
        let f = event.modifierFlags
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        guard Self.keyName(UInt32(event.keyCode)) != nil else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }
}

/// The global shortcuts the user can set.
enum HotKeyAction: String, CaseIterable, Identifiable {
    case togglePanel, pasteLink, openApp
    var id: String { rawValue }
    var title: String {
        switch self {
        case .togglePanel: "Show or hide the menu bar panel"
        case .pasteLink: "Paste link and download"
        case .openApp: "Open Master Downloader"
        }
    }
    var detail: String {
        switch self {
        case .togglePanel: "The panel under the menu bar icon"
        case .pasteLink: "Downloads the copied link at the best quality. You hear a beep when there is no link"
        case .openApp: "Brings the main window to the front"
        }
    }
    var defaultCombo: KeyCombo? {
        switch self {
        case .togglePanel: KeyCombo(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(cmdKey | optionKey))
        case .pasteLink: KeyCombo(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey))
        case .openApp: nil
        }
    }

    /// Stored "" means the user cleared it; a missing key means the default.
    func combo(in hotkeys: [String: String]) -> KeyCombo? {
        if let v = hotkeys[rawValue] { return v.isEmpty ? nil : KeyCombo(v) }
        return defaultCombo
    }

    @MainActor func run() {
        switch self {
        case .togglePanel:
            MenuPanel.shared.toggle()
        case .openApp:
            MainWindow.shared.show()
        case .pasteLink:
            let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let link = HotKeyAction.firstLink(in: text) else { NSSound.beep(); return }
            AppModel.shared.quickAdd(link, mode: .best, source: .clipboard)
        }
    }

    static func firstLink(in text: String) -> String? {
        if text.lowercased().hasPrefix("magnet:") { return text }
        let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return det?.matches(in: text, range: range).compactMap { $0.url }
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }?.absoluteString
    }
}

/// Registers the global shortcuts from `settings.hotkeys` and re-registers when they change.
@MainActor
final class HotKeys {
    static let shared = HotKeys()
    private var registered: [HotKey] = []
    private var suspended = false

    func apply() {
        registered = []   // deinit unregisters
        guard !suspended else { return }
        let hk = SettingsStore.shared.current.hotkeys
        var used = Set<String>()
        // Shortcuts the person chose come first, so a default can never take their keys.
        let chosen = HotKeyAction.allCases.filter { hk[$0.rawValue] != nil }
        for a in chosen + HotKeyAction.allCases.filter({ hk[$0.rawValue] == nil }) {
            guard let c = a.combo(in: hk), used.insert(c.stored).inserted else { continue }
            if let h = HotKey(keyCode: c.keyCode, modifiers: c.modifiers, action: { Task { @MainActor in a.run() } }) {
                registered.append(h)
            }
        }
    }

    /// While a recorder is listening, the combos must not fire.
    func suspend(_ on: Bool) {
        suspended = on
        apply()
    }
}

/// Click, press a combo; Esc cancels, ⌫ clears.
struct ShortcutRecorder: View {
    var label = "Shortcut"
    let combo: KeyCombo?
    let onSet: (KeyCombo?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button { recording ? stop() : start() } label: {
            Text(recording ? "Press the keys" : (combo?.display ?? "Not set"))
                .font(Type.heading).foregroundStyle(recording ? Ink.onMark : combo == nil ? Ink.dim : Ink.text)
                .frame(minWidth: 92).padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(recording ? Theme.mark : Ink.softer))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click, then press a shortcut with ⌘, ⌥ or ⌃. Esc cancels, ⌫ clears.")
        .accessibilityLabel(label).accessibilityValue(recording ? "Waiting for keys" : combo?.display ?? "Not set")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotKeys.shared.suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch Int(e.keyCode) {
            case kVK_Escape: stop(); return nil
            case kVK_Delete, kVK_ForwardDelete: onSet(nil); stop(); return nil
            default:
                if let c = KeyCombo(event: e), c.modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 {
                    onSet(c); stop()
                } else {
                    NSSound.beep()   // needs ⌘, ⌥ or ⌃
                }
                return nil
            }
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { recording = false; HotKeys.shared.suspend(false) }
    }
}

struct ShortcutsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SetNote("These work in any app. Click one and press the new keys, with ⌘, ⌥ or ⌃ among them. Esc cancels and ⌫ removes the shortcut.")
        ForEach(HotKeyAction.allCases) { a in
            SetRow(a.setting) {
                HStack(spacing: 14) {
                    if model.s.hotkeys[a.rawValue] != nil {
                        Button("Reset") { model.s.hotkeys[a.rawValue] = nil }.buttonStyle(.inkText)
                            .help("Back to \(a.defaultCombo?.display ?? "no shortcut")").accessibilityLabel("Reset \(a.title)")
                    }
                    ShortcutRecorder(label: a.title, combo: a.combo(in: model.s.hotkeys)) { set(a, $0) }
                }
            }
        }
    }

    private func set(_ a: HotKeyAction, _ c: KeyCombo?) {
        var hk = model.s.hotkeys
        if let c {
            // One combo can only drive one action.
            for o in HotKeyAction.allCases where o != a && o.combo(in: hk) == c { hk[o.rawValue] = "" }
            hk[a.rawValue] = c.stored
        } else {
            hk[a.rawValue] = ""
        }
        model.s.hotkeys = hk
    }
}

extension HotKeyAction {
    var setting: SettingID {
        switch self {
        case .togglePanel: .keyPanel
        case .pasteLink: .keyPaste
        case .openApp: .keyOpen
        }
    }
}
