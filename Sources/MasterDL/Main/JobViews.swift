import MasterCore
import SwiftUI

/// The top of a download's card: tick box, picture, name, what is happening, its folder, and its buttons.
struct JobRow: View {
    let job: Job
    let nets: [NetworkInterfaceInfo]
    let picked: Bool
    let open: Bool
    /// Width of the card, to know which words fit.
    let room: CGFloat
    private var app: AppModel { .shared }
    private var m: DownloadManager { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Button { app.tick(job.id) } label: { Tick(on: picked).padding(6).contentShape(Rectangle()) }
                    .buttonStyle(.plain).padding(-6)
                    .help(picked ? "Untick" : "Tick, to do something with several at once")
                    .accessibilityLabel("Tick \(job.title)").accessibilityAddTraits(picked ? .isSelected : [])
                FileTile(job: job, size: job.isNow ? 60 : 48)
                if job.isNow { nowRow } else { doneRow }
            }
            .frame(minHeight: job.isNow ? 64 : 50)
            if let ask = asks {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(ask.say).font(Type.body).foregroundStyle(ask.bad ? Ink.bad : Ink.text).lineLimit(3).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                    if job.status == .choosing { Button("Choose files") { app.picking = false; app.picked.set(job.id); app.expanded = job.id }.buttonStyle(.glow(.blue)) }
                    if job.status == .failed, DownloadManager.canRefreshLink(job) {
                        Button("Use a new link") { app.newLink = job }.buttonStyle(.glass(.blue)).help("Carries on from where it stopped, with a fresh link to the same file")
                    }
                }
                .padding(.leading, 34 + 13 + (job.isNow ? 60 : 48)).padding(.top, 7)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
        .help(job.tip)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(job.title)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// What the person has to know or answer.
    private var asks: (say: String, bad: Bool)? {
        guard !open else { return nil }
        if job.status == .failed { return (job.error ?? "It stopped without saying why.", true) }
        if job.status == .choosing { return ("This torrent has \(Say.count(job.torrentFiles?.count ?? 0, "file")). It starts after you choose.", false) }
        return nil
    }

    // MARK: not done yet

    private var nowRow: some View {
        let run = job.status.isActive, known = (job.totalBytes ?? 0) > 0
        return Group {
            VStack(alignment: .leading, spacing: 7) {
                name
                GlowBar(value: job.progress, tint: Theme.bar(FileLook(job)), moving: run, unknown: run && !known, dull: !run)
                    .frame(height: 11)
                    .accessibilityElement().accessibilityLabel("\(Int(job.progress * 100)) percent, \(job.nowWords.joined(separator: ", "))")
                line(job.nowWords, apart: true).frame(height: 23)
            }
            if known {
                Text("\(Int(job.progress * 100))%").font(.system(size: room > 700 ? 25 : 19, weight: .bold)).monospacedDigit().foregroundStyle(Ink.text).fixedSize()
                    .frame(minWidth: room > 700 ? 66 : 48, alignment: .trailing).accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                if job.video?.isLive == true, job.status == .downloading {
                    IconButton("stop.fill", "Stop and save", .glowRound(.red)) { _ = m.stopRecording(job.id) }
                } else if job.canPause {
                    IconButton("pause.fill", "Pause", .glowRound(.amber)) { m.pause(job.id) }
                } else if job.canResume {
                    IconButton("play.fill", job.status == .scheduled ? "Start now" : "Resume", .glowRound(.green)) { m.resume(job.id) }
                } else if job.status == .failed {
                    IconButton("arrow.clockwise", "Try again", .glowRound(.green)) { m.retry(job.id) }
                }
                if job.status == .queued, QueueOrder.moves([job.id], in: m.jobs).contains(.next) {
                    IconButton("arrow.up.to.line", "Start next", .glassRound(.blue)) { m.moveInQueue([job.id], .next) }
                }
                RemoveButton(job: job)
            }
        }
    }

    @ViewBuilder private var networks: some View {
        let n = JobNets(job: job, live: nets), all = job.networks ?? [:]
        let busy = n.keys.filter { (all[$0]?.speed ?? 0) > 0 }
        if busy.count > 1 {
            ForEach(busy.prefix(3), id: \.self) { k in
                HStack(spacing: 5) {
                    Circle().fill(n.color(k)).frame(width: 7, height: 7)
                    Text("\(n.name(k)) \(Say.speed(all[k]?.speed ?? 0))").monospacedDigit()
                }
                .font(Type.small).foregroundStyle(Ink.dim).lineLimit(1).fixedSize()
            }
        }
    }

    // MARK: done

    private var doneRow: some View {
        let wide = room > 760
        return Group {
            VStack(alignment: .leading, spacing: 4) {
                name
                line(job.doneWords, apart: false).frame(height: 23)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if job.status == .failed { WordOrIcon(symbol: "arrow.clockwise", title: "Try again", words: wide, tint: .green) { m.retry(job.id) } }
                if job.status == .seeding { IconButton("stop.fill", "Stop sharing", .glassRound(.amber)) { m.pause(job.id) } }
                if job.canOpen { WordOrIcon(symbol: "arrow.up.forward.app", title: "Open", words: wide, tint: .green) { app.openFile(job) } }
                WordOrIcon(symbol: "folder", title: "Show", words: wide, tint: .blue) { app.reveal(job) }
                RemoveButton(job: job)
            }
        }
    }

    // MARK: parts

    private var name: some View {
        Text(job.title).font(Type.name).foregroundStyle(job.status == .canceled ? Ink.dim : Ink.text).lineLimit(1).truncationMode(.middle)
    }

    /// As many words as leave room for the folder, which is always there.
    private func line(_ w: [String], apart: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: w.count, through: 1, by: -1)), id: \.self) { n in
                HStack(spacing: 10) {
                    words(Array(w.prefix(n)))
                    if apart {
                        if n == w.count, room > 820 { networks }
                        Spacer(minLength: 0)
                    }
                    FolderChip(job: job)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The first word is the one that matters.
    private func words(_ w: [String]) -> some View {
        let bad = job.status == .failed || job.badChecksum
        return HStack(spacing: 9) {
            ForEach(Array(w.enumerated()), id: \.offset) { i, t in
                Text(t).fontWeight(i == 0 ? .semibold : .regular).foregroundStyle(i > 0 ? Ink.dim : bad ? Ink.bad : Ink.text)
            }
        }
        .font(Type.body).monospacedDigit().lineLimit(1).fixedSize()
    }
}

extension Job {
    /// "47.9 MB/s", "4.4 GB of 5.9 GB", "33 s left"; or what it waits for.
    var nowWords: [String] {
        if status == .downloading, video?.isLive != true {
            // Merging or cutting: the engine's own words say more than a speed.
            if let d = detail, kind == .video || kind == .audio, !d.hasPrefix("Downloading") { return [d, soFar].compactMap { $0 } }
            let e = Say.left(eta)
            return [speed > 0 ? Format.speed(speed) : "Starting", soFar, e.isEmpty ? nil : e + " left"].compactMap { $0 }
        }
        let say = nowNote.components(separatedBy: "   ").filter { !$0.isEmpty && !$0.hasSuffix("%") }
        return (say.isEmpty ? [Say.state(status)] : say) + (status == .paused || status == .queued ? [soFar].compactMap { $0 } : [])
    }

    /// "Video", "1.2 GB", "6:40 PM"
    var doneWords: [String] {
        let when = Say.time(listDate)
        if status == .canceled || status == .failed || badChecksum { return [doneNote, when] }
        if status == .seeding { return [doneNote, size.map { Format.bytes($0) }, when].compactMap { $0 } }
        var w = doneNote.components(separatedBy: ", ")
        if kind == .file { w.insert(FileLook(self).one, at: 0) }
        return w.filter { !$0.isEmpty } + [when]
    }
}

// MARK: right-click menu

/// Where waiting downloads stand in line. Shown only when moving them would change something.
struct QueueButtons: View {
    let jobs: [Job]
    var body: some View {
        let ids = Set(jobs.filter { $0.status == .queued }.map(\.id)), can = QueueOrder.moves(ids, in: DownloadManager.shared.jobs)
        if !can.isEmpty {
            Divider()
            if can.contains(.next) { Button("Start next") { DownloadManager.shared.moveInQueue(ids, .next) } }
            if can.contains(.up) { Button("Move up") { DownloadManager.shared.moveInQueue(ids, .up) } }
            if can.contains(.down) { Button("Move down") { DownloadManager.shared.moveInQueue(ids, .down) } }
            Divider()
        }
    }
}

/// Everything that can be done with one download, or with several picked ones.
struct JobMenu: View {
    let jobs: [Job]
    private var m: DownloadManager { .shared }
    private var app: AppModel { .shared }

    init(jobs: [Job]) { self.jobs = jobs }
    init(job: Job) { jobs = [job] }

    var body: some View {
        if jobs.contains(where: \.canPause) { Button("Pause") { each(\.canPause, m.pause) } }
        if jobs.contains(where: \.canResume) {
            Button(jobs.allSatisfy { $0.status == .scheduled } ? "Start now" : "Resume") { each(\.canResume, m.resume) }
        }
        if jobs.contains(where: { $0.status == .failed }) { Button("Try again") { each({ $0.status == .failed }, m.retry) } }
        if jobs.count == 1, let j = jobs.first, DownloadManager.canRefreshLink(j) { Button("Use a new link…") { app.newLink = j } }
        QueueButtons(jobs: jobs)
        if jobs.contains(where: { $0.outputPath != nil }) {
            Button("Open") { jobs.forEach(app.openFile) }
            Button(jobs.count > 1 ? "Copy files" : "Copy file") { copyFiles() }
        }
        Button("Show in Finder") { reveal() }
        Divider()
        Button(jobs.count > 1 ? "Copy links" : "Copy link") { Copying.text(jobs.map(\.url).joined(separator: "\n")) }
        if jobs.count == 1, let job = jobs.first {
            if job.kind == .video || job.kind == .audio {
                Button("Clip another part…") { ClipWindow.open(url: job.url, startAt: nil, title: job.title) }
            }
            TorrentJobActions(job: job)
            VideoJobActions(job: job)
            EditorJobActions(job: job)
        }
        Divider()
        Menu("Priority") {
            level("High", 10); level("Normal", 0); level("Low", -10)
        }
        if jobs.contains(where: { !$0.status.isFinished }) {
            Menu("Speed limit") {
                SpeedChoices(current: jobs.count == 1 ? jobs[0].speedLimit ?? 0 : 0, steps: JobMenu.speeds) { v in jobs.forEach { m.setSpeedLimit($0.id, v) } }
            }
        }
        Divider()
        Button("Remove from list") { app.removeFromList(jobs) }
        Button(jobs.count > 1 ? "Remove and move files to Trash…" : "Remove and move file to Trash…", role: .destructive) { app.trash(jobs) }
    }

    static let speeds: [Int64] = [512 << 10, 1 << 20, 3 << 20, 10 << 20]

    private func each(_ ok: (Job) -> Bool, _ run: (String) -> Void) { jobs.filter(ok).forEach { run($0.id) } }

    private func level(_ t: String, _ p: Int) -> some View {
        Toggle(t, isOn: Binding(get: { jobs.allSatisfy { $0.priority == p } }, set: { _ in jobs.forEach { m.setPriority($0.id, p) } }))
    }

    private func copyFiles() {
        let urls = jobs.compactMap(\.outputPath).map { URL(fileURLWithPath: $0) as NSURL }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls)
        ClipboardWatcher.shared.ignoreNextChange()
    }

    func reveal() {
        guard jobs.count > 1 else { jobs.forEach(app.reveal); return }
        let there = jobs.compactMap(\.outputPath).filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if there.isEmpty { if let f = jobs.first { app.reveal(f) } } else { NSWorkspace.shared.activateFileViewerSelecting(there) }
    }
}
