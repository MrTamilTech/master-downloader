import MasterCore
import SwiftUI

/// The opened part under a row: networks, speed, what you can do, and everything known about the download.
struct ExpandedJob: View {
    let job: Job
    let nets: JobNets
    let beat: Int
    @State private var part: Part?
    @State private var width: CGFloat = 0

    enum Part: String { case details = "Details", files = "Files", peers = "Peers", trackers = "Trackers", pieces = "Pieces" }

    init(job: Job, nets: JobNets, beat: Int, part: Part? = nil) {
        self.job = job; self.nets = nets; self.beat = beat
        _part = State(initialValue: part ?? (job.status == .choosing ? .files : job.isNow && job.status != .failed ? nil : .details))
    }

    private var live: Bool { job.status == .downloading || job.status == .probing }
    private var finished: Bool { job.status == .completed || (job.status == .seeding && job.completedAt != nil) }
    private var hasSpeed: Bool { (job.speedHistory?.count ?? 0) > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if finished { JobSummary(job: job) }
            if !(job.networks ?? [:]).isEmpty || hasSpeed { numbers }
            else if live { Text(job.detail ?? Say.state(job.status)).font(Type.body).foregroundStyle(Ink.dim) }
            actions
            parts
            switch part {
            case .details: JobFacts(job: job)
            case .files: TorrentFilesPart(job: job)
            case .peers: TorrentPeersPart(job: job, nets: nets, beat: beat)
            case .trackers: TorrentTrackersPart(job: job, beat: beat)
            case .pieces: PiecesPart(job: job, beat: beat)
            case nil: EmptyView()
            }
        }
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: job.status) { _, s in if s == .choosing { part = .files } }
    }

    // MARK: networks and speed

    @ViewBuilder private var numbers: some View {
        let wide = width > 560
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        layout {
            if !(job.networks ?? [:]).isEmpty { JobNetworkTable(job: job, nets: nets, live: live).frame(maxWidth: .infinity).padding(14).card(14) }
            if hasSpeed { JobSpeedBars(job: job, live: live).frame(width: wide ? 240 : nil).padding(14).card(14) }
            else if live { Text("Speed shows here in a moment.").font(Type.small).foregroundStyle(Ink.dim) }
        }
    }

    // MARK: words

    private var actions: some View {
        Flow(gap: 8, line: 8) {
            if job.video?.isLive == true, job.status.isActive {
                Button("Stop and save") { _ = DownloadManager.shared.stopRecording(job.id) }.buttonStyle(.glow(.red))
            }
            if job.canOpen { Button("Open") { AppModel.shared.openFile(job) }.buttonStyle(.glow(.green)) }
            if job.canPause { Button(job.status == .seeding ? "Stop sharing" : "Pause") { DownloadManager.shared.pause(job.id) }.buttonStyle(.glass(.amber)) }
            if job.canResume { Button(job.status == .scheduled ? "Start now" : "Resume") { DownloadManager.shared.resume(job.id) }.buttonStyle(.glow(.green)) }
            if job.status == .failed { Button("Try again") { DownloadManager.shared.retry(job.id) }.buttonStyle(.glow(.green)) }
            if job.status != .queued, DownloadManager.canRefreshLink(job) { Button("Use a new link") { AppModel.shared.newLink = job }.buttonStyle(.glass(.blue)) }
            queue
            if job.kind == .torrent, let v = Torrent.videoFiles(job).first { Button("Play now") { TorrentPlayer.play(job, file: v) }.buttonStyle(.glass(.pink)) }
            if !finished {
                Menu(job.speedLimit.map { "Limit: \(Format.limit($0))" } ?? "Limit speed") {
                    SpeedChoices(current: job.speedLimit ?? 0, steps: JobMenu.speeds) { DownloadManager.shared.setSpeedLimit(job.id, $0) }
                }
                .inkMenu(.soft)
            }
            Button("Show in Finder") { AppModel.shared.reveal(job) }.buttonStyle(.glass(.blue))
            Menu("More") { JobMenu(job: job) }.inkMenu(.soft)
            Menu {
                Button("Remove from list") { AppModel.shared.removeFromList([job]) }
                Button("Remove and move file to Trash…") { AppModel.shared.trash([job]) }
            } label: { Label("Remove", systemImage: "trash") }
            .menuStyle(.button).buttonStyle(.glow(.red)).menuIndicator(.hidden).fixedSize()
        }
    }

    @ViewBuilder private var queue: some View {
        if job.status == .queued {
            let can = QueueOrder.moves([job.id], in: DownloadManager.shared.jobs), move = { DownloadManager.shared.moveInQueue([job.id], $0) }
            if can.contains(.next) { Button("Start next") { move(.next) }.buttonStyle(.glass(.blue)) }
            if can.contains(.up) { Button("Move up") { move(.up) }.buttonStyle(.glass()) }
            if can.contains(.down) { Button("Move down") { move(.down) }.buttonStyle(.glass()) }
        }
    }

    private var parts: some View {
        Flow {
            word(.details)
            if let f = job.torrentFiles, !f.isEmpty { word(.files, f.count) }
            if job.kind == .torrent {
                word(.peers, job.peers)
                if job.infoHash != nil { word(.trackers); word(.pieces) }
            } else if let s = job.segments, s.count > 1 { word(.pieces, s.count) }
        }
    }

    private func word(_ s: Part, _ n: Int? = nil) -> some View {
        let on = part == s
        return Button { part = on ? nil : s } label: {
            Text(n.map { "\(s.rawValue) (\($0))" } ?? s.rawValue).font(on ? Type.heading : Type.body).foregroundStyle(on ? Ink.text : Ink.dim).monospacedDigit()
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) { if on { Capsule().fill(Tint.blue.fill).frame(height: 2.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(on ? "Hides this part" : "Shows this part")
    }
}

/// Size, time, average and peak of a finished download.
struct JobSummary: View {
    let job: Job

    var body: some View {
        let secs = job.activeSeconds ?? job.completedAt.map { $0.timeIntervalSince(job.createdAt) }
        let size = job.size ?? 0
        Flow(gap: 34, line: 8) {
            if size > 0 { fact("Size", Format.bytes(size)) }
            if let secs, secs > 0 {
                fact("Took", Say.left(secs))
                if size > 0 { fact("Average", Say.speed(Double(size) / secs)) }
            }
            if let p = job.peakSpeed, p > 0 { fact("Peak", Format.speed(p)) }
        }
    }

    private func fact(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(Type.name).monospacedDigit()
            Text(k).font(Type.small).foregroundStyle(Ink.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Speed as plain bars: the last 5 minutes while it runs, the whole download after.
struct JobSpeedBars: View {
    let job: Job
    let live: Bool

    var body: some View {
        let all = job.speedHistory ?? []
        let end = all.last?.t ?? 0
        let peak = max(job.peakSpeed ?? 0, all.map(\.total).max() ?? 0)
        let shown = live ? all.filter { $0.t >= end - 300 } : all
        VStack(alignment: .leading, spacing: 7) {
            MiniBars(values: shown.map(\.total)).frame(height: 54)
            HStack {
                Text("Peak \(Say.speed(peak))")
                Spacer(minLength: 8)
                if live, let c = job.connections, c > 0 { Text(Say.count(c, "connection")) }
                else if live, job.kind == .torrent, let p = job.peers { Text(Say.count(p, "peer")) }
                else { Text("Over \(Say.left(end))") }
            }
            .font(Type.body).foregroundStyle(Ink.dim).monospacedDigit().lineLimit(1)
        }
        .help(live ? "Speed over the last \(Say.left(min(300, end - (shown.first?.t ?? end) + 1)))" : "Speed over the whole download")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Speed, peak \(Say.speed(peak))")
    }
}

/// Each network: speed now, its peak, what it brought and its share.
struct JobNetworkTable: View {
    let job: Job
    let nets: JobNets
    let live: Bool

    var body: some View {
        let all = job.networks ?? [:]
        let total = max(1, all.values.reduce(0) { $0 + $1.bytes })
        let busy = all.values.filter { $0.speed > 0 }.count
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text(live && busy > 0 ? "\(Say.count(busy, "network")) in use" : "Network")
                    .gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if live { Text("Now") }
                Text("Peak"); Text("Total"); Text("Share")
            }
            .font(Type.small).foregroundStyle(Ink.dim).lineLimit(1)
            ForEach(nets.keys, id: \.self) { k in
                let s = all[k]
                GridRow {
                    HStack(spacing: 9) {
                        Circle().fill(nets.color(k)).frame(width: 10, height: 10).shadow(color: nets.color(k).opacity(0.8), radius: 4)
                        Text(nets.name(k)).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if live { Text(Say.speed(s?.speed ?? 0)).fixedSize() }
                    Text(Say.speed(max(s?.peak ?? 0, live ? s?.speed ?? 0 : 0))).fixedSize()
                    Text((s?.bytes ?? 0) > 0 ? Format.bytes(s?.bytes) : "0 KB").fixedSize()
                    Text("\(Int((Double(s?.bytes ?? 0) / Double(total) * 100).rounded()))%").fixedSize()
                }
                .font(Type.body).monospacedDigit()
            }
        }
    }
}

/// Every field known about a download. All values can be selected and copied.
struct JobFacts: View {
    let job: Job
    private var finished: Bool { job.status == .completed || job.status == .seeding }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = job.thumbnail, let u = URL(string: t) {
                AsyncImage(url: u) { p in
                    if let i = p.image { i.resizable().aspectRatio(contentMode: .fill) } else { Ink.soft }
                }
                .frame(width: 160, height: 90).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 7) { fields }
            VStack(alignment: .leading, spacing: 5) {
                Text("Link").font(Type.small).foregroundStyle(Ink.dim)
                CopyBox(text: job.url)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        Group {
            row("Name", job.title)
            row("Status", Say.state(job.status) + (job.detail.map { ", " + $0.replacingOccurrences(of: " · ", with: ", ") } ?? ""))
            if let e = job.error { row("Problem", e, bad: true) }
            row("Size", finished ? job.size.map { Format.bytes($0) } ?? "Not known" : job.soFar.map { job.totalBytes == nil ? $0 + " so far" : $0 } ?? "Not known yet")
            if job.status == .downloading { row("Speed", Say.speed(job.speed) + (Say.left(job.eta).isEmpty ? "" : ", \(Say.left(job.eta)) left")) }
            if job.kind == .torrent {
                if let s = job.seeds, let p = job.peers { row("Connected to", "\(Say.count(p, "peer")), \(Say.count(s, "seed"))") }
                if let u = job.uploaded { row("Uploaded", Format.bytes(u) + String(format: ", ratio %.2f", job.ratio ?? 0) + ((job.uploadSpeed ?? 0) > 0 ? ", now \(Format.speed(job.uploadSpeed!))" : "")) }
            }
        }
        Group {
            if let d = job.duration { row("Length", Format.duration(d)) }
            if let v = job.video {
                row("Format", v.audioFormat.map { "\($0.uppercased()) audio" } ?? "\(v.quality == "best" ? "Best quality" : v.quality + "p"), \(v.container.uppercased())")
                if v.isClip {
                    row(v.allClips.count > 1 ? "Clips" : "Clip", v.allClips.map { "\(Format.timecode($0.start)) to \($0.end.map { Format.timecode($0) } ?? "the end")" }.joined(separator: "\n") + (v.preciseCut ? "\nCut on the exact frame" : ""))
                }
            }
            if let c = job.checksum {
                row("Checksum", "\(c)\n" + (job.checksumResult == "match" ? "Matches" : job.badChecksum ? "Does not match. The file may be damaged, so download it again." : job.checksumResult ?? "Checked when finished"), bad: job.badChecksum)
            }
            if let s = job.scheduledAt { row("Starts", Say.full(s)) }
            if job.priority != 0 { row("Priority", job.priority > 0 ? "High" : "Low") }
            if let l = job.speedLimit, l > 0 { row("Speed limit", Format.speed(Double(l))) }
        }
        Group {
            if let s = job.site { row("Site", s) }
            row("Category", job.category)
            if let r = job.ruleApplied, !r.isEmpty { row("Rule", r) }
            if let p = job.proxy { row("Proxy", p) }
            if let n = job.mirrors?.count, n > 0 { row("Mirrors", "\(n)") }
            row("Added", "\(Say.full(job.createdAt)), \(Say.source(job.source))")
            if let d = job.completedAt { row("Finished", Say.full(d)) }
            row("Saved to", job.outputPath ?? job.folder)
        }
    }

    private func row(_ k: String, _ v: String, bad: Bool = false) -> some View {
        GridRow {
            Text(k).foregroundStyle(Ink.dim).frame(width: 92, alignment: .leading)
            Text(v).foregroundStyle(bad ? Ink.bad : Ink.text).monospacedDigit().textSelection(.enabled).lineLimit(6)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Type.body)
    }
}
