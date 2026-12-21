import AppKit
import Combine
import MasterCore
import SwiftUI
import UniformTypeIdentifiers


// MARK: - Locations

enum EditorPaths {
    /// Integrations folder: inside the app bundle, or the repo checkout for debug builds.
    static var integrations: URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Integrations", isDirectory: true),
           FileManager.default.fileExists(atPath: r.path) { return r }
        // …/Sources/MasterDL/Features/EditorUI.swift -> repo root
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return repo.appendingPathComponent("Integrations", isDirectory: true)
    }

    static let resolveApp = "/Applications/DaVinci Resolve/DaVinci Resolve.app"
    static let resolveBundleID = "com.blackmagic-design.DaVinciResolve"
    static let masterEditor = "/Applications/Master Editor.app"
    static let masterMask = "/Applications/Master Mask.app"
    static var hasMasterApps: Bool { exists(masterEditor) || exists(masterMask) }
    static var resolveScriptsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility", isDirectory: true)
    }
    static var installedResolveScript: URL { resolveScriptsDir.appendingPathComponent("Master Downloader.py") }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Existing regular media file (not a folder: torrents may finish as a folder).
    static func mediaFile(for job: Job) -> String? {
        guard job.status == .completed, let p = job.outputPath else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else { return nil }
        let ext = (p as NSString).pathExtension
        guard let t = UTType(filenameExtension: ext), t.conforms(to: .audiovisualContent) || t.conforms(to: .image) else { return nil }
        return p
    }

    static func isMaskable(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "mkv", "webm", "avi", "mxf", "jpg", "jpeg", "png", "heic", "webp", "tif", "tiff", "bmp"].contains(ext)
    }
}

// MARK: - DaVinci Resolve

struct ResolveReply {
    var ok = false
    var code = ""
    var error = ""
    var version = ""
    var project = ""
    var appended = false
}

enum ResolveBridge {
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: EditorPaths.resolveBundleID).isEmpty
    }
    static var isInstalled: Bool { EditorPaths.exists(EditorPaths.resolveApp) }

    private static func python() -> String? {
        ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first { EditorPaths.exists($0) }
    }

    /// Runs send_to_resolve.py (external scripting) off the main thread.
    static func run(_ args: [String]) async -> ResolveReply {
        let script = EditorPaths.integrations.appendingPathComponent("resolve/send_to_resolve.py").path
        guard let py = python(), EditorPaths.exists(script) else {
            return ResolveReply(code: "not_installed", error: "python3 or the Resolve helper script was not found.")
        }
        return await Task.detached(priority: .userInitiated) { () -> ResolveReply in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: py)
            p.arguments = [script] + args
            let api = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting"
            var env = ProcessInfo.processInfo.environment
            env["RESOLVE_SCRIPT_API"] = api
            env["RESOLVE_SCRIPT_LIB"] = EditorPaths.resolveApp + "/Contents/Libraries/Fusion/fusionscript.so"
            env["PYTHONPATH"] = api + "/Modules" + (env["PYTHONPATH"].map { ":" + $0 } ?? "")
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            do { try p.run() } catch { return ResolveReply(code: "not_installed", error: "Could not start python3: \(error.localizedDescription)") }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
                return ResolveReply(code: "import_failed", error: "Unexpected answer from the Resolve helper.")
            }
            return ResolveReply(ok: obj["ok"] as? Bool ?? false, code: obj["code"] as? String ?? "",
                                error: obj["error"] as? String ?? "", version: obj["version"] as? String ?? "",
                                project: obj["project"] as? String ?? "", appended: obj["appended"] as? Bool ?? false)
        }.value
    }

    static func status() async -> ResolveReply { await run(["status"]) }
    static func send(_ paths: [String], append: Bool = false) async -> ResolveReply {
        await run(["import"] + (append ? ["--append"] : []) + paths)
    }
}

// MARK: - Master Editor / Master Mask

enum EditorHandoff {
    /// Master Editor (Electron) declares no document types or URL scheme: files only go in through its MCP.
    /// Best effort: open the app and show the file in Finder so it can be dragged in.
    static func openInMasterEditor(_ path: String) {
        let url = URL(fileURLWithPath: EditorPaths.masterEditor)
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Master Mask's bundled CLI (`--cli remove FILE --json`), run in the background; reveals the result.
    static func removeBackground(_ path: String) {
        let exe = EditorPaths.masterMask + "/Contents/MacOS/Master Mask"
        guard EditorPaths.exists(exe) else { return }
        Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["--cli", "remove", path, "--json"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            do { try p.run() } catch {
                await EditorAlert.show("Master Mask could not start", error.localizedDescription)
                return
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            var output: String?
            var failure: String?
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                if let path = o["output"] as? String { output = path }
                if o["event"] as? String == "error" { failure = o["message"] as? String ?? o["error"] as? String }
            }
            if let failure {
                await EditorAlert.show("Master Mask", failure)
            } else if let output, EditorPaths.exists(output) {
                await MainActor.run {
                    NSSound(named: "Glass")?.play()
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: output)])
                }
            } else {
                await EditorAlert.show("Master Mask", "It finished without producing a file.")
            }
        }
    }
}

enum EditorAlert {
    @MainActor static func show(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

// MARK: - Auto import

@MainActor
enum EditorBridge {
    private static var started = false
    private static var warned = false

    /// Called at app launch: auto-imports finished jobs into Resolve when enabled, once automation
    /// (rename / move) has finished so the path is the final one.
    static func start() {
        guard !started else { return }
        started = true
        Automation.onPipelineFinished = { job in autoImport(job) }
    }

    private static func autoImport(_ job: Job) {
        guard SettingsStore.shared.current.resolveImportOnDone, let path = EditorPaths.mediaFile(for: job),
              ResolveBridge.isRunning else { return }
        Task {
            let r = await ResolveBridge.send([path])
            if !r.ok, !warned, r.code != "no_project" {
                warned = true
                EditorAlert.show("Could not import into DaVinci Resolve", r.error)
            }
        }
    }
}

// MARK: - Job context menu

struct EditorJobActions: View {
    let job: Job

    var body: some View {
        if let path = EditorPaths.mediaFile(for: job) {
            let resolve = ResolveBridge.isInstalled
            let editor = EditorPaths.exists(EditorPaths.masterEditor)
            let mask = EditorPaths.exists(EditorPaths.masterMask) && EditorPaths.isMaskable(path)
            if resolve || editor || mask {
                Divider()
                if resolve {
                    Button("Send to DaVinci Resolve") { send(path) }
                }
                if editor {
                    Button("Open in Master Editor") { EditorHandoff.openInMasterEditor(path) }
                }
                if mask {
                    Button("Remove background with Master Mask") { EditorHandoff.removeBackground(path) }
                }
                Divider()
            }
        }
    }

    private func send(_ path: String) {
        Task { @MainActor in
            let r = await ResolveBridge.send([path])
            if r.ok { NSSound(named: "Glass")?.play() } else { EditorAlert.show("DaVinci Resolve", r.error) }
        }
    }
}

// MARK: - Settings

/// Phone and editors page, second half: Resolve, Premiere, After Effects and the author's own editors.
struct EditorSettingsSection: View {
    @ObservedObject var model: SettingsModel
    @State private var resolve: ResolveReply?
    @State private var checking = false
    @State private var resolveNote = ""
    @State private var aeNote = ""
    @State private var tokenNote = ""

    private var scriptInstalled: Bool { EditorPaths.exists(EditorPaths.installedResolveScript.path) }

    var body: some View {
        SetHead("DaVinci Resolve")
        SetRow(.resolveStatus, note: statusText) {
            Button(checking ? "Checking" : "Check") { Task { await check() } }.buttonStyle(.inkSoft).disabled(checking || !ResolveBridge.isInstalled)
        }
        .task { if ResolveBridge.isRunning { await check() } }
        SetRow(.resolveScript, note: scriptInstalled ? "Installed. Open it from Workspace, Scripts, Master Downloader" : "Not installed. Works in the free version too") {
            Button(scriptInstalled ? "Install again" : "Install") { installResolveScript() }.buttonStyle(.inkSoft)
        }
        if !resolveNote.isEmpty { SetNote(resolveNote) }
        SetSwitch(.resolveAuto, $model.s.resolveImportOnDone)
        SetHelp(.helpResolve, Guides.resolve(install: installResolveScript))

        SetHead("Other apps")
        Rule()
        SetHelp(.helpPremiere, said: tokenNote, Guides.premiere(copyToken: copyToken))
        SetHelp(.helpAfterEffects, said: aeNote, Guides.afterEffects(install: installAfterEffects))
        SetHelp(.helpRaycast, Guides.raycast())
        SetHelp(.helpShortcutsApp, Guides.shortcutsApp())
        if EditorPaths.hasMasterApps { SetRow(.masterApps, note: mastersNote) { EmptyView() } }
    }

    private var mastersNote: String {
        let e = EditorPaths.exists(EditorPaths.masterEditor), m = EditorPaths.exists(EditorPaths.masterMask)
        guard e || m else { return "Not installed. When they are in Applications, finished downloads can be sent to them" }
        return "Master Editor is \(e ? "" : "not ")installed and Master Mask is \(m ? "" : "not ")installed. Finished downloads offer Open in Master Editor, which opens the app and shows the file to drag in, "
            + "and Remove background with Master Mask, which runs Master Mask and then shows the result"
    }

    private var statusText: String {
        guard ResolveBridge.isInstalled else { return "DaVinci Resolve is not installed" }
        if checking { return "Asking Resolve" }
        guard let r = resolve else { return ResolveBridge.isRunning ? "Not checked yet" : "Resolve is not running" }
        if r.ok { return "Connected to Resolve \(r.version)" + (r.project.isEmpty ? "" : ", project \u{201C}\(r.project)\u{201D}") }
        return r.code == "not_running" ? "Resolve is not running" : r.error
    }

    private func check() async {
        guard ResolveBridge.isInstalled else { resolve = nil; return }
        checking = true
        resolve = await ResolveBridge.status()
        checking = false
    }

    private func installResolveScript() {
        let src = EditorPaths.integrations.appendingPathComponent("resolve/Master Downloader.py")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: EditorPaths.resolveScriptsDir, withIntermediateDirectories: true)
            let dst = EditorPaths.installedResolveScript
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
            resolveNote = "Installed. In Resolve open Workspace, Scripts, Master Downloader. Restart Resolve if it is not there yet."
        } catch {
            resolveNote = "The script could not be installed: \(error.localizedDescription)"
        }
    }

    private func installAfterEffects() {
        let src = EditorPaths.integrations.appendingPathComponent("aftereffects/Master Downloader.jsx")
        let fm = FileManager.default
        let apps = ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasPrefix("Adobe After Effects") }.sorted()
        var done: [String] = []
        var blocked: [String] = []
        for a in apps {
            let dir = URL(fileURLWithPath: "/Applications/\(a)/Scripts/ScriptUI Panels", isDirectory: true)
            guard fm.fileExists(atPath: dir.path) else { continue }
            let dst = dir.appendingPathComponent("Master Downloader.jsx")
            if fm.isWritableFile(atPath: dir.path) {
                try? fm.removeItem(at: dst)
                if (try? fm.copyItem(at: src, to: dst)) != nil { done.append(a); continue }
            }
            blocked.append(a)
        }
        if apps.isEmpty {
            aeNote = "After Effects is not in the Applications folder. Finder shows the panel file: copy it into Scripts, ScriptUI Panels, inside your After Effects folder."
        } else if !blocked.isEmpty || done.isEmpty {
            aeNote = (done.isEmpty ? "" : "Installed in \(done.joined(separator: ", ")). ")
                + "macOS did not allow writing to \(blocked.isEmpty ? "the Scripts folder" : blocked.joined(separator: ", ")). Finder shows the panel file: copy it into Scripts, ScriptUI Panels, type your Mac password, then restart After Effects."
        } else {
            aeNote = "Installed in \(done.joined(separator: ", ")). Restart After Effects, then open Window, Master Downloader.jsx."
        }
        if done.isEmpty || !blocked.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([src]) }
    }

    private func copyToken() {
        guard !APIServer.shared.token.isEmpty else { tokenNote = "The key is not ready yet. Open the app again and retry."; return }
        Copying.text(APIServer.shared.token)
        tokenNote = "The key is copied. Paste it in the Premiere panel."
    }
}
