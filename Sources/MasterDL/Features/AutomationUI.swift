import AppKit
import MasterCore
import SwiftUI

enum AutoUI {
    /// Gives MasterCore the AirDrop sheet (it has no UI of its own). Safe to call many times.
    @MainActor static func install() {
        Automation.airDropHandler = { url in
            NSApp.activate(ignoringOtherApps: true)
            NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [url])
        }
    }

    static func chooseFolder(_ done: (String) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { done(u.path) }
    }
}

/// A row with a folder path and Choose / Clear buttons.
struct AutoFolderRow: View {
    let title: String
    @Binding var path: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            FolderPick(label: title, path: $path)
        }
    }
}

/// Automation page: rules, what happens after a download, renaming and the log.
struct AutomationSettingsSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var log = AutoLog.shared
    @State private var editing: DownloadRule?
    @State private var targets: [CloudTarget] = []
    @State private var said: [SettingID: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetHead(SettingID.rules.info.title)
            SetNote(SettingID.rules.info.note + ".")
            ForEach(Array(model.s.rules.enumerated()), id: \.element.id) { i, rule in ruleRow(i, rule) }
            HStack(spacing: 10) {
                Button("Add a rule") { editing = DownloadRule() }.buttonStyle(.inkSoft)
                Menu {
                    ForEach(DownloadRule.presets, id: \.name) { p in Button(p.name) { addPreset(p) } }
                } label: { Text("Add a ready one") }
                .menuStyle(.button).buttonStyle(.inkSoft).menuIndicator(.hidden).fixedSize()
            }
            .padding(.vertical, 12)
            Rule()
        }
        .padding(.top, -20)
        .anchor(.rules)
        .sheet(item: $editing) { r in
            RuleEditor(rule: r, categories: model.s.categories.map(\.name), targets: targets) { saved in
                if let i = model.s.rules.firstIndex(where: { $0.id == saved.id }) { model.s.rules[i] = saved } else { model.s.rules.append(saved) }
            }
        }
        .onAppear { AutoUI.install() }
        .task { await findTargets() }
        SetHelp(.helpRules, said: said[.helpRules] ?? "", Guides.firstRule {
            guard let p = DownloadRule.presets.first else { return }
            if model.s.rules.contains(where: { $0.name == p.name }) { said[.helpRules] = "This rule is already in your list."; return }
            addPreset(p)
            said[.helpRules] = "Added to your rules."
        })

        SetHead("After every download")
        SetSwitch(.unzip, $model.s.afterDownloadUnzip)
        SetSwitch(.trashArchive, $model.s.afterDownloadActions.deleteArchive).modifier(Dimmed(off: !model.s.afterDownloadUnzip))
        if model.s.afterDownloadUnzip && Tools.find("unar") == nil && Tools.find("7zz") == nil && Tools.find("7z") == nil {
            SetNote("For rar and 7z, paste this in Terminal. It needs Homebrew, from brew.sh.")
            CopyBox(text: "brew install unar").padding(.bottom, 12)
        }
        SetRow(.copyTo) { FolderPick(label: SettingID.copyTo.info.title, path: $model.s.afterDownloadActions.copyTo) }
        SetRow(.moveTo) { FolderPick(label: SettingID.moveTo.info.title, path: $model.s.afterDownloadActions.moveTo) }
        SetField(id: .script, text: $model.s.afterDownloadScript, prompt: "Command or path of a script")
        SetHelp(.helpScript, Guides.script)

        SetHead("Phone and cloud")
        SetSwitch(.icloud, $model.s.afterDownloadActions.sendToICloud)
        SetSwitch(.airdrop, $model.s.afterDownloadActions.airDrop)
        SetRow(.cloud, note: targets.isEmpty ? "No Google Drive, Dropbox or OneDrive folder found on this Mac, and no rclone" : "Files are copied into a folder named Master Downloader, and the cloud app uploads them") {
            CloudPick(selection: $model.s.afterDownloadActions.cloudTarget, targets: targets)
        }
        SetHelp(.helpRclone, said: said[.helpRclone] ?? "", Guides.rclone {
            Task {
                await findTargets()
                said[.helpRclone] = targets.isEmpty ? "Nothing found yet." : "Found: \(targets.map(\.name).joined(separator: ", "))."
            }
        })

        SetHead("Names")
        SetField(id: .renameTemplate, note: model.s.renameTemplate.isEmpty ? nil : "Example: " + AutoRuleSummary.preview(model.s.renameTemplate),
                 text: $model.s.renameTemplate, prompt: "{title}-{date}-{quality}")
        SetHelp(.helpRename, Guides.rename)

        VStack(alignment: .leading, spacing: 0) {
            SetHead(SettingID.autoLog.info.title)
            if log.lines.isEmpty {
                SetNote("Nothing since the app was opened.")
            } else {
                ScrollView {
                    Text(log.lines.suffix(30).joined(separator: "\n")).font(Type.code).foregroundStyle(Ink.dim)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(12)
                }
                .frame(height: 130)
                .background(RoundedRectangle(cornerRadius: 6).fill(Ink.soft))
                .padding(.vertical, 10)
            }
            let file = Paths.logs.appendingPathComponent("automation.log").path
            if FileManager.default.fileExists(atPath: file) { Button("Show the whole log") { Where.reveal(file) }.buttonStyle(.inkText).padding(.bottom, 10) }
            Rule()
        }
        .anchor(.autoLog)
        SetRow(.feeds) { Button("Open the window") { MainWindow.shared.show() }.buttonStyle(.inkSoft) }
    }

    private func ruleRow(_ i: Int, _ rule: DownloadRule) -> some View {
        SettingRow(title: rule.name, note: AutoRuleSummary.text(rule)) {
            HStack(spacing: 14) {
                Button("Up") { model.s.rules.swapAt(i, i - 1) }.buttonStyle(.inkText).disabled(i == 0).accessibilityLabel("Move \(rule.name) up")
                Button("Edit") { editing = rule }.buttonStyle(.inkText).accessibilityLabel("Edit \(rule.name)")
                Button("Remove") { model.s.rules.removeAll { $0.id == rule.id } }.buttonStyle(.inkDanger).accessibilityLabel("Remove \(rule.name)")
                PlainSwitch(rule.name, Binding(get: { rule.enabled }, set: { on in
                    if let at = model.s.rules.firstIndex(where: { $0.id == rule.id }) { model.s.rules[at].enabled = on }
                }))
            }
            .fixedSize()
        }
    }

    private func addPreset(_ p: DownloadRule) {
        var r = p
        r.id = UUID().uuidString
        model.s.rules.append(r)
    }

    /// Looking for rclone runs a program: keep it off the main thread.
    private func findTargets() async { targets = await Task.detached { AutoCloud.detect() }.value }
}

/// Off, a cloud folder on this Mac, or an rclone remote.
struct CloudPick: View {
    @Binding var selection: String
    let targets: [CloudTarget]
    var body: some View {
        Pick(label: SettingID.cloud.info.title, selection: $selection, options: [("", "Off")] + targets.map { ($0.id, $0.name) }, other: { $0 })
    }
}

enum AutoRuleSummary {
    static func text(_ r: DownloadRule) -> String {
        var c: [String] = []
        if !r.hostContains.isEmpty { c.append("site has \(r.hostContains)") }
        if r.kind != "any" { c.append(r.kind) }
        if !r.extensions.isEmpty { c.append(".\(r.extensions.replacingOccurrences(of: " ", with: ""))") }
        if !r.urlRegex.isEmpty { c.append("link matches \(r.urlRegex)") }
        if r.minSizeMB > 0 { c.append("over \(Int(r.minSizeMB)) MB") }
        if r.maxSizeMB > 0 { c.append("under \(Int(r.maxSizeMB)) MB") }
        var a: [String] = []
        if !r.folder.isEmpty { a.append((r.folder as NSString).abbreviatingWithTildeInPath) }
        if !r.quality.isEmpty { a.append(r.quality == "best" ? "best quality" : r.quality + "p") }
        if !r.container.isEmpty { a.append(r.container.uppercased()) }
        if !r.audioFormat.isEmpty { a.append("audio " + r.audioFormat) }
        if r.folder.isEmpty && !r.category.isEmpty { a.append(r.category) }
        if r.subtitles { a.append("subtitles") }
        if r.speedLimit > 0 { a.append("up to \(Format.limit(r.speedLimit))") }
        if r.startPaused { a.append("starts paused") }
        if !r.after.isEmpty { a.append("more when done") }
        if !r.renameTemplate.isEmpty { a.append("renamed") }
        return "When: \(c.isEmpty ? "nothing set, so it never runs" : c.joined(separator: ", ")). Then: \(a.isEmpty ? "nothing" : a.joined(separator: ", "))"
    }

    static func preview(_ template: String) -> String {
        var c = RenameTemplate.Context()
        c.title = "My Video"; c.site = "youtube.com"; c.quality = "1080p"; c.ext = "mp4"; c.id = "3f9a1c2b"; c.kind = "video"; c.n = 42
        return RenameTemplate.render(template, c)
    }
}
