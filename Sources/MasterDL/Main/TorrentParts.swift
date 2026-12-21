import MasterCore
import SwiftUI

// The torrent parts of an opened download. They ask the torrent engine again on every second beat of
// the window, so nothing runs while the window is closed.

/// Files with a tick each, "download in order", and apply.
struct TorrentFilesPart: View {
    let job: Job
    @State private var choice: [Int: Bool] = [:]
    @State private var shown = 200

    var body: some View {
        let files = job.torrentFiles ?? []
        let wanted = files.filter { choice[$0.index] ?? $0.wanted }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Button("All") { files.forEach { choice[$0.index] = true } }.buttonStyle(.inkText)
                Button("None") { files.forEach { choice[$0.index] = false } }.buttonStyle(.inkText)
                Text("\(wanted.count) of \(files.count), \(Format.bytes(wanted.reduce(0) { $0 + $1.size }))").font(Type.body).foregroundStyle(Ink.dim).monospacedDigit()
                Spacer(minLength: 0)
            }
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(files.prefix(shown)) { f in line(f) }
            }
            if files.count > shown { Button("Show \(files.count - shown) more files") { shown = files.count }.buttonStyle(.inkText) }
            SwitchLine("Download in order, to watch while it downloads",
                       on: Binding(get: { job.sequential ?? false }, set: { DownloadManager.shared.setSequential(job.id, $0) }))
            if job.status == .choosing || !choice.isEmpty {
                HStack(spacing: 14) {
                    Button(job.status == .choosing ? "Download \(Say.count(wanted.count, "file"))" : "Apply") { apply(files) }
                        .buttonStyle(.inkPrimary).disabled(wanted.isEmpty)
                    if job.status != .choosing { Button("Cancel") { choice = [:] }.buttonStyle(.inkText) }
                }
            }
        }
    }

    private func line(_ f: TorrentFileEntry) -> some View {
        let on = choice[f.index] ?? f.wanted
        let done = f.size > 0 ? Double(f.progressBytes) / Double(f.size) : 0
        return Button { choice[f.index] = !on } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? AnyShapeStyle(Tint.blue.fill) : AnyShapeStyle(Ink.softer)).frame(width: 17, height: 17)
                    .overlay { if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) } }
                VStack(alignment: .leading, spacing: 3) {
                    Text((f.path as NSString).lastPathComponent).foregroundStyle(on ? Ink.text : Ink.dim).lineLimit(1).truncationMode(.middle)
                    if done > 0, on {
                        GeometryReader { g in Ink.softer.overlay(alignment: .leading) { Tint.leaf.fill.frame(width: g.size.width * min(1, done)) } }.frame(height: 4).clipShape(Capsule())
                    }
                }
                Spacer(minLength: 8)
                if done > 0, done < 1, on { Text("\(Int(done * 100))%").foregroundStyle(Ink.dim) }
                Text(Format.bytes(f.size)).foregroundStyle(Ink.dim)
            }
            .font(Type.body).monospacedDigit().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(f.path)
        .accessibilityRepresentation { Toggle("\((f.path as NSString).lastPathComponent), \(Format.bytes(f.size))", isOn: Binding(get: { on }, set: { choice[f.index] = $0 })) }
    }

    private func apply(_ files: [TorrentFileEntry]) {
        DownloadManager.shared.setTorrentFiles(job.id, priorities: files.map { (choice[$0.index] ?? $0.wanted) ? 4 : 0 })
        choice = [:]
        WindowFeed.shared.now()
    }
}

/// Who it is connected to, per network, and the eight fastest.
struct TorrentPeersPart: View {
    let job: Job
    let nets: JobNets
    let beat: Int
    @State private var peers: [TorrentPeer] = []

    var body: some View {
        let byNet = Dictionary(grouping: peers, by: \.local_ip)
        VStack(alignment: .leading, spacing: 8) {
            if peers.isEmpty {
                Text(running ? "Not connected to anyone yet." : "Peers are listed while it downloads or shares.").foregroundStyle(Ink.dim)
            }
            ForEach(byNet.keys.sorted(), id: \.self) { ip in
                let list = byNet[ip] ?? []
                HStack {
                    Text(name(ip)).font(Type.heading)
                    Spacer()
                    Text("\(Say.count(list.count, "peer")), \(Say.speed(list.reduce(0) { $0 + $1.down_rate }))").foregroundStyle(Ink.dim)
                }
            }
            ForEach(peers.sorted { $0.down_rate > $1.down_rate }.prefix(8)) { p in
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2).fill(net(p.local_ip).map { nets.color($0.name) } ?? Ink.softer).frame(width: 18, height: 10)
                    Text(p.ip).lineLimit(1).truncationMode(.middle)
                    Text(p.client).foregroundStyle(Ink.dim).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Say.speed(p.down_rate)).foregroundStyle(Ink.dim)
                }
            }
        }
        .font(Type.body).monospacedDigit()
        .onAppear(perform: refresh)
        .onChange(of: beat) { _, b in if b % 2 == 0 { refresh() } }
    }

    private var running: Bool { job.status == .downloading || job.status == .seeding }
    private func net(_ ip: String) -> NetworkInterfaceInfo? { nets.live.first { $0.addresses.contains(ip) } }
    private func name(_ ip: String) -> String { net(ip)?.displayName ?? (ip == "0.0.0.0" ? "Incoming" : ip) }
    private func refresh() { peers = running ? DownloadManager.shared.torrentPeers(job.id) : [] }
}

struct TorrentTrackersPart: View {
    let job: Job
    let beat: Int
    @State private var trackers: [TorrentTracker] = []
    @State private var new = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if trackers.isEmpty { Text("No trackers. Peers come from DHT and from other peers.").foregroundStyle(Ink.dim) }
            ForEach(trackers) { t in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(string: t.url)?.host ?? t.url).lineLimit(1).truncationMode(.middle)
                        Text(detail(t)).font(Type.small).foregroundStyle(t.status == "Error" ? Ink.bad : Ink.dim).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Button("Remove") { set(trackers.map(\.url).filter { $0 != t.url }) }.buttonStyle(.inkText).accessibilityLabel("Remove tracker \(t.url)")
                }
                .help(t.url)
            }
            HStack(spacing: 10) {
                TextField("", text: $new, prompt: Text("Tracker address, like udp://tracker.example.org:1337/announce")).inkField().onSubmit(add)
                    .accessibilityLabel("New tracker address")
                Button("Add", action: add).buttonStyle(.inkSoft).disabled(new.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .font(Type.body).monospacedDigit()
        .onAppear(perform: refresh)
        .onChange(of: beat) { _, b in if b % 2 == 0 { refresh() } }
    }

    private func detail(_ t: TorrentTracker) -> String {
        var s = t.status == "Error" ? "Problem" : t.status
        if t.status == "Error" || t.status == "Working", !t.message.isEmpty { s += ": " + t.message }
        if t.seeds >= 0 || t.peers >= 0 { s += ", \(Say.count(max(t.seeds, 0), "seed")), \(Say.count(max(t.peers, 0), "peer"))" }
        return s
    }

    private func refresh() { trackers = DownloadManager.shared.torrentTrackers(job.id) }

    private func set(_ urls: [String]) {
        DownloadManager.shared.setTorrentTrackers(job.id, urls: urls)
        refresh()
    }

    private func add() {
        let u = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty else { return }
        new = ""
        guard !trackers.contains(where: { $0.url == u }) else { return }
        set(trackers.map(\.url) + [u])
    }
}

/// The file as one strip of plain ink: torrent pieces, or the parts of a file download.
struct PiecesPart: View {
    let job: Job
    let beat: Int
    @State private var states: TorrentPieceStates?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if job.kind == .torrent {
                if let s = states, s.pieces > 0 {
                    PieceBar(map: s.map, active: s.active).frame(height: 22)
                    Text("\(s.have.formatted()) of \(s.pieces.formatted()) pieces. Dark is done, grey is partly done, a line below is downloading now.")
                } else { Text("The pieces are known once the torrent has started.") }
            } else if let segs = job.segments, let total = job.totalBytes {
                SegmentBar(segments: segs, total: total).frame(height: 22)
                Text("\(segs.filter(\.done).count) of \(segs.count) parts done. Each part is fetched on its own.")
            }
        }
        .font(Type.small).foregroundStyle(Ink.dim).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onChange(of: beat) { _, b in if b % 2 == 0 { refresh() } }
    }

    private func refresh() { if job.kind == .torrent { states = DownloadManager.shared.torrentPieces(job.id) } }
}

struct PieceBar: View {
    let map: [Int]
    let active: [Int]

    var body: some View {
        Canvas { ctx, size in
            guard !map.isEmpty else { return }
            let w = size.width / CGFloat(map.count), h = size.height - 5
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: h)), with: .color(Ink.softer))
            for (i, pct) in map.enumerated() {
                let x = (CGFloat(i) * w).rounded(), next = (CGFloat(i + 1) * w).rounded()      // whole points, so no seams
                if pct > 0 { ctx.fill(Path(CGRect(x: x, y: 0, width: max(1, next - x), height: h)), with: .color(Tint.sky.glow.opacity(pct >= 100 ? 1 : 0.25 + 0.4 * Double(pct) / 100))) }
                if i < active.count, active[i] == 1, pct < 100 { ctx.fill(Path(CGRect(x: x, y: h + 2, width: max(1, next - x), height: 3)), with: .color(Tint.amber.glow)) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Which byte ranges of a file are done.
struct SegmentBar: View {
    let segments: [Segment]
    let total: Int64

    var body: some View {
        Canvas { ctx, size in
            let k = size.width / CGFloat(max(total, 1))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Ink.softer))
            for s in segments {
                let x = CGFloat(s.start) * k
                ctx.fill(Path(CGRect(x: x, y: 0, width: max(0, CGFloat(s.pos - s.start) * k), height: size.height)), with: .color(s.done ? Tint.sky.glow : Tint.sky.glow.opacity(0.65)))
                if s.start > 0 { ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(Ink.bg)) }
            }
        }
        .accessibilityHidden(true)
    }
}
