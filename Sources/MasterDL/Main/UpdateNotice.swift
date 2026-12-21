import AppKit
import MasterCore
import SwiftUI

/// Knows whether a newer version is on GitHub. It only tells; the person installs it.
@MainActor
final class UpdateNotice: ObservableObject {
    static let shared = UpdateNotice()
    static let installLine = "curl -fsSL https://raw.githubusercontent.com/MrTamilTech/master-downloader/main/scripts/install-mac.sh | bash"

    @Published private(set) var release: UpdateCheck.Release?
    /// The banner over the list; closed until the version after this one.
    @Published private(set) var show = false
    @Published private(set) var said = ""
    @Published private(set) var busy = false
    private var loop: Task<Void, Never>?

    func start() {
        loop = Task {
            try? await Task.sleep(for: .seconds(10))        // the start belongs to the downloads
            while !Task.isCancelled {
                if SettingsStore.shared.current.checkForUpdates { await check() }
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    /// `asked`: someone pressed the button, so a failure and "nothing new" are said too.
    func check(asked: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await UpdateCheck.latest()
            release = UpdateCheck.isNewer(r.version, than: APIServer.version) ? r : nil
            show = release != nil && (asked || release?.version != SettingsStore.shared.current.updateSeen)
            said = release == nil ? "This is the newest version." : ""
        } catch {
            if asked { said = "GitHub could not be asked. Check the internet connection and try again." }
        }
    }

    func close() {
        show = false
        if let v = release?.version { SettingsStore.shared.update { $0.updateSeen = v } }
    }

    static func steps(_ r: UpdateCheck.Release) -> [Step] {
        [
            Step("Open Terminal, paste this line and press Return. It downloads the new version, checks it and puts it in Applications. Your list, settings and unfinished downloads stay.", copy: installLine,
                 button: ("Open Terminal", { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) })),
            Step("Or download it yourself from the release page. The steps are written there.", button: ("Open the release page", { open(r) })),
        ]
    }

    static func open(_ r: UpdateCheck.Release) { if let u = URL(string: r.page) { NSWorkspace.shared.open(u) } }
}

/// One line over the page: a new version is out.
struct UpdateBanner: View {
    @ObservedObject private var notice = UpdateNotice.shared
    @State private var how = false

    var body: some View {
        if notice.show, let r = notice.release {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(Tint.blue.words).accessibilityHidden(true)
                Text("Version \(r.version) is out").font(Type.heading).foregroundStyle(Ink.text)
                Text("You have \(APIServer.version)").font(Type.body).foregroundStyle(Ink.dim)
                Spacer(minLength: 0)
                Button("What's new") { UpdateNotice.open(r) }.buttonStyle(.glass())
                Button("How to update") { how = true }.buttonStyle(.glow(.blue))
                    .popover(isPresented: $how, arrowEdge: .bottom) {
                        HowTo(title: "Update to \(r.version)", steps: UpdateNotice.steps(r), open: true).padding(18).frame(width: 460)
                    }
                IconButton("xmark", "Close until the next version", .glassRound()) { notice.close() }
            }
            .lineLimit(1)
            .padding(.leading, 16).padding(.trailing, 9).frame(height: 48)
            .card(18, glow: Tint.blue.glow)
            .padding(.horizontal, 20).padding(.vertical, 6)
        }
    }
}

/// Settings: the version you have, and a way to look now.
struct UpdateLine: View {
    @ObservedObject private var notice = UpdateNotice.shared

    var body: some View {
        SettingRow(title: "Version \(APIServer.version)", note: notice.release.map { "Version \($0.version) is out" } ?? notice.said) {
            Button(notice.busy ? "Looking" : "Check now") { Task { await notice.check(asked: true) } }.buttonStyle(.inkSoft).disabled(notice.busy)
        }
        if let r = notice.release { HowTo(title: "Update to \(r.version)", steps: UpdateNotice.steps(r)) }
    }
}
