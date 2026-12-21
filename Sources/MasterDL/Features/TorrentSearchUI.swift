import AppKit
import MasterCore
import SwiftUI

/// Page: torrent search over the sources the person added (Torznab, from Jackett or Prowlarr).
struct TorrentSearchPage: View {
    private enum Column: String { case name = "Name", size = "Size", seeds = "Seeds", peers = "Peers", source = "Source", date = "Date" }

    @State private var sources: [TorznabSource] = SettingsStore.shared.current.torrentSearchSources
    @State private var query = ""
    @State private var results: [TorrentSearchResult] = []
    @State private var errors: [String] = []
    @State private var searching = false
    @State private var searched = ""
    @State private var only = "all"
    @State private var picked = Picking()
    @State private var sort = Column.seeds
    @State private var up = false
    @State private var width: CGFloat = 0
    @State private var adding = false
    @FocusState private var typing: Bool
    @FocusState private var inList: Bool

    var body: some View {
        VStack(spacing: 0) {
            if sources.isEmpty { setUp }
            else {
                bar
                if adding { SourceForm(done: added).padding(.horizontal, 20).padding(.bottom, 16) }
                content
            }
        }
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { sources = SettingsStore.shared.current.torrentSearchSources; typing = !sources.isEmpty }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            sources = SettingsStore.shared.current.torrentSearchSources        // after a visit to Settings
        }
    }

    // MARK: search line

    private var bar: some View {
        HStack(spacing: 10) {
            TextField("", text: $query, prompt: Text("Name of what you are looking for")).inkField()
                .focused($typing).onSubmit(search).accessibilityLabel("Search torrents")
            Button(searching ? "Searching" : "Search", action: search).buttonStyle(.inkPrimary)
                .disabled(searching || query.trimmingCharacters(in: .whitespaces).isEmpty)
            Menu(only == "all" ? "All sources" : only) {
                Toggle("All sources", isOn: Binding(get: { only == "all" }, set: { _ in only = "all" }))
                ForEach(sources) { s in Toggle(label(s), isOn: Binding(get: { only == label(s) }, set: { _ in only = label(s) })) }
                Divider()
                Button("Add a source") { adding = true }
                Button("Manage sources in Settings") { SettingsOpener.show() }
            }
            .inkMenu(.soft)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    // MARK: results

    @ViewBuilder private var content: some View {
        let rows = shown
        if searched.isEmpty {
            middle(searching ? "Searching" : "Search \(sources.count == 1 ? label(sources[0]) : "\(sources.count) sources")",
                   searching ? "Slow sources can take up to 25 seconds." : "Type a name and press Return. Double-click a result to download it.")
        } else if rows.isEmpty {
            middle(searching ? "Searching" : "Nothing found for “\(searched)”", errors.isEmpty ? "Try fewer or different words." : errors.joined(separator: "\n"), bad: !errors.isEmpty)
        } else {
            header
            Rule().padding(.horizontal, 20)
            list(rows)
            if !errors.isEmpty {
                Text(errors.joined(separator: "\n")).font(Type.small).foregroundStyle(Ink.bad).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            }
            Rule()
            HStack(spacing: 16) {
                Text(picked.ids.isEmpty ? Say.count(rows.count, "result") : "\(picked.ids.count) of \(rows.count) selected").font(Type.body).foregroundStyle(Ink.dim).monospacedDigit()
                Spacer()
                Button(picked.ids.count > 1 ? "Download \(picked.ids.count) torrents" : "Download") { download(picked.ids) }
                    .buttonStyle(.inkPrimary).disabled(picked.ids.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
    }

    private func middle(_ title: String, _ note: String, bad: Bool = false) -> some View {
        VStack(spacing: 6) {
            Text(title).font(Type.heading).lineLimit(2)
            Text(note).font(Type.body).foregroundStyle(bad ? Ink.bad : Ink.dim).textSelection(.enabled)
        }
        .multilineTextAlignment(.center).padding(30).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var wide: Bool { width == 0 || width >= 740 }

    private var header: some View {
        HStack(spacing: 12) {
            title(.name).frame(maxWidth: .infinity, alignment: .leading)
            title(.size).frame(width: 74, alignment: .trailing)
            title(.seeds).frame(width: 56, alignment: .trailing)
            title(.peers).frame(width: 56, alignment: .trailing)
            if wide { title(.source).frame(width: 92, alignment: .leading); title(.date).frame(width: 88, alignment: .trailing) }
        }
        .padding(.horizontal, 32).padding(.bottom, 7)
    }

    private func title(_ c: Column) -> some View {
        Button { if sort == c { up.toggle() } else { sort = c; up = c == .name || c == .source } } label: {
            HStack(spacing: 4) {
                Text(c.rawValue).font(sort == c ? Font.system(size: 12, weight: .semibold) : Type.small).foregroundStyle(sort == c ? Ink.text : Ink.dim)
                if sort == c { Image(systemName: up ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .lineLimit(1).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(c.rawValue)")
        .accessibilityValue(sort == c ? (up ? "ascending" : "descending") : "")
    }

    private func list(_ rows: [TorrentSearchResult]) -> some View {
        let ids = rows.map(\.id)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { r in
                        row(r)
                            .onTapGesture {
                                inList = true
                                let (count, flags) = Click.now
                                if count == 2, flags.isEmpty { download([r.id]) } else { picked.click(r.id, in: ids, flags: flags) }
                            }
                            .contextMenu {
                                let many = picked.ids.contains(r.id) && picked.ids.count > 1
                                Button(many ? "Download \(picked.ids.count) torrents" : "Download") { download(many ? picked.ids : [r.id]) }
                                Button(many ? "Copy links" : "Copy link") {
                                    Copying.text(rows.filter { many ? picked.ids.contains($0.id) : $0.id == r.id }.map(\.link).joined(separator: "\n"))
                                }
                            }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 6)
            }
            .focusable().focused($inList).focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { k in
                switch k.key {
                case .upArrow, .downArrow: if let id = picked.move(k.key == .upArrow ? -1 : 1, in: ids, extend: k.modifiers.contains(.shift)) { proxy.scrollTo(id) }
                case .return: guard !picked.ids.isEmpty else { return .ignored }; download(picked.ids)
                case .escape: picked.set(nil)
                default: if k.characters == "a", k.modifiers.contains(.command) { picked.all(ids) } else { return .ignored }
                }
                return .handled
            }
        }
    }

    private func row(_ r: TorrentSearchResult) -> some View {
        let on = picked.ids.contains(r.id)
        return HStack(spacing: 12) {
            Text(r.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            Text(r.size > 0 ? Format.bytes(r.size) : "").foregroundStyle(Ink.dim).frame(width: 74, alignment: .trailing)
            Text("\(r.seeders)").fontWeight(r.seeders > 0 ? .semibold : .regular).foregroundStyle(r.seeders > 0 ? Ink.text : Ink.dim).frame(width: 56, alignment: .trailing)
            Text("\(r.peers)").foregroundStyle(Ink.dim).frame(width: 56, alignment: .trailing)
            if wide {
                Text(r.source).foregroundStyle(Ink.dim).lineLimit(1).frame(width: 92, alignment: .leading)
                Text(r.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "").foregroundStyle(Ink.dim).lineLimit(1).frame(width: 88, alignment: .trailing)
            }
        }
        .font(Type.body).monospacedDigit()
        .padding(.horizontal, 12).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 5).fill(on ? Ink.softer : .clear))
        .contentShape(Rectangle())
        .help("\(r.title)\n\(r.source)\(r.date.map { ", " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "")")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(r.title), \(Format.bytes(r.size)), \(Say.count(r.seeders, "seed")), \(Say.count(r.peers, "peer")), \(r.source)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Download") { download([r.id]) }
    }

    private var shown: [TorrentSearchResult] {
        let list = results.filter { only == "all" || $0.source == only }
        let asc: [TorrentSearchResult]
        switch sort {
        case .name: asc = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .size: asc = list.sorted { $0.size < $1.size }
        case .seeds: asc = list.sorted { $0.seeders < $1.seeders }
        case .peers: asc = list.sorted { $0.peers < $1.peers }
        case .source: asc = list.sorted { $0.source.localizedStandardCompare($1.source) == .orderedAscending }
        case .date: asc = list.sorted { $0.sortDate < $1.sortDate }
        }
        return up ? asc : asc.reversed()
    }

    // MARK: set up

    private var setUp: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Connect a search source first").font(Type.title).padding(.bottom, 6)
                Text("Master Downloader has no torrent sites of its own. It asks Jackett or Prowlarr, free programs that run on your Mac and search the sites you choose in them. You do this once.")
                    .font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 14)
                SourceForm(done: added).padding(.bottom, 10)
                SourceHelp(open: true)
            }
            .frame(maxWidth: 600)
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func added() {
        sources = SettingsStore.shared.current.torrentSearchSources
        adding = false
        typing = true
    }

    private func label(_ s: TorznabSource) -> String { s.name.isEmpty ? (URL(string: s.url)?.host ?? "Source") : s.name }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        sources = SettingsStore.shared.current.torrentSearchSources
        guard !q.isEmpty, !sources.isEmpty, !searching else { return }
        searching = true
        Task {
            let usable = sources.map { s -> TorznabSource in var c = s; c.name = label(s); return c }
            let r = await TorznabClient.search(usable, query: q)
            results = r.results
            errors = r.errors
            picked.set(nil)
            searched = q
            searching = false
        }
    }

    /// Every picked result goes to Add, one link per line.
    private func download(_ ids: Set<String>) {
        let links = shown.filter { ids.contains($0.id) }.map(\.link)
        guard !links.isEmpty else { return }
        AppModel.shared.openAdd(links.joined(separator: "\n"))
    }
}

/// Address and key of a new source, with a test.
private struct SourceForm: View {
    var done: () -> Void
    @State private var name = ""
    @State private var url = ""
    @State private var key = ""
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    private var source: TorznabSource { TorznabSource(name: name.trimmingCharacters(in: .whitespaces), url: url.trimmingCharacters(in: .whitespacesAndNewlines), apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var ok: Bool { source.url.lowercased().hasPrefix("http") && URL(string: source.url)?.host != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                field("Address") { TextField("", text: $url, prompt: Text("http://localhost:9117/api/v2.0/indexers/all/results/torznab/")).inkField().accessibilityLabel("Torznab address") }
                field("API key") { SecureField("", text: $key, prompt: Text("Copied from Jackett or Prowlarr")).inkField().accessibilityLabel("API key") }
                field("Name") { TextField("", text: $name, prompt: Text("Jackett")).inkField().accessibilityLabel("Name of the source") }
            }
            HStack(spacing: 14) {
                Button("Add source") {
                    let s = source
                    SettingsStore.shared.update { $0.torrentSearchSources.append(s) }
                    done()
                }
                .buttonStyle(.inkPrimary).disabled(!ok)
                Button(testing ? "Testing" : "Test") { test() }.buttonStyle(.inkSoft).disabled(!ok || testing)
                if let r = result { Text(r.text).font(Type.body).foregroundStyle(r.ok ? Ink.text : Ink.bad).lineLimit(2) }
            }
        }
    }

    private func field<F: View>(_ t: String, @ViewBuilder _ f: () -> F) -> some View {
        GridRow { Text(t).font(Type.body).foregroundStyle(Ink.dim).frame(width: 60, alignment: .leading); f() }
    }

    private func test() {
        testing = true; result = nil
        let s = source
        Task {
            let r = await TorznabClient.search([s], query: "linux")
            if let e = r.errors.first { result = (false, "It did not answer: \(e.replacingOccurrences(of: "\(s.name.isEmpty ? "Source" : s.name): ", with: ""))") }
            else { result = (true, r.results.isEmpty ? "It answers, but found nothing for “linux”. Add a site in it first." : "Works, \(Say.count(r.results.count, "result")) for “linux”") }
            testing = false
        }
    }
}

/// Where the address and the key come from.
struct SourceHelp: View {
    var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HowTo(title: "Get the address and key from Jackett", steps: [
                Step("Install Jackett. With Homebrew, paste this in Terminal. Without it, use the download page.", copy: "brew install jackett && brew services start jackett", button: ("Open the Jackett download page", { web("https://github.com/Jackett/Jackett/releases/latest") })),
                Step("Open Jackett in the browser and press Add indexer to choose the sites it may search.", copy: "http://localhost:9117", button: ("Open Jackett", { web("http://localhost:9117") })),
                Step("This address searches every site you added. Copy it into Address above.", copy: "http://localhost:9117/api/v2.0/indexers/all/results/torznab/"),
                Step("The API key is at the top right of the Jackett page. Copy it into API key above, then press Test."),
            ], open: open)
            HowTo(title: "Get the address and key from Prowlarr", steps: [
                Step("Install Prowlarr and open it.", copy: "brew install --cask prowlarr", button: ("Open the Prowlarr website", { web("https://prowlarr.com") })),
                Step("Open Prowlarr in the browser, then press Add Indexer to choose a site.", copy: "http://localhost:9696", button: ("Open Prowlarr", { web("http://localhost:9696") })),
                Step("Each site has its own address. For the first one it is this; the number is the site's id in Prowlarr. Add one source per site.", copy: "http://localhost:9696/1/api"),
                Step("The API key is in Prowlarr under Settings, General, Security. Copy it into API key above, then press Test."),
            ])
        }
    }

    @MainActor private func web(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}
