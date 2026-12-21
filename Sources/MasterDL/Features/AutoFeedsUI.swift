import AppKit
import MasterCore
import SwiftUI

/// Page: RSS, podcast, torrent and YouTube channel feeds that download by themselves.
struct FeedsPage: View {
    @ObservedObject private var store = FeedStore.shared
    @State private var input = ""
    @State private var adding = false
    @State private var error: String?
    @State private var onlyNew = true
    @State private var editing: FeedID?
    @State private var open: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.feeds.isEmpty {
                    Text("Download new things by themselves").font(Type.title).padding(.bottom, 6)
                    Text("Follow a YouTube channel, a podcast or any feed. Master Downloader looks for new items and downloads them.")
                        .font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 14)
                }
                HStack(spacing: 10) {
                    TextField("", text: $input, prompt: Text("Paste a channel, podcast or feed address")).inkField()
                        .onSubmit(add).accessibilityLabel("Feed address")
                    Button(adding ? "Adding" : "Add feed", action: add).buttonStyle(.inkPrimary)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || adding)
                }
                SwitchLine("Only download what comes out from now on", on: $onlyNew).padding(.top, 10)
                if let error { Text(error).font(Type.body).foregroundStyle(Ink.bad).fixedSize(horizontal: false, vertical: true).padding(.top, 8) }

                if !store.feeds.isEmpty {
                    GroupTitle(title: "Your feeds", note: "\(store.feeds.filter(\.enabled).count) of \(store.feeds.count) on").padding(.top, 24).padding(.bottom, 8)
                    ForEach(store.feeds) { f in
                        FeedRow(feed: f, checking: store.checking.contains(f.id), open: open == f.id,
                                toggle: { open = open == f.id ? nil : f.id }, edit: { editing = FeedID(id: f.id) })
                        Rule()
                    }
                }
                HowTo(title: "Which addresses work", steps: Self.help, open: store.feeds.isEmpty).padding(.top, store.feeds.isEmpty ? 14 : 20)
            }
            .foregroundStyle(Ink.text)
            .frame(maxWidth: store.feeds.isEmpty ? 600 : .infinity)
            .padding(.horizontal, 20).padding(.top, store.feeds.isEmpty ? 24 : 14).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .onAppear { store.load(); AutoUI.install() }
        .sheet(item: $editing) { f in
            if let feed = store.feeds.first(where: { $0.id == f.id }) { FeedEditor(feed: feed) }
        }
    }

    private static var help: [Step] {
        [
            Step("A YouTube channel: open the channel and copy its address. A playlist address works too.", copy: "https://www.youtube.com/@BlenderOfficial"),
            Step("A podcast: use its RSS address, which is usually on the podcast's website under RSS or Subscribe.", copy: "https://example.com/podcast/feed.xml"),
            Step("Torrents: use the RSS address of the site. Every new torrent in it is added.", copy: "https://example.com/torrents/rss"),
            Step("Any other RSS or Atom feed, also addresses that start with feed://. The page linked by each new item is downloaded."),
            Step("To download only some items, add the feed and open Filters, for example only titles with 1080p."),
        ]
    }

    private func add() {
        let s = input.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !adding else { return }
        adding = true; error = nil
        Task {
            do { let f = try await store.add(s, onlyNew: onlyNew); input = ""; open = f.id }
            catch { self.error = Self.explain(error) }
            adding = false
        }
    }

    private static func explain(_ e: Error) -> String {
        let t = e.localizedDescription
        if t.contains("not an RSS") { return "That address is a normal web page, not a feed. Look for an RSS link on the site and paste that." }
        if t.hasPrefix("HTTP") { return "The site answered with an error (\(t)). Check the address and try again." }
        if t.contains("channel id") { return "That YouTube page is not a channel. Open the channel itself and copy its address." }
        return t.hasSuffix(".") ? t : t + "."
    }
}

private struct FeedID: Identifiable { let id: String }

private struct FeedRow: View {
    let feed: Feed
    let checking: Bool
    let open: Bool
    var toggle: () -> Void
    var edit: () -> Void
    private var store: FeedStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Button(action: toggle) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feed.name).font(Type.nameDone).foregroundStyle(feed.enabled ? Ink.text : Ink.dim).lineLimit(1)
                        Text(note).font(Type.small).foregroundStyle(feed.lastError == nil ? Ink.dim : Ink.bad).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Hides the latest items" : "Shows the latest items")
                Button(checking ? "Checking" : "Check now") { Task { await store.check(feed.id) } }.buttonStyle(.inkText).disabled(checking).fixedSize()
                Button("Filters", action: edit).buttonStyle(.inkText).fixedSize().help("Name, how often, folder and filters")
                InkToggle("Follow \(feed.name)", on: Binding(get: { feed.enabled }, set: { v in store.update(feed.id) { $0.enabled = v } }))
            }
            .padding(.vertical, 10)
            if open { items.padding(.bottom, 14) }
        }
        .contextMenu {
            Button("Check now") { Task { await store.check(feed.id) } }
            Button("Filters and settings…", action: edit)
            Button("Copy feed address") { Copying.text(feed.resolvedURL) }
            Divider()
            Button("Remove feed…", role: .destructive) { FeedRemoval.ask(feed) }
        }
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 6) {
            if feed.items.isEmpty { Text("Nothing seen in this feed yet.").foregroundStyle(Ink.dim) }
            ForEach(feed.items.prefix(15)) { it in
                HStack(spacing: 14) {
                    Text(it.date.map(Say.clock) ?? "").foregroundStyle(Ink.dim).lineLimit(1).frame(width: 50, alignment: .leading)
                    Text(it.title).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(word(it.status)).foregroundStyle(it.status.hasPrefix("error") ? Ink.bad : Ink.dim).lineLimit(1)
                }
                .help(it.title)
            }
        }
        .font(Type.body).monospacedDigit()
    }

    private func word(_ s: String) -> String {
        switch s {
        case "queued": "Downloaded"
        case "filtered": "Skipped by your filter"
        case "existing": "Was already there"
        case "duplicate": "Already downloaded"
        case "new": "New"
        default: s.hasPrefix("error: ") ? "Problem: " + s.dropFirst(7) : s
        }
    }

    private var note: String {
        if let e = feed.lastError { return "Could not check: \(e). It tries again by itself." }
        let kind = switch feed.kind { case "podcast": "Podcast"; case "torrent": "Torrents"; case "youtube": "YouTube"; default: "Feed" }
        var p = [kind, "checked \(FeedEvery.words(feed.intervalMinutes))"]
        p.append(feed.lastChecked.map { "last " + $0.formatted(.relative(presentation: .named)) } ?? "not checked yet")
        if !feed.include.isEmpty { p.append("only \(feed.include)") }
        if !feed.exclude.isEmpty { p.append("not \(feed.exclude)") }
        return p.joined(separator: ", ")
    }
}

private enum FeedEvery {
    static let choices = [5, 15, 30, 60, 180, 360, 720, 1440]
    static func title(_ m: Int) -> String { let w = words(m); return w.prefix(1).uppercased() + w.dropFirst() }
    static func words(_ m: Int) -> String { m < 60 ? "every \(m) minutes" : m == 60 ? "every hour" : m < 1440 ? "every \(m / 60) hours" : "once a day" }
}

@MainActor
private enum FeedRemoval {
    @discardableResult static func ask(_ f: Feed) -> Bool {
        guard Ask.yes("Remove “\(f.name)”?", "New items are no longer downloaded. Files you already have stay.", button: "Remove feed") else { return false }
        FeedStore.shared.remove(f.id)
        return true
    }
}

private struct FeedEditor: View {
    @State var feed: Feed
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingRow(title: "Name") { TextField("", text: $feed.name).inkField().frame(width: 260).accessibilityLabel("Name") }
                    SettingRow(title: "Check", note: "More often finds new items sooner.") {
                        Menu(FeedEvery.title(feed.intervalMinutes)) {
                            ForEach(FeedEvery.choices, id: \.self) { m in
                                Toggle(FeedEvery.title(m), isOn: Binding(get: { feed.intervalMinutes == m }, set: { _ in feed.intervalMinutes = m }))
                            }
                        }
                        .inkMenu(.soft)
                    }
                    SettingRow(title: "Save to", note: feed.folder.isEmpty ? "The usual folder" : (feed.folder as NSString).abbreviatingWithTildeInPath) {
                        HStack(spacing: 12) {
                            if !feed.folder.isEmpty { Button("Use the usual folder") { feed.folder = "" }.buttonStyle(.inkText) }
                            Button("Choose…") { AutoUI.chooseFolder { feed.folder = $0 } }.buttonStyle(.inkSoft)
                        }
                    }
                    filter("Only titles with", "Empty downloads every new item. Put | between words to allow any of them.", $feed.include, "1080p|S01")
                    filter("Skip titles with", "Skipped items are not downloaded later either.", $feed.exclude, "CAM|trailer")
                    Text("Both are regular expressions, and upper or lower case does not matter.").font(Type.small).foregroundStyle(Ink.dim).padding(.top, 10)
                    Text("Address").font(Type.small).foregroundStyle(Ink.dim).padding(.top, 14).padding(.bottom, 5)
                    CopyBox(text: feed.resolvedURL)
                }
                .padding(20)
            }
            Rule()
            HStack(spacing: 12) {
                Button("Remove feed…") { if FeedRemoval.ask(feed) { dismiss() } }.buttonStyle(.inkDanger)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.inkSoft).keyboardShortcut(.cancelAction)
                Button("Save") {
                    FeedStore.shared.update(feed.id) { $0.name = feed.name; $0.intervalMinutes = feed.intervalMinutes; $0.folder = feed.folder; $0.include = feed.include; $0.exclude = feed.exclude }
                    dismiss()
                }
                .buttonStyle(.inkPrimary).keyboardShortcut(.defaultAction).disabled(bad(feed.include) || bad(feed.exclude))
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .foregroundStyle(Ink.text).background(Backdrop(clear: false))
        .frame(width: 540, height: 520)
    }

    private func filter(_ title: String, _ note: String, _ text: Binding<String>, _ example: String) -> some View {
        SettingRow(title: title, note: bad(text.wrappedValue) ? "This is not a valid expression. Check the brackets." : note) {
            TextField("", text: text, prompt: Text(example)).inkField().frame(width: 200).accessibilityLabel(title)
        }
    }

    private func bad(_ p: String) -> Bool { !p.isEmpty && (try? NSRegularExpression(pattern: p)) == nil }
}
