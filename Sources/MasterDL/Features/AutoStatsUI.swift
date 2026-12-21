import MasterCore
import SwiftUI

/// Page: what was downloaded, how fast, over which network and from where.
struct StatsPage: View {
    @ObservedObject private var store = StatsStore.shared
    @State private var width: CGFloat = 0

    var body: some View {
        let r = store.records, t = StatsMath.totals(r)
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if r.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No numbers yet").font(Type.title)
                        Text("Finish a download and it is counted here: how much, how fast, over which network and from which site. The counts stay on this Mac.")
                            .font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                } else {
                    Flow(gap: 12, line: 12) {
                        fact("All time", Format.bytes(t.allBytes), Say.count(t.allCount, "download"))
                        fact("This month", Format.bytes(t.monthBytes), Say.count(t.monthCount, "download"))
                        fact("Average speed", t.averageSpeed > 0 ? Format.speed(t.averageSpeed) : "Not known yet", "while downloading")
                    }
                    days(StatsMath.perDay(r))
                    let pair = width > 700 ? AnyLayout(HStackLayout(alignment: .top, spacing: 44)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 30))
                    pair {
                        table("By network", StatsMath.perNetwork(r).map { (name($0.name), $0.bytes) }, empty: "Only file downloads and torrents are split by network.")
                        table("Top sites", StatsMath.topSites(r, limit: 10).map { ($0.site, $0.bytes) }, empty: "No site known.")
                    }
                }
            }
            .foregroundStyle(Ink.text)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .onAppear { store.load() }
    }

    private func fact(_ k: String, _ v: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(Type.body).foregroundStyle(Ink.dim)
            Text(v).font(Type.title).monospacedDigit()
            Text(sub).font(Type.small).foregroundStyle(Ink.dim).monospacedDigit()
        }
        .padding(.horizontal, 18).padding(.vertical, 13).frame(minWidth: 170, alignment: .leading)
        .card(18)
        .accessibilityElement(children: .combine)
    }

    // MARK: 30 days

    private static let kinds: [(id: String, title: String)] = [("video", "Videos"), ("audio", "Music"), ("file", "Files"), ("torrent", "Torrents")]

    @ViewBuilder private func days(_ list: [DayKindBytes]) -> some View {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        let byDay = Dictionary(grouping: list, by: \.day)
        let all = (0..<30).compactMap { cal.date(byAdding: .day, value: $0 - 29, to: today) }
        let sums = all.map { d in (byDay[d] ?? []).reduce(Int64(0)) { $0 + $1.bytes } }
        let top = max(1, sums.max() ?? 1)
        VStack(alignment: .leading, spacing: 10) {
            GroupTitle(title: "Last 30 days", note: Format.bytes(sums.reduce(0, +)) + (top > 1 ? ", most in a day \(Format.bytes(top))" : ""))
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(all.enumerated()), id: \.offset) { i, d in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3).fill(sums[i] > 0 ? AnyShapeStyle(LinearGradient(colors: [Color(nsColor: NSColor(hex: Tint.sky.b)), Tint.sky.glow], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Ink.softer))
                            .frame(height: sums[i] > 0 ? max(3, 120 * CGFloat(Double(sums[i]) / Double(top))) : 2)
                    }
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                    .help(tip(d, byDay[d] ?? []))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tip(d, byDay[d] ?? []).replacingOccurrences(of: "\n", with: ", "))
                }
            }
            .frame(height: 120)
            HStack {
                Text(all.first!.formatted(.dateTime.day().month(.abbreviated)))
                Spacer()
                Text(all[15].formatted(.dateTime.day().month(.abbreviated)))
                Spacer()
                Text("Today")
            }
            .font(Type.small).foregroundStyle(Ink.dim)
            Flow(gap: 26, line: 4) {
                ForEach(Self.kinds, id: \.id) { k in
                    let b = list.filter { $0.kind == k.id }.reduce(Int64(0)) { $0 + $1.bytes }
                    if b > 0 { HStack(spacing: 7) { Text(k.title).foregroundStyle(Ink.dim); Text(Format.bytes(b)).fontWeight(.semibold) } }
                }
            }
            .font(Type.body).monospacedDigit()
        }
    }

    private func tip(_ d: Date, _ list: [DayKindBytes]) -> String {
        let day = d.formatted(.dateTime.weekday(.wide).day().month(.wide))
        guard !list.isEmpty else { return "\(day)\nNothing downloaded" }
        return ([day] + Self.kinds.compactMap { k in list.first { $0.kind == k.id }.map { "\(k.title) \(Format.bytes($0.bytes))" } }).joined(separator: "\n")
    }

    // MARK: ranked rows

    /// A name with the marker over it, as long as its share of the biggest.
    private func table(_ title: String, _ rows: [(String, Int64)], empty: String) -> some View {
        let top = Double(max(1, rows.first?.1 ?? 1))
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Type.heading).padding(.bottom, 4)
            if rows.isEmpty { Text(empty).font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                MarkerRow(name: r.0, trailing: Format.bytes(r.1), strokes: [(Theme.mark, Double(r.1) / top)], compact: true)
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(r.0), \(Format.bytes(r.1))")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ n: String) -> String {
        DownloadManager.shared.networks.first { $0.name == n }?.displayName
            ?? DownloadManager.shared.jobs.lazy.compactMap { $0.networkNames?[n] }.first ?? (n == "other" ? "Incoming" : n == "default" ? "Default" : n)
    }
}
