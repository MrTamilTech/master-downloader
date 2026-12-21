import Foundation

/// Automation: rules, after-download actions, rename templates, feeds, stats.
@MainActor
public enum Automation {
    /// Set by the app (MasterDL) so "AirDrop" works: MasterCore has no UI. Called on the main actor with the finished file.
    public static var airDropHandler: ((URL) -> Void)?

    /// Called once at app launch.
    public static func start() {
        StatsStore.shared.load()
        FeedStore.shared.startPolling()
    }

    /// Called in DownloadManager.add after the link is resolved, before the job is made. May change options.
    /// The matching rule's id travels in `options.ruleID`; makeJob puts it on exactly the job(s) this add creates.
    public static func applyRules(url: String, info: LinkInfo?, options: inout AddOptions) {
        let s = SettingsStore.shared.current
        guard !s.rules.isEmpty else { return }
        let c = AutoRules.candidate(url: url, info: info, options: options)
        guard let rule = AutoRules.firstMatch(s.rules, c) else { return }
        AutoRules.apply(rule, to: &options, kind: c.kind, settings: s)
        AutoLog.shared.add("rule \"\(rule.name)\" applied to \(url)")
        options.ruleID = rule.id
        options.ruleCategory = rule.category
    }

    /// The rule a job was made under: by id, or (older saved jobs) by name.
    static func rule(for job: Job, in rules: [DownloadRule]) -> DownloadRule? {
        guard let v = job.ruleApplied else { return nil }
        return rules.first { $0.id == v } ?? rules.first { $0.name == v }
    }

    /// Called when a job completes (after onJobFinished).
    public static func jobCompleted(_ job: Job) {
        let n = StatsStore.shared.record(job)
        Task { @MainActor in
            await runPipeline(job, n: max(n, 1))
            // Everything that renames or moves the file is done: tell listeners (e.g. Resolve auto-import).
            onPipelineFinished?(DownloadManager.shared.job(job.id) ?? job)
        }
    }

    /// Called on the main actor at the end of the after-download pipeline with the up-to-date job.
    public static var onPipelineFinished: ((Job) -> Void)?

    /// Moves side files (subtitles, transcript) that share the old file's base name so they follow it to `new`.
    /// Returns the updated paths for the job; paths that were not moved are kept as they were.
    static func moveSideFiles(of job: Job, from old: String, to new: String) -> (subs: [String]?, transcript: String?) {
        let fm = FileManager.default
        let oldDir = (old as NSString).deletingLastPathComponent
        let oldBase = ((old as NSString).lastPathComponent as NSString).deletingPathExtension
        let newDir = (new as NSString).deletingLastPathComponent
        let newBase = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
        func move(_ p: String) -> String {
            let name = (p as NSString).lastPathComponent
            guard (p as NSString).deletingLastPathComponent == oldDir, name.hasPrefix(oldBase + "."), fm.fileExists(atPath: p) else { return p }
            var target = newBase + String(name.dropFirst(oldBase.count))
            if (newDir as NSString).standardizingPath == (oldDir as NSString).standardizingPath, target == name { return p }
            if fm.fileExists(atPath: (newDir as NSString).appendingPathComponent(target)) {
                target = FileNames.unique(in: newDir, name: target)
            }
            let dest = (newDir as NSString).appendingPathComponent(target)
            do { try fm.moveItem(atPath: p, toPath: dest); return dest } catch { return p }
        }
        return (job.subtitlePaths?.map(move), job.transcriptPath.map(move))
    }

    /// Records that the job's main file moved from `old` to `new`: outputPath, outputPaths and side files.
    static func recordMove(_ id: String, from old: String, to new: String, moveFolder: Bool) {
        guard let job = DownloadManager.shared.job(id) else { return }
        let sides = moveSideFiles(of: job, from: old, to: new)
        DownloadManager.shared.modify(id) {
            $0.outputPath = new
            if let ps = $0.outputPaths { $0.outputPaths = ps.map { $0 == old ? new : $0 } }
            if $0.subtitlePaths != nil { $0.subtitlePaths = sides.subs }
            if $0.transcriptPath != nil { $0.transcriptPath = sides.transcript }
            if moveFolder { $0.folder = (new as NSString).deletingLastPathComponent }
            $0.filename = (new as NSString).lastPathComponent
        }
    }

    // MARK: after-download pipeline

    /// The actions that apply to a job: global settings plus the matching rule's.
    static func plan(for job: Job, settings s: AppSettings) -> (rename: String, scripts: [String], actions: AfterActions) {
        let rule = Self.rule(for: job, in: s.rules)
        var a = s.afterDownloadActions
        a.unzip = a.unzip || s.afterDownloadUnzip
        var scripts: [String] = []
        if !s.afterDownloadScript.isEmpty { scripts.append(s.afterDownloadScript) }
        if let r = rule {
            a.unzip = a.unzip || r.after.unzip
            a.deleteArchive = a.deleteArchive || r.after.deleteArchive
            a.sendToICloud = a.sendToICloud || r.after.sendToICloud
            a.airDrop = a.airDrop || r.after.airDrop
            if !r.after.copyTo.isEmpty { a.copyTo = r.after.copyTo }
            if !r.after.moveTo.isEmpty { a.moveTo = r.after.moveTo }
            if !r.after.cloudTarget.isEmpty { a.cloudTarget = r.after.cloudTarget }
            if !r.after.script.isEmpty { scripts.append(r.after.script) }
        }
        let rename = (rule?.renameTemplate.isEmpty == false) ? rule!.renameTemplate : s.renameTemplate
        return (rename, scripts, a)
    }

    private static func runPipeline(_ job0: Job, n: Int) async {
        let s = SettingsStore.shared.current
        // The rule name is set by a task that may not have run yet for very fast jobs; re-read the job.
        var job = DownloadManager.shared.job(job0.id) ?? job0
        let p = plan(for: job, settings: s)
        let log = AutoLog.shared
        guard !p.rename.isEmpty || !p.scripts.isEmpty || !p.actions.isEmpty else { return }
        var path = job.outputPath ?? job.filename.map { (job.folder as NSString).appendingPathComponent($0) } ?? ""
        let fm = FileManager.default
        guard !path.isEmpty, fm.fileExists(atPath: path) else { log.add("\"\(job.title)\": output file not found, skipping after-download actions"); return }
        var isDir: ObjCBool = false
        fm.fileExists(atPath: path, isDirectory: &isDir)
        let torrent = job.kind == .torrent

        // 1. rename
        if !p.rename.isEmpty, !isDir.boolValue, !torrent {
            var j2 = job; j2.outputPath = path
            let name = RenameTemplate.render(p.rename, RenameTemplate.context(for: j2, n: n))
            do {
                let new = try await Task.detached { try AutoRunner.rename(path, to: name) }.value
                if new != path {
                    recordMove(job.id, from: path, to: new, moveFolder: false)
                    path = new
                    log.add("renamed to \((new as NSString).lastPathComponent)")
                }
            } catch { log.add("rename failed: \(error.localizedDescription)") }
        }

        // 2. unzip
        if p.actions.unzip, !isDir.boolValue, AutoRunner.isArchive(path) {
            let (dest, msg) = await Task.detached { AutoRunner.unzip(path, deleteArchive: p.actions.deleteArchive) }.value
            log.add("\"\(job.title)\": \(msg)")
            _ = dest
        }

        job = DownloadManager.shared.job(job.id) ?? job
        // 3. scripts
        let env = ["MDL_PATH": path, "MDL_TITLE": job.title, "MDL_URL": job.url, "MDL_KIND": job.kind.rawValue, "MDL_SITE": job.site ?? ""]
        for script in p.scripts {
            let cwd = (path as NSString).deletingLastPathComponent
            let (code, out) = await Task.detached { AutoRunner.runScript(script, env: env, cwd: cwd) }.value
            log.add("script exit \(code)\(out.isEmpty ? "" : ": " + out)")
        }

        // 4. copy / send / move (move last so copies come from the original)
        let a = p.actions
        if !a.copyTo.isEmpty { await transfer(path, a.copyTo, move: false, label: "copied") }
        if a.sendToICloud { await transfer(path, AutoCloud.iCloudFolder, move: false, label: "sent to iCloud Drive") }
        if a.cloudTarget.hasPrefix("folder:") {
            let dest = String(a.cloudTarget.dropFirst(7))
            await transfer(path, (dest as NSString).appendingPathComponent("Master Downloader"), move: false, label: "copied to cloud folder")
        } else if a.cloudTarget.hasPrefix("rclone:") {
            let remote = String(a.cloudTarget.dropFirst(7))
            let (code, out) = await Task.detached { AutoRunner.rcloneCopy(path, remote: remote) }.value
            log.add("rclone \(remote): exit \(code) \(out.prefix(200))")
        }
        if a.airDrop {
            if let h = airDropHandler { h(URL(fileURLWithPath: path)); log.add("AirDrop sheet opened") }
            else { log.add("AirDrop is not available (no UI handler)") }
        }
        if !a.moveTo.isEmpty, !torrent {
            do {
                let new = try await Task.detached { try AutoRunner.transfer(path, toFolder: a.moveTo, move: true) }.value
                recordMove(job.id, from: path, to: new, moveFolder: true)
                log.add("moved to \(new)")
            } catch { log.add("move failed: \(error.localizedDescription)") }
        }
    }

    private static func transfer(_ path: String, _ folder: String, move: Bool, label: String) async {
        do {
            let new = try await Task.detached { try AutoRunner.transfer(path, toFolder: folder, move: move) }.value
            AutoLog.shared.add("\(label): \(new)")
        } catch { AutoLog.shared.add("\(label) failed: \(error.localizedDescription)") }
    }
}
