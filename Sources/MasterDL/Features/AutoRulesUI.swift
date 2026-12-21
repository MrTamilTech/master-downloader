import AppKit
import MasterCore
import SwiftUI

/// Edit sheet for one rule.
struct RuleEditor: View {
    @State var rule: DownloadRule
    let categories: [String]
    let targets: [CloudTarget]
    let onSave: (DownloadRule) -> Void
    @Environment(\.dismiss) private var dismiss

    private var badPattern: Bool { !rule.urlRegex.isEmpty && (try? NSRegularExpression(pattern: rule.urlRegex)) == nil }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Rule").font(Type.title).foregroundStyle(Ink.text)
                    field("Name", $rule.name, "", code: false)
                    SettingRow(title: "On") { PlainSwitch("On", $rule.enabled) }

                    SetHead("When all of these match")
                    if !rule.hasConditions { SetNote("Fill in at least one, or the rule never runs.", bad: true) }
                    field("Site contains", $rule.hostContains, "youtube.com")
                    SettingRow(title: "Kind") {
                        Pick(label: "Kind", selection: $rule.kind, options: [("any", "Any"), ("file", "File"), ("video", "Video"), ("audio", "Audio"), ("torrent", "Torrent")])
                    }
                    field("File types", $rule.extensions, "dmg, pkg")
                    field("Link matches pattern", $rule.urlRegex, "/releases/.*\\.zip$")
                    if badPattern { SetNote("This pattern is not a valid regular expression, so the rule never runs.", bad: true) }
                    SettingRow(title: "Size", note: "In MB. 0 means any size") {
                        HStack(spacing: 8) {
                            NumberBox("Smallest size", $rule.minSizeMB, in: 0...999_999, step: 100)
                            Text("to").font(Type.body).foregroundStyle(Ink.dim).fixedSize()
                            NumberBox("Largest size", $rule.maxSizeMB, in: 0...999_999, step: 100)
                        }
                    }

                    SetHead("Then")
                    SettingRow(title: "Save to folder") { FolderPick(label: "folder", path: $rule.folder, empty: "Unchanged") }
                    SettingRow(title: "Category", note: "Used when no folder is chosen") {
                        Pick(label: "Category", selection: $rule.category, options: [("", "Automatic")] + categories.map { ($0, $0) })
                    }
                    SettingRow(title: "Video quality") {
                        Pick(label: "Video quality", selection: $rule.quality, options: [("", "Unchanged"), ("best", "Best")] + ["2160", "1440", "1080", "720", "480"].map { ($0, $0 + "p") })
                    }
                    SettingRow(title: "Video type") { Pick(label: "Video type", selection: $rule.container, options: [("", "Unchanged"), ("mp4", "MP4"), ("mkv", "MKV"), ("webm", "WebM")]) }
                    SettingRow(title: "Audio only, as") { Pick(label: "Audio only, as", selection: $rule.audioFormat, options: [("", "Off")] + ["mp3", "m4a", "opus", "wav", "flac"].map { ($0, $0.uppercased()) }) }
                    SettingRow(title: "Get subtitles") { PlainSwitch("Get subtitles", $rule.subtitles) }
                    SettingRow(title: "Start paused") { PlainSwitch("Start paused", $rule.startPaused) }
                    SettingRow(title: "Speed limit") { Pick.speed("Speed limit", $rule.speedLimit, [512 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20], none: "Unchanged") }
                    field("Rename to", $rule.renameTemplate, "{title}-{date}")
                    SetNote(rule.renameTemplate.isEmpty ? "Words you can use: " + RenameTemplate.tokens.joined(separator: " ") : "Example: " + AutoRuleSummary.preview(rule.renameTemplate))

                    SetHead("When it finishes")
                    SettingRow(title: "Unzip") { PlainSwitch("Unzip", $rule.after.unzip) }
                    SettingRow(title: "Then move the archive to the Trash") { PlainSwitch("Then move the archive to the Trash", $rule.after.deleteArchive) }.modifier(Dimmed(off: !rule.after.unzip))
                    field("Run a command", $rule.after.script, "Command or path of a script")
                    SettingRow(title: "Copy to a folder") { FolderPick(label: "copy folder", path: $rule.after.copyTo) }
                    SettingRow(title: "Move to a folder") { FolderPick(label: "move folder", path: $rule.after.moveTo) }
                    SettingRow(title: "Copy to iCloud Drive") { PlainSwitch("Copy to iCloud Drive", $rule.after.sendToICloud) }
                    SettingRow(title: "Offer AirDrop") { PlainSwitch("Offer AirDrop", $rule.after.airDrop) }
                    SettingRow(title: "Upload to cloud") { CloudPick(selection: $rule.after.cloudTarget, targets: targets) }
                }
                .padding(24)
            }
            Rule()
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.inkSoft).keyboardShortcut(.cancelAction)
                Button("Save") {
                    NSApp.keyWindow?.makeFirstResponder(nil)   // take a number that is still being typed
                    DispatchQueue.main.async { onSave(rule); dismiss() }
                }
                .buttonStyle(.inkPrimary).keyboardShortcut(.defaultAction)
                .disabled(rule.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 580, height: 640)
        .background(Backdrop(clear: false))
    }

    private func field(_ title: String, _ text: Binding<String>, _ prompt: String, code: Bool = true) -> some View {
        SettingRow(title: title) { WordField(label: title, text: text, prompt: prompt, code: code).frame(width: 300) }
    }
}
