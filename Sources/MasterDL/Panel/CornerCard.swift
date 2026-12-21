import AppKit
import ApplicationServices
import MasterCore
import SwiftUI

@MainActor
final class LinkCardModel: ObservableObject, Identifiable {
    let id = UUID()
    let url: String
    /// App the link was copied from, when known.
    let app: String?
    @Published var info: LinkInfo?
    @Published var error: String?
    @Published var loading = true
    @Published var quality = SettingsStore.shared.current.defaultQuality
    private var task: Task<Void, Never>?

    init(url: String, app: String? = nil, ready: @escaping @MainActor () -> Void = {}) {
        self.url = url
        self.app = app
        task = Task { [weak self] in
            do {
                let i = try await LinkResolver.resolve(url)
                self?.info = i
                if let q = i.qualities.first, let want = Int(self?.quality ?? ""), q < want { self?.quality = "best" }
            } catch {
                self?.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self?.loading = false
            if !Task.isCancelled { ready() }
        }
    }

    func cancel() { task?.cancel() }

    var subtitle: String {
        guard let i = info else { return error == nil ? PanelText.link(url) : Links.host(url) ?? PanelText.link(url) }
        var p: [String] = []
        switch i.kind {
        case .media:
            p.append((i.isLive ? "Live video" : i.qualities.isEmpty ? "Audio or video" : "Video") + (i.site.map { " from \($0 == "Youtube" ? "YouTube" : $0)" } ?? ""))
            if let d = i.duration { p.append(Format.duration(d)) }
            if let q = i.qualities.first { p.append("up to \(q)p") }
        case .playlist: p.append("Playlist, \(i.entries.count) video\(i.entries.count == 1 ? "" : "s")")
        case .torrent:
            p.append("Torrent")
            if let n = i.torrentFiles?.count, n > 1 { p.append("\(n) files") }
            if let s = i.size { p.append(Format.bytes(s)) }
        default:
            p.append(i.size.map { "File, \(Format.bytes($0))" } ?? "File, size not known")
            if let h = i.site ?? Links.host(url) { p.append("from \(h)") }
        }
        return p.joined(separator: ", ")
    }

    /// "1080p"; for "best", the best this video has.
    var qualityName: String {
        if quality != "best" { return quality + "p" }
        return info?.qualities.first.map { "\($0)p" } ?? ""
    }

    /// YouTube "?t=83" / "&t=1m23s": where a clip should start.
    static func timestamp(_ url: String) -> Double? {
        guard let t = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "t" || $0.name == "start" })?.value else { return nil }
        if let s = Double(t.replacingOccurrences(of: "s", with: "")) { return s }
        var total = 0.0, num = ""
        for c in t {
            if c.isNumber { num.append(c) } else {
                let v = Double(num) ?? 0
                total += c == "h" ? v * 3600 : c == "m" ? v * 60 : v
                num = ""
            }
        }
        return total > 0 ? total : nil
    }
}

/// How much time the card has left. One animation that Core Animation runs on its own; the app does not draw frames.
@MainActor
final class Countdown {
    let line = CALayer()
    private var left = 0.0
    private var since: Date?
    private var work: DispatchWorkItem?
    private var done: () -> Void = {}
    private(set) var started = false

    init() {
        line.anchorPoint = .zero
        line.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "backgroundColor": NSNull()]
    }

    func start(_ seconds: Double, then: @escaping () -> Void) {
        work?.cancel()
        done = then
        left = seconds
        started = true
        line.removeAllAnimations()
        let a = CABasicAnimation(keyPath: "transform.scale.x")
        a.fromValue = 1
        a.toValue = 0
        a.duration = seconds
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        line.speed = 1; line.timeOffset = 0; line.beginTime = 0
        line.add(a, forKey: "left")
        run()
    }

    func pause() {
        guard started, let s = since else { return }
        work?.cancel()
        left = max(0.3, left - Date().timeIntervalSince(s))
        since = nil
        let t = line.convertTime(CACurrentMediaTime(), from: nil)
        line.speed = 0
        line.timeOffset = t
    }

    func resume() {
        guard started, since == nil else { return }
        let t = line.timeOffset
        line.speed = 1; line.timeOffset = 0; line.beginTime = 0
        line.beginTime = line.convertTime(CACurrentMediaTime(), from: nil) - t
        run()
    }

    func stop() {
        work?.cancel()
        since = nil
        started = false
        line.removeAllAnimations()
    }

    private func run() {
        since = Date()
        let w = DispatchWorkItem { [weak self] in self?.done() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + left, execute: w)
    }
}

private struct CountdownLine: NSViewRepresentable {
    let countdown: Countdown

    final class Holder: NSView {
        var line: CALayer?
        override func layout() { super.layout(); place() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); place() }
        func place() {
            line?.bounds = CGRect(origin: .zero, size: bounds.size)
            effectiveAppearance.performAsCurrentDrawingAppearance { line?.backgroundColor = NSColor(hex: Tint.sky.a).cgColor }
        }
    }

    func makeNSView(context: Context) -> Holder {
        let v = Holder()
        v.wantsLayer = true
        v.line = countdown.line
        v.layer?.addSublayer(countdown.line)
        return v
    }
    func updateNSView(_ v: Holder, context: Context) { v.place() }
}

/// Small card in a screen corner: a copied link with its choices, or a short message.
@MainActor
final class CornerCard {
    static let shared = CornerCard()
    private var card: FloatPanel?
    private var model: LinkCardModel?
    private var note: FloatPanel?
    private var noteWork: DispatchWorkItem?
    private let countdown = Countdown()
    private var hovering = false
    private var menusOpen = 0
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// Self test only: nothing goes away by itself.
    var hold = false

    private var enabled: Bool { SettingsStore.shared.current.linkCardEnabled }

    func start() {}

    func stop() {
        dismiss()
        hideNote()
    }

    func applySettings() {
        guard enabled else { stop(); return }
        if let c = card { place(c, c.frame.height) }
    }

    // MARK: short message

    /// Short message ("Done", "Copied"…) that goes away by itself. Never steals focus, never replaces a link card.
    func flash(_ title: String, detail: String, symbol: String, tint: Color = .primary) {
        guard enabled, card == nil else { return }
        hideNote()
        let p = FloatPanel(width: 412, height: 80, level: .statusBar, root: NoteView(title: title, detail: detail, symbol: symbol, bad: tint == .red || tint == .orange))
        note = p
        p.layoutNow()
        place(p, NoteView.height, width: NoteView.width(title, detail))
        reveal(p)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(title). \(detail)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        guard !hold else { return }
        let work = DispatchWorkItem { [weak self] in self?.hideNote() }
        noteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    fileprivate func hideNote() {
        noteWork?.cancel()
        noteWork = nil
        note?.tearDown()
        note = nil
    }

    // MARK: link card

    /// A copied or dropped link: show the choices.
    func offer(link: String, from app: String? = nil) {
        guard enabled else {
            AppModel.shared.openAdd(link)
            return
        }
        hideNote()
        dismiss()
        let m = LinkCardModel(url: link, app: app) { [weak self] in self?.count(restart: true) }
        model = m
        let p = FloatPanel(width: 412, height: 420, level: .statusBar, root: LinkCard(card: m, countdown: countdown) { [weak self] h in
            if let c = self?.card { self?.place(c, h) }
        }) { [weak self] inside in self?.pointer(inside) }
        p.setAccessibilityLabel("Copied link")
        card = p
        p.layoutNow()
        place(p, p.frame.height)
        reveal(p)
        watch()
        Sounds.haptic()
        // The time starts when the link has been read, or after 30 seconds when the site is slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak m] in
            if let m, self?.model === m { self?.count(restart: false) }
        }
    }

    func dismiss() {
        countdown.stop()
        model?.cancel()
        model = nil
        hovering = false
        menusOpen = 0
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        card?.tearDown()
        card = nil
    }

    private func count(restart: Bool) {
        guard card != nil, !hold, restart || !countdown.started else { return }
        countdown.start(max(2, SettingsStore.shared.current.linkCardSeconds)) { [weak self] in self?.dismiss() }
        if hovering || menusOpen > 0 { countdown.pause() }
    }

    private func pointer(_ inside: Bool) {
        hovering = inside
        if inside { countdown.pause() } else if menusOpen == 0 { countdown.resume() }
    }

    private func watch() {
        let c = NotificationCenter.default
        observers.append(c.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { let s = CornerCard.shared; s.menusOpen += 1; s.countdown.pause() }
        })
        observers.append(c.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let s = CornerCard.shared
                s.menusOpen = max(0, s.menusOpen - 1)
                if s.menusOpen == 0, !s.hovering { s.countdown.resume() }
            }
        })
        // Esc closes the card. In other apps macOS only tells us about keys if the person allowed Accessibility; we never ask for it.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in
            if e.keyCode == 53, NSApp.keyWindow == nil || NSApp.keyWindow is FloatPanel == false { MainActor.assumeIsolated { CornerCard.shared.dismiss() }; return nil }
            return e
        }) { monitors.append(m) }
        if AXIsProcessTrusted(), let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { e in
            if e.keyCode == 53 { MainActor.assumeIsolated { CornerCard.shared.dismiss() } }
        }) { monitors.append(m) }
    }

    // MARK: window

    /// Keeps the window in the chosen corner of the screen with the pointer.
    private func place(_ p: FloatPanel, _ height: CGFloat, width: CGFloat? = nil) {
        guard let s = p.isVisible ? p.screen ?? NSScreen.underMouse : NSScreen.underMouse else { return }
        let a = s.visibleFrame.insetBy(dx: 16, dy: 16), corner = SettingsStore.shared.current.linkCardCorner
        let w = width ?? p.frame.width, h = height.rounded(.up)
        let f = NSRect(x: corner.hasSuffix("Left") ? a.minX : a.maxX - w, y: corner.hasPrefix("top") ? a.maxY - h : a.minY, width: w, height: h)
        if p.frame != f { p.setFrame(f, display: true); p.invalidateShadow() }
    }

    private func reveal(_ p: FloatPanel) {
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; p.animator().alphaValue = 1 }
    }
}

/// One line: what happened, and to what. A click opens the panel.
struct NoteView: View {
    var title: String
    var detail: String
    var symbol: String
    var bad: Bool
    static let height: CGFloat = 46

    static func width(_ title: String, _ detail: String) -> CGFloat {
        let t = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        let d = (detail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        return min(412, max(160, (t + d + 92).rounded(.up)))
    }

    var body: some View {
        let w = Self.width(title, detail)
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(width: 26, height: 26)
                .background(Circle().fill((bad ? Tint.red : title == "Done" ? .green : .blue).fill))
            Text(title).font(Type.heading).foregroundStyle(bad ? Ink.bad : Ink.text).fixedSize()
            Text(detail).font(Type.body).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.leading, 11).padding(.trailing, 14)
        .frame(width: w, height: Self.height)
        .floatingGlass(Self.height / 2)
        .contentShape(Rectangle())
        .onTapGesture { CornerCard.shared.hideNote(); MenuPanel.shared.show(.downloads) }
        .frame(width: 412, alignment: .leading)
    }
}

struct LinkCard: View {
    @ObservedObject var card: LinkCardModel
    let countdown: Countdown
    var resized: (CGFloat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.app.map { "Link copied from \($0)" } ?? "Link").font(Type.body).foregroundStyle(Ink.dim).lineLimit(1)
                Spacer()
                Button("Dismiss") { CornerCard.shared.dismiss() }.buttonStyle(QuietWord()).fixedSize()
            }
            HStack(spacing: 13) {
                FileTile(look, key: card.info?.thumbnail.flatMap { $0.hasPrefix("https://") && SettingsStore.shared.current.proxyURL.isEmpty ? $0 : nil }, size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.text)
                        .lineLimit(card.error == nil ? 2 : 4).fixedSize(horizontal: false, vertical: true)
                        .help(card.url)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(card.subtitle).font(Type.body).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if !choices.isEmpty { qualityMenu }
                    }
                }
            }
            .padding(.top, 10)
            actions.padding(.top, 14)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 18)
        .frame(width: 412)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { CountdownLine(countdown: countdown).frame(height: 4).accessibilityHidden(true) }
        .floatingGlass(22)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
    }

    private var title: String {
        card.error ?? card.info?.title ?? card.info?.filename ?? (card.loading ? "Reading the link" : PanelText.link(card.url))
    }

    private var look: FileLook {
        switch card.info?.kind {
        case .media, .playlist: .video
        case .torrent: .torrent
        default: card.url.lowercased().hasPrefix("magnet:") ? .torrent : FileLook(name: card.info?.filename ?? card.url)
        }
    }

    private var choices: [Int] {
        guard card.info?.kind == .media else { return [] }
        return (card.info?.qualities ?? []).filter { [2160, 1440, 1080, 720, 480, 360].contains($0) }
    }

    private var qualityMenu: some View {
        Menu {
            Picker("Quality", selection: $card.quality) {
                Text("Best").tag("best")
                ForEach(choices, id: \.self) { Text("\($0)p").tag(String($0)) }
            }
            .pickerStyle(.inline)
        } label: { Text("Change quality") }
        .menuStyle(.button).buttonStyle(.inkText).menuIndicator(.hidden).fixedSize()
        .accessibilityValue(card.qualityName)
    }

    @ViewBuilder private var actions: some View {
        let app = AppModel.shared
        if let info = card.info {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if info.kind == .playlist {
                        Button("Choose videos") { finish { app.openAdd(card.url) } }.buttonStyle(.inkPrimary)
                    } else if info.kind == .torrent, (info.torrentFiles?.count ?? 0) > 1, SettingsStore.shared.current.torrentAskFiles {
                        Button("Choose files") { finish { app.openAdd(card.url) } }.buttonStyle(.inkPrimary)
                    } else {
                        Button(info.kind == .media && !card.qualityName.isEmpty && !info.qualities.isEmpty ? "Download \(card.qualityName)" : "Download") {
                            finish { app.quickAdd(card.url, mode: .best, source: .clipboard, info: info, quality: card.quality) }
                        }
                        .buttonStyle(.inkPrimary)
                    }
                    if info.kind == .media {
                        Button("Clip") {
                            finish { ClipWindow.open(url: card.url, startAt: LinkCardModel.timestamp(card.url), title: info.title, info: info) }
                        }
                        .help("Cut out a part")
                        Button("Audio only") { finish { app.quickAdd(card.url, mode: .audio, source: .clipboard, info: info) } }
                            .help("Saves as \(SettingsStore.shared.current.defaultAudioFormat.uppercased())")
                    }
                    Button("More") { finish { app.openAdd(card.url) } }.help("All choices, in the window")
                }
                if info.kind == .media, let t = LinkCardModel.timestamp(card.url) {
                    let end = min(t + 30, info.duration ?? t + 30)
                    Button("Get 30 s from \(Format.duration(t))") {
                        finish { app.quickAdd(card.url, mode: .best, source: .clipboard, info: info, quality: card.quality, clip: (t, end)) }
                    }
                    .help("The link points to this moment")
                }
            }
            .buttonStyle(.inkSoft)
        } else if card.error != nil {
            HStack(spacing: 8) {
                Button("Try again") { CornerCard.shared.offer(link: card.url, from: card.app) }.buttonStyle(.inkPrimary)
                Button("Open in window") { finish { app.openAdd(card.url) } }.buttonStyle(.inkSoft)
            }
        } else {
            Button("More") { finish { app.openAdd(card.url) } }.buttonStyle(.inkSoft)
        }
    }

    private func finish(_ run: () -> Void) {
        CornerCard.shared.dismiss()
        run()
    }
}
