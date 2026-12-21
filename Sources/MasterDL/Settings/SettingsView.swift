import AppKit
import MasterCore
import SwiftUI

struct SettingsView: View {
    @StateObject private var model = SettingsModel()
    @ObservedObject private var nav = SettingsNav.shared
    @State private var query = ""
    @State private var chosen = 0
    /// False once the window closes: the page and everything it watches are let go.
    @State private var showing = true
    @FocusState private var searching: Bool

    private var hits: [SettingID] { SettingID.search(query) }
    private var finding: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(Type.heading).foregroundStyle(Ink.text)
                .frame(height: 52).padding(.leading, 82)
                .accessibilityAddTraits(.isHeader)
            if showing {
                search
                HStack(alignment: .top, spacing: 30) {
                    pageList
                    if finding {
                        SettingsSearchResults(query: query, hits: hits, chosen: min(chosen, max(0, hits.count - 1))) { pick($0) }
                            .padding(.top, 20)
                    } else {
                        page
                    }
                }
                .padding(.top, 6)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        .frame(width: 860)
        .frame(minHeight: 460, idealHeight: 700, maxHeight: .infinity, alignment: .top)
        .background(Backdrop())
        .ignoresSafeArea()
        .navigationTitle("Settings")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background(SettingsWindowSetup(onOpen: { model.reload(); showing = true }, onClose: { showing = false; query = "" }))
        .tint(Ink.text)
    }

    private var search: some View {
        TextField("", text: $query, prompt: Text("Find a setting").foregroundStyle(Ink.dim))
            .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(Ink.text)
            .focused($searching)
            .padding(.horizontal, 14).frame(height: 42)
            .background(Capsule().fill(Ink.soft)).modifier(Rim(radius: 21))
            .overlay(alignment: .trailing) {
                if !query.isEmpty { Button("Clear") { query = "" }.buttonStyle(.inkText).padding(.trailing, 14) }
            }
            .accessibilityLabel("Find a setting")
            .onChange(of: query) { _, _ in chosen = 0 }
            .onKeyPress(.downArrow) { guard finding else { return .ignored }; chosen = max(0, min(chosen + 1, hits.count - 1)); return .handled }
            .onKeyPress(.upArrow) { guard finding else { return .ignored }; chosen = max(chosen - 1, 0); return .handled }
            .onKeyPress(.escape) { guard finding else { return .ignored }; query = ""; return .handled }
            .onSubmit { if hits.indices.contains(chosen) { pick(hits[chosen]) } }
            .background {
                Button("Find") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
            }
    }

    private func pick(_ id: SettingID) {
        query = ""
        nav.go(id)
    }

    private var pageList: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsPage.allCases) { p in
                let on = p == nav.page && !finding
                Button { query = ""; nav.show(p) } label: {
                    Text(p.title)
                        .font(on ? Type.heading : Type.body)
                        .foregroundStyle(on ? .white : Ink.text)
                        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .background { if on { Capsule().fill(Tint.blue.fill).shadow(color: Tint.blue.glow.opacity(0.45), radius: 7, y: 2) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(width: 170, alignment: .leading)
        .padding(.top, 20)
    }

    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SettingsPageBody(page: nav.page, model: model)
                    .padding(.top, 20).padding(.bottom, 40).padding(.trailing, 14)
                    .padding(.leading, 10)   // room for the search highlight
            }
            .id(nav.page)
            .padding(.trailing, -14)   // room for the scroll bar without narrowing the rows
            .padding(.leading, -10)
            .task(id: nav.jumps) {
                guard let t = nav.target, t.info.page == nav.page else { return }
                try? await Task.sleep(nanoseconds: 60_000_000)   // the page must be laid out first
                proxy.scrollTo(t, anchor: t.isHelp ? .top : .center)
            }
        }
    }
}

/// One page, without the window around it.
struct SettingsPageBody: View {
    let page: SettingsPage
    @ObservedObject var model: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title).font(Type.title).foregroundStyle(Ink.text).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            switch page {
            case .general: GeneralPage(model: model)
            case .networks: NetworksPage(model: model)
            case .video: VideoPage(model: model)
            case .torrents: TorrentsPage(model: model)
            case .copied: CopiedPage(model: model)
            case .automation: AutomationSettingsSection(model: model)
            case .browser: BrowserPage(model: model)
            case .phone: RemoteSettingsSection(model: model); EditorSettingsSection(model: model)
            case .shortcuts: ShortcutsPage(model: model)
            case .look: LookPage(model: model)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Plain title bar, and a word when the window opens, comes back or closes.
private struct SettingsWindowSetup: NSViewRepresentable {
    let onOpen: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.onOpen = onOpen; v.onClose = onClose }

    final class Probe: NSView {
        var onOpen: () -> Void = {}
        var onClose: () -> Void = {}
        private var watching: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
            guard let w = window else { return }
            dress(w)
            DispatchQueue.main.async { [weak self] in self?.dress(w) }
            let c = NotificationCenter.default
            watching = [
                c.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self, weak w] _ in MainActor.assumeIsolated { w.map { self?.dress($0) }; self?.onOpen() } },
                c.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.onClose() } },
            ]
        }

        /// SwiftUI puts its own title bar back while it opens the window, so this runs again after that.
        private func dress(_ w: NSWindow) {
            w.title = "Settings"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask.insert([.fullSizeContentView, .resizable])
            w.backgroundColor = NSColor(Ink.bg)
        }
    }
}
