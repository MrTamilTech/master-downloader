import MasterCore
import SwiftUI

/// One download: time in the gutter, then the marker row (not done yet) or a plain line (done).
struct JobRow: View {
    static let gutter: CGFloat = 84

    let job: Job
    let nets: [NetworkInterfaceInfo]
    let picked: Bool
    let open: Bool
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(job.isNow ? Say.clock(job.listDate) : Say.time(job.listDate)).font(Type.body).foregroundStyle(picked ? Ink.text : Ink.dim).monospacedDigit().lineLimit(1)
                .frame(width: Self.gutter - 20, height: 38, alignment: .leading).padding(.leading, 20)
                .help("\(job.isNow ? "Added" : "Finished") \(Say.full(job.listDate))")
            if job.isNow { nowRow } else { doneRow }
        }
        .padding(.trailing, 20)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(job.tip)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(picked ? [.isSelected, .isButton] : .isButton)
    }

    // MARK: not done yet

    private var nowRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            marker
                .overlay(alignment: .trailing) { if hover && hasQuick { quick } }
                .overlay { if picked && !open { RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.text, lineWidth: 1.5) } }
                .accessibilityActions {
                    if job.canPause { Button("Pause") { DownloadManager.shared.pause(job.id) } }
                    else if job.canResume { Button("Resume") { DownloadManager.shared.resume(job.id) } }
                }
            if job.status == .failed, !open {
                ask(job.error ?? "It stopped without saying why.", color: Ink.bad) {
                    Button("Try again") { DownloadManager.shared.retry(job.id) }.buttonStyle(.inkText)
                }
            } else if job.status == .choosing, !open {
                ask("This torrent has \(Say.count(job.torrentFiles?.count ?? 0, "file")). It starts after you choose.", color: Ink.text) {
                    Button("Choose files") { AppModel.shared.picked.set(job.id); AppModel.shared.expanded = job.id }.buttonStyle(.inkText)
                }
            }
        }
    }

    /// The speed joins percent and time when the whole name still fits beside it.
    @ViewBuilder private var marker: some View {
        let strokes = JobNets(job: job, live: nets).strokes
        if hover && hasQuick { MarkerRow(name: job.title, strokes: strokes) }
        else if let s = job.nowSpeed {
            ViewThatFits(in: .horizontal) {
                MarkerRow(name: job.title, trailing: job.nowNote + "   " + s, strokes: strokes)
                MarkerRow(name: job.title, trailing: job.nowNote, strokes: strokes)
            }
        } else { MarkerRow(name: job.title, trailing: job.nowNote, strokes: strokes) }
    }

    private func ask<B: View>(_ say: String, color: Color, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(say).font(Type.body).foregroundStyle(color).lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            button()
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 6)
    }

    /// Words that appear under the pointer, in place of the numbers.
    private var quick: some View {
        HStack(spacing: 14) {
            if job.video?.isLive == true, job.status == .downloading {
                Button("Stop and save") { _ = DownloadManager.shared.stopRecording(job.id) }
            } else if job.canPause {
                Button("Pause") { DownloadManager.shared.pause(job.id) }
            } else if job.canResume {
                Button(job.status == .scheduled ? "Start now" : "Resume") { DownloadManager.shared.resume(job.id) }
            }
            Button("Show in Finder") { AppModel.shared.reveal(job) }
        }
        .buttonStyle(.inkText)
        .padding(.horizontal, 10).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 4).fill(Ink.bg))
        .padding(.trailing, 5)
    }

    private var hasQuick: Bool { job.status != .choosing }

    // MARK: done

    private var doneRow: some View {
        let bad = job.status == .failed || job.badChecksum
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(job.title).font(Type.nameDone).foregroundStyle(job.status == .canceled ? Ink.dim : Ink.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if hover {
                    HStack(spacing: 14) {
                        if job.canOpen { Button("Open") { AppModel.shared.openFile(job) } }
                        if job.status == .failed { Button("Try again") { DownloadManager.shared.retry(job.id) } }
                        if job.status == .seeding { Button("Stop sharing") { DownloadManager.shared.pause(job.id) } }
                        Button("Show in Finder") { AppModel.shared.reveal(job) }
                    }
                    .buttonStyle(.inkText).fixedSize()
                } else {
                    Text(job.doneNote).font(Type.body).foregroundStyle(bad ? Ink.bad : Ink.dim).monospacedDigit().lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 5).fill(picked ? Ink.softer : hover || open ? Ink.soft : .clear))
            if job.status == .failed, !open {
                ask(job.error ?? "It stopped without saying why.", color: Ink.bad) { EmptyView() }
            }
        }
    }
}

// MARK: right-click menu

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
        Button("Remove from list") { jobs.forEach { m.remove($0.id) } }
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

    private func reveal() {
        guard jobs.count > 1 else { jobs.forEach(app.reveal); return }
        let there = jobs.compactMap(\.outputPath).filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if there.isEmpty { if let f = jobs.first { app.reveal(f) } } else { NSWorkspace.shared.activateFileViewerSelecting(there) }
    }
}

/// Small quiet words. Only the clip editor still uses it; delete it when that stops.