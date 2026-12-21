import AppKit
import MasterCore
import SwiftUI

/// Networks page, second half: limits per network and the proxy.
struct EngineSettingsSection: View {
    @ObservedObject var model: SettingsModel
    let networks: [NetworkInterfaceInfo]
    @ObservedObject private var state = EngineState.shared
    @State private var testing = false
    @State private var testResult = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetHead(SettingID.networkLimits.info.title)
            ForEach(networks) { n in NetworkLimitRow(model: model, net: n, used: state.usage[n.name] ?? 0, reached: state.capReached.contains(n.name)) }
            if networks.isEmpty { SetNote("No network found.") }
        }
        .anchor(.networkLimits)
        SetRow(.capResetDay) { NumberBox(SettingID.capResetDay.info.title, $model.s.networkCapResetDay, in: 1...28) }
        SetHelp(.helpCaps, Guides.caps)

        SetHead("Proxy")
        SetField(id: .proxy, text: $model.s.proxyURL, prompt: "http://host:port or socks5://host:port", onSubmit: test)
        HStack(spacing: 14) {
            Button(testing ? "Testing" : "Test") { test() }.buttonStyle(.inkSoft)
                .disabled(testing || model.s.proxyURL.trimmingCharacters(in: .whitespaces).isEmpty)
            SetNote(testResult, bad: !testResult.hasPrefix("Works"))
        }
        .padding(.top, 10)
        Rule().padding(.top, 10)
        SetHelp(.helpProxy, Guides.proxy)
    }

    private func test() {
        let url = model.s.proxyURL
        guard !testing, !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        testing = true
        testResult = ""
        Task {
            testResult = await ProxySpec.test(url)
            testing = false
        }
    }
}

private struct NetworkLimitRow: View {
    @ObservedObject var model: SettingsModel
    let net: NetworkInterfaceInfo
    let used: Int64
    let reached: Bool

    private var cap: Double { model.s.networkDataCapGB[net.name] ?? 0 }
    private var address: String { ([net.name] + net.addresses.prefix(1)).joined(separator: ", ") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(net.displayName).font(Type.heading).foregroundStyle(Ink.text)
                    Text(used > 0 ? "\(Format.bytes(used)) this month" : "Nothing yet this month").font(Type.small).foregroundStyle(Ink.dim).monospacedDigit()
                    Text(address).font(Type.small).foregroundStyle(Ink.dim).lineLimit(1).textSelection(.enabled).help(net.addresses.joined(separator: ", "))
                }
                Spacer(minLength: 0)
                column("Speed") {
                    Pick.speed("Speed cap for \(net.displayName)", Binding(get: { model.s.networkLimit[net.name] ?? 0 }, set: { model.s.networkLimit[net.name] = $0 }),
                               [256 << 10, 1 << 20, 5 << 20], none: "No cap")
                }
                column("Monthly cap, 0 for none") {
                    NumberBox("Monthly cap for \(net.displayName)", Binding(get: { cap }, set: { model.s.networkDataCapGB[net.name] = $0 }), in: 0...9999, step: 5, digits: 1, unit: "GB")
                }
            }
            if cap > 0 {
                MarkerRow(name: reached ? "Cap reached" : "Used", trailing: "\(Format.bytes(used)) of \(cap.formatted()) GB", strokes: [(Theme.mark, Double(used) / (cap * 1e9))], compact: true)
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rule() }
    }

    private func column(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .trailing, spacing: 5) { Text(title).font(Type.small).foregroundStyle(Ink.dim); control() }
    }
}

/// The last two minutes of every network as plain bars, all on the same scale. Runs only while it is on screen.
struct NetworkLiveGraph: View {
    @ObservedObject private var feed = WindowFeed.shared
    /// Goes on for three seconds after the last download stops, so the speeds end at zero.
    @State private var ticking = false

    var body: some View {
        Group {
            if ticking { TimelineView(.periodic(from: .now, by: 1)) { graph(at: $0.date) } } else { graph(at: Date()) }
        }
        .task(id: feed.running > 0) {
            if feed.running > 0 { ticking = true; return }
            guard ticking else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { ticking = false }
        }
    }

    private func graph(at date: Date) -> some View {
        let nets = names.map { (title: $0.title, values: MiniBars.squash(NetworkStats.shared.series($0.name, at: date), to: 40), now: NetworkStats.shared.currentSpeed($0.name, at: date)) }
        let top = nets.flatMap(\.values).max() ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text("Last 2 minutes").font(Type.small).foregroundStyle(Ink.dim)
            if top <= 0 { Text("Nothing has downloaded in the last 2 minutes.").font(Type.small).foregroundStyle(Ink.dim) }
            else {
                ForEach(Array(nets.enumerated()), id: \.offset) { _, n in
                    HStack(spacing: 12) {
                        Text(n.title).font(Type.small).foregroundStyle(Ink.text).lineLimit(1).frame(width: 84, alignment: .leading)
                        bars(n.values, top: top).frame(height: 24)
                        Text(Say.speed(n.now)).font(Type.small).foregroundStyle(Ink.text).monospacedDigit().lineLimit(1).frame(width: 66, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(n.title), \(Say.speed(n.now)) now")
                }
            }
        }
    }

    private func bars(_ v: [Double], top: Double) -> some View {
        Canvas { ctx, size in
            let gap: CGFloat = 1, w = (size.width - gap * CGFloat(v.count - 1)) / CGFloat(max(v.count, 1))
            for (i, x) in v.enumerated() {
                let h = max(1, size.height * CGFloat(x / top))
                ctx.fill(Path(CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)), with: .color(x > 0 ? Ink.text : Ink.softer))
            }
        }
    }

    private var names: [(name: String, title: String)] {
        let known = feed.networks.map { (name: $0.name, title: $0.displayName) }
        let extra = NetworkStats.shared.networks.filter { n in !known.contains { $0.name == n } }
        return known + extra.map { (name: $0, title: $0 == "default" ? "Default" : $0) }
    }
}
