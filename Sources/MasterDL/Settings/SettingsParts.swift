import AppKit
import MasterCore
import SwiftUI

// Small parts shared by the settings pages. Every row carries a SettingID, so search always finds it.

/// Scroll target and the short highlight after a search.
private struct SettingAnchor: ViewModifier {
    let id: SettingID
    @ObservedObject private var nav = SettingsNav.shared
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let on = nav.flash == id
        content
            .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(Tint.blue.glow.opacity(on ? (scheme == .dark ? 0.5 : 0.35) : 0)).padding(.horizontal, -4).padding(.top, -4).padding(.bottom, 4))
            .animation(.easeOut(duration: 0.3), value: on)
            .id(id)
    }
}

extension View { func anchor(_ id: SettingID) -> some View { modifier(SettingAnchor(id: id)) } }

struct SetRow<Control: View>: View {
    let id: SettingID
    var title: String?
    var note: String?
    @ViewBuilder var control: Control
    init(_ id: SettingID, title: String? = nil, note: String? = nil, @ViewBuilder control: () -> Control) {
        self.id = id; self.title = title; self.note = note; self.control = control()
    }
    var body: some View {
        SettingRow(title: title ?? id.info.title, note: note ?? id.info.note) { control }.anchor(id)
    }
}

struct SetSwitch: View {
    let id: SettingID
    var note: String?
    @Binding var isOn: Bool
    init(_ id: SettingID, _ isOn: Binding<Bool>, note: String? = nil) { self.id = id; _isOn = isOn; self.note = note }
    var body: some View { SetRow(id, note: note) { PlainSwitch(id.info.title, $isOn) } }
}

/// The square switch without visible words (the row already says them), still named for VoiceOver.
struct PlainSwitch: View {
    let label: String
    @Binding var isOn: Bool
    init(_ label: String, _ isOn: Binding<Bool>) { self.label = label; _isOn = isOn }
    var body: some View { Toggle(isOn: $isOn) { EmptyView() }.toggleStyle(.ink).accessibilityLabel(label) }
}

struct SetHead: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(Type.name).foregroundStyle(Ink.text).padding(.top, 30).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
    }
}

/// A line of small text under a row: plain, or red when something went wrong.
struct SetNote: View {
    let text: String
    var bad = false
    init(_ text: String, bad: Bool = false) { self.text = text; self.bad = bad }
    var body: some View {
        Text(text).font(Type.small).foregroundStyle(bad ? Ink.bad : Ink.dim)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).padding(.vertical, 8)
    }
}

/// `HowTo` that search can open, with room for what a step's button answered.
struct SetHelp: View {
    let id: SettingID
    let steps: [Step]
    var said: String = ""
    @ObservedObject private var nav = SettingsNav.shared
    init(_ id: SettingID, said: String = "", _ steps: [Step]) { self.id = id; self.said = said; self.steps = steps }
    var body: some View {
        let open = nav.opened.contains(id)
        VStack(alignment: .leading, spacing: 0) {
            HowTo(title: id.info.title, steps: steps, open: open).id(open)
            if !said.isEmpty { SetNote(said) }
        }
        .anchor(id)
    }
}

/// Choose one of many: a grey box with the current value that opens a menu.
struct Pick<T: Hashable>: View {
    let label: String
    @Binding var selection: T
    let options: [(value: T, title: String)]
    /// Words for a stored value that is not in the list.
    var other: (T) -> String = { "\($0)" }

    private var all: [(value: T, title: String)] {
        options.contains { $0.value == selection } ? options : options + [(selection, other(selection))]
    }
    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(Array(all.enumerated()), id: \.offset) { _, o in Text(o.title).tag(o.value) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { Text(all.first { $0.value == selection }?.title ?? "") }
        .menuStyle(.button).buttonStyle(.inkSoft).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label).accessibilityValue(all.first { $0.value == selection }?.title ?? "")
    }
}

extension Pick where T == Int64 {
    /// Speeds in bytes per second; 0 is `none`.
    static func speed(_ label: String, _ b: Binding<Int64>, _ list: [Int64], none: String?) -> Pick<Int64> {
        Pick(label: label, selection: b, options: (none.map { [(Int64(0), $0)] } ?? []) + list.map { ($0, Format.limit($0)) }, other: Format.limit)
    }
}

/// A number to type or step. Saved on Return, on leaving the field, or with the buttons.
struct NumberBox: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var digits = 0
    var unit = ""
    @State private var text = ""
    @FocusState private var focused: Bool

    init(_ label: String, _ value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1, digits: Int = 0, unit: String = "") {
        self.label = label; _value = value; self.range = range; self.step = step; self.digits = digits; self.unit = unit
    }
    init(_ label: String, _ value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, unit: String = "") {
        self.init(label, Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) }),
                  in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step), unit: unit)
    }

    private var shown: String { value == value.rounded() ? String(Int(value)) : String(format: "%.\(digits)f", value) }

    var body: some View {
        HStack(spacing: 0) {
            stepper("−", -step)
            TextField("", text: $text).textFieldStyle(.plain).font(Type.heading).monospacedDigit().foregroundStyle(Ink.text)
                .multilineTextAlignment(.center).focused($focused)
                .frame(width: max(30, CGFloat(String(Int(range.upperBound)).count + (digits > 0 ? digits + 1 : 0)) * 9 + 6))
                .onSubmit(commit).accessibilityLabel(unit.isEmpty ? label : "\(label), \(unit)")
            if !unit.isEmpty { Text(unit).font(Type.body).foregroundStyle(Ink.dim).padding(.trailing, 4).accessibilityHidden(true) }
            stepper("+", step)
        }
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6).fill(Ink.soft))
        .fixedSize()
        .onAppear { text = shown }
        .onChange(of: value) { _, _ in text = shown }
        .onChange(of: focused) { _, on in if !on { commit() } }
        .onDisappear { commit() }
    }

    private func stepper(_ sign: String, _ by: Double) -> some View {
        Button { commit(); value = min(range.upperBound, max(range.lowerBound, value + by)) } label: {
            Text(sign).font(Type.heading).foregroundStyle(Ink.dim).frame(width: 26, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(by < 0 ? "Less, \(label)" : "More, \(label)")
    }

    private func commit() {
        guard !text.isEmpty, text != shown else { return }
        if let v = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), v.isFinite {
            let to = min(range.upperBound, max(range.lowerBound, digits == 0 ? v.rounded() : v))
            if to != value { value = to }
        }
        text = shown
    }
}

/// A full-width text field under its title.
struct SetField: View {
    let id: SettingID
    var note: String?
    @Binding var text: String
    var prompt = ""
    var code = true
    var onSubmit: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(id.info.title).font(Type.heading).foregroundStyle(Ink.text)
            let n = note ?? id.info.note
            if !n.isEmpty { Text(n).font(Type.small).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 3) }
            WordField(label: id.info.title, text: $text, prompt: prompt, code: code, onSubmit: onSubmit).padding(.top, 9)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rule() }
        .anchor(id)
    }
}

struct WordField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var code = false
    var onSubmit: () -> Void = {}
    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Ink.dim))
            .inkField().font(code ? Type.code : Type.body).onSubmit(onSubmit).accessibilityLabel(label)
    }
}

/// "Off" or a path, with words to choose and clear.
struct FolderPick: View {
    let label: String
    @Binding var path: String
    var empty = "Off"
    var canClear = true

    /// A fixed width for the path, so a long one is shortened and a short one leaves room for the words on the left.
    private static func width(_ path: String) -> CGFloat {
        ceil(((path as NSString).abbreviatingWithTildeInPath as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 4
    }
    var body: some View {
        HStack(spacing: 14) {
            Text(path.isEmpty ? empty : (path as NSString).abbreviatingWithTildeInPath)
                .font(Type.body).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle).frame(width: path.isEmpty ? nil : min(220, Self.width(path)), alignment: .trailing).help(path)
            if canClear && !path.isEmpty { Button("Clear") { path = "" }.buttonStyle(.inkText).accessibilityLabel("Clear \(label)") }
            Button("Choose") { AutoUI.chooseFolder { path = $0 } }.buttonStyle(.inkSoft).accessibilityLabel("Choose \(label)")
        }
        .fixedSize()
    }
}

/// Where things that people must point other apps at really are on this Mac.
enum Where {
    private static var repo: URL {   // debug builds: …/Sources/MasterDL/Settings/SettingsParts.swift -> checkout
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private static func first(_ list: [String?]) -> String? { list.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) } }

    /// The `masterdl` command inside the app.
    static var cli: String {
        let inApp = Bundle.main.bundlePath + "/Contents/Helpers/masterdl"
        let debug = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("masterdl-cli").path
        return first([inApp, debug]) ?? inApp
    }
    /// The unpacked browser extension.
    static var browserExtension: String {
        first([Bundle.main.resourcePath.map { $0 + "/Extension" }, repo.appendingPathComponent("Extension/chrome").path])
            ?? Bundle.main.bundlePath + "/Contents/Resources/Extension"
    }
    static func integration(_ name: String) -> String { EditorPaths.integrations.appendingPathComponent(name).path }

    /// Opened from a disk image or a quarantined download: every path here will stop working later.
    static var temporary: Bool { ["/AppTranslocation/", "/Volumes/"].contains { Bundle.main.bundlePath.contains($0) } }
    static let temporaryNote = "Move Master Downloader to the Applications folder and open it from there first. The folders shown here change when the app moves."

    static func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    static func open(_ link: String) { if let u = URL(string: link) { NSWorkspace.shared.open(u) } }

    /// A path for a shell command, with $HOME so the same text works for anyone.
    static func shell(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "\"$HOME" + path.dropFirst(home.count) + "\"" : "\"" + path + "\""
    }
}
