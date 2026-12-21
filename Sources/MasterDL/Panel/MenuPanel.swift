import AppKit
import Combine
import MasterCore
import SwiftUI

enum PanelSection: String, CaseIterable { case downloads, clipboard, shelf }

/// What the panel shows. Follows the downloads only while the panel is open.
@MainActor
final class PanelModel: ObservableObject {
    static let shared = PanelModel()
    @Published var jobs: [Job] = []
    /// Section asked for by `show(_:)`: it opens fully and scrolls into view.
    @Published var asked: PanelSection?
    @Published var dropping = false
    /// Choosing several downloads, to remove them together.
    @Published var picking = false { didSet { if !picking { picked = [] } } }
    @Published var picked: Set<String> = []
    /// Cleared items that "Undo" brings back (kept for 8 seconds).
    @Published private(set) var undo: [Job] = []
    @Published var maxHeight: CGFloat = 560
    private var feed: AnyCancellable?
    private var signature: [String] = []
    private var lastSet = Date.distantPast

    var speed: Double { jobs.reduce(0) { $0 + ($1.status == .downloading || $1.status == .seeding ? $1.speed : 0) } }

    /// Progress comes through once a second; added, removed or changed downloads at once.
    func follow() {
        signature = []
        lastSet = .distantPast
        feed = DownloadManager.shared.$jobs.sink { [weak self] list in
            guard let self else { return }
            let sig = list.map { $0.id + $0.status.rawValue }
            guard sig != self.signature || Date().timeIntervalSince(self.lastSet) >= 0.95 else { return }
            self.signature = sig
            self.lastSet = Date()
            self.jobs = list
            if self.picking { self.picked.formIntersection(list.map(\.id)) }
        }
    }

    func unfollow() {
        feed = nil
        jobs = []
        asked = nil
        dropping = false
        picking = false
    }

    func clear(completed: Bool, failed: Bool) {
        let gone = DownloadManager.shared.clearFinished(completed: completed, failed: failed)
        offerUndo(gone)
    }

    private func offerUndo(_ gone: [Job]) {
        guard !gone.isEmpty else { return }
        undo = gone
        Sounds.haptic()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.undo.map(\.id) == gone.map(\.id) { self?.undo = [] }
        }
    }

    /// Takes the ticked downloads off the list. The files stay.
    func removePicked() {
        let gone = jobs.filter { picked.contains($0.id) }
        gone.forEach { DownloadManager.shared.remove($0.id) }
        picking = false
        offerUndo(gone.filter(\.keepsFile))
    }

    func undoClear() {
        DownloadManager.shared.restore(undo)
        undo = []
    }
}

/// The menu bar item and the panel under it.
@MainActor
final class MenuPanel {
    static let shared = MenuPanel()
    private let model = PanelModel.shared
    private var item: NSStatusItem?
    private var panel: FloatPanel?
    private var feed: AnyCancellable?
    private var shown: StatusLook?

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var openWork: DispatchWorkItem?
    private var openedByHover = false
    private var menusOpen = 0
    private var closedAt = Date.distantPast
    private var demo = false

    static var width: CGFloat { SettingsStore.shared.current.panelSize == "medium" ? 520 : 440 }
    static var isMedium: Bool { SettingsStore.shared.current.panelSize == "medium" }

    // MARK: menu bar item

    func start() {
        guard item == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        i.autosaveName = "MasterDownloader"
        item = i
        if let b = i.button {
            b.target = self
            b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseDown, .rightMouseDown])
            b.imagePosition = .imageLeading
            b.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            let v = StatusCatcher(frame: b.bounds)
            v.autoresizingMask = [.width, .height]
            b.addSubview(v)
        }
        refreshItem(DownloadManager.shared.jobs)
        feed = DownloadManager.shared.$jobs
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.refreshItem($0) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuPanel.shared.close() }
        }
        if let d = ProcessInfo.processInfo.environment["MASTERDL_PANEL_DEMO"] { runDemo(d) }
    }

    func applySettings() {
        ClipboardWatcher.shared.applySettings()
        refreshItem(DownloadManager.shared.jobs)
        if let p = panel, p.frame.width != Self.width { let s = model.asked; close(); show(s) }
    }

    private func refreshItem(_ jobs: [Job]) {
        guard let b = item?.button else { return }
        let look = StatusLook(jobs, showProgress: SettingsStore.shared.current.menuBarShowsProgress)
        guard look != shown else { return }
        shown = look
        b.image = look.image
        b.title = look.speed.isEmpty ? "" : " " + look.speed
        b.setAccessibilityLabel(look.spoken)
        b.toolTip = look.spoken
    }

    @objc private func clicked() {
        openWork?.cancel()
        // The same click may already have closed the panel as "a click outside".
        if panel == nil, Date().timeIntervalSince(closedAt) < 0.3 { return }
        if panel != nil, openedByHover { pin(); return }
        toggle()
    }

    // MARK: open and close

    func toggle() { if panel == nil { show() } else { close() } }

    func show(_ section: PanelSection? = nil) {
        if panel == nil { open() }
        if let section { model.asked = section }
        pin()
    }

    /// Opened on purpose: takes the keyboard and stays until a click outside or Esc.
    private func pin() {
        openedByHover = false
        panel?.makeKeyAndOrderFront(nil)
        panel?.makeFirstResponder(nil)
    }

    func close() {
        openWork?.cancel()
        openWork = nil
        guard let p = panel else { return }
        panel = nil
        closedAt = Date()
        menusOpen = 0
        openedByHover = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        p.tearDown()
        model.unfollow()
        item?.button?.highlight(false)
    }

    private func open() {
        let place = anchor()
        model.maxHeight = min(Self.isMedium ? 780 : 640, place.screen.visibleFrame.height - 24)
        model.follow()
        let p = FloatPanel(width: Self.width, height: model.maxHeight, level: .statusBar, root: PanelView(model: model) { [weak self] h in self?.fit(h) }) { inside in
            if !inside { MenuPanel.shared.pointerLeft() }
        }
        p.takesKeys = true
        p.onEscape = { MenuPanel.shared.close() }
        p.setAccessibilityLabel("Master Downloader")
        panel = p
        p.layoutNow()
        fit(p.frame.height)
        p.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in if self?.panel != nil { self?.item?.button?.highlight(true) } }
        watchForClose(p)
        Sounds.haptic()
    }

    /// Keeps the top edge under the menu bar while the content grows or shrinks.
    private func fit(_ height: CGFloat) {
        guard let p = panel else { return }
        let a = anchor(), w = Self.width, h = min(model.maxHeight, max(10, height.rounded(.up)))
        let area = a.screen.visibleFrame
        let x = min(max(a.x - w / 2, area.minX + 8), area.maxX - w - 8)
        let f = NSRect(x: x, y: a.top - h, width: w, height: h)
        if p.frame != f { p.setFrame(f, display: true); p.invalidateShadow() }
    }

    /// Under the menu bar item, or the top right corner when macOS hides the item (no room, behind the notch).
    private func anchor() -> (x: CGFloat, top: CGFloat, screen: NSScreen) {
        if let f = item?.button?.window?.frame, f.width > 4,
           let s = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: f.midX, y: f.midY)) }), f.maxY > s.frame.maxY - 60 {
            var hidden = false
            if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea { hidden = f.midX > l.maxX && f.midX < r.minX }
            if !hidden { return (f.midX, min(f.minY, s.visibleFrame.maxY) - 6, s) }
        }
        let s = NSScreen.underMouse ?? NSScreen.screens[0]
        return (s.visibleFrame.maxX - Self.width / 2 - 8, s.visibleFrame.maxY - 6, s)
    }

    private func watchForClose(_ p: FloatPanel) {
        let down: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: down, handler: { _ in
            MainActor.assumeIsolated { MenuPanel.shared.clickedOutside() }
        }) { monitors.append(m) }
        // Clicks in our own normal windows (menus, popovers and the menu bar item are not "outside").
        if let m = NSEvent.addLocalMonitorForEvents(matching: down, handler: { e in
            if e.window?.styleMask.contains(.titled) == true { MainActor.assumeIsolated { MenuPanel.shared.clickedOutside() } }
            return e
        }) { monitors.append(m) }
        let c = NotificationCenter.default
        func on(_ n: Notification.Name, _ object: Any?, _ run: @escaping @MainActor () -> Void) {
            observers.append(c.addObserver(forName: n, object: object, queue: .main) { _ in MainActor.assumeIsolated { run() } })
        }
        on(NSMenu.didBeginTrackingNotification, nil) { MenuPanel.shared.menusOpen += 1 }
        on(NSMenu.didEndTrackingNotification, nil) {
            let m = MenuPanel.shared
            m.menusOpen = max(0, m.menusOpen - 1)
            m.pointerLeft()
        }
        on(NSWindow.didResignKeyNotification, p) {
            // Wait to see where the keyboard went.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MenuPanel.shared.lostKeys() }
        }
    }

    /// A menu, the share sheet or a drag is using the panel.
    private var busy: Bool {
        demo || menusOpen > 0 || PanelShare.open || NSApp.modalWindow != nil || NSEvent.pressedMouseButtons & 1 == 1
    }

    private func clickedOutside() {
        guard let p = panel, !demo, menusOpen == 0, !PanelShare.open, !p.frame.contains(NSEvent.mouseLocation) else { return }
        close()
    }

    private func lostKeys() {
        guard let p = panel, !p.isKeyWindow, !busy else { return }
        // Our own window took over: close. A popover or Quick Look belongs to the panel: stay.
        if let k = NSApp.keyWindow, !k.styleMask.contains(.titled) || QuickLooker.isPreview(k) { return }
        // After a drag into another app the pointer is outside, and the next click there closes the panel.
        if NSApp.keyWindow == nil, NSWorkspace.shared.frontmostApplication != .current, p.frame.contains(NSEvent.mouseLocation) { return }
        close()
    }

    // MARK: hover

    fileprivate func pointerOnItem() {
        let s = SettingsStore.shared.current
        guard s.panelOpensOnHover, panel == nil, openWork == nil else { return }
        openAfter(max(0.02, s.panelOpenDelay)) {
            MenuPanel.shared.open()
            MenuPanel.shared.openedByHover = true
        }
    }

    fileprivate func pointerLeft() {
        if panel == nil { openWork?.cancel(); openWork = nil }
        guard openedByHover else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.openedByHover, let p = self.panel, !p.isKeyWindow else { return }
            if self.busy { self.pointerLeft(); return }
            let at = NSEvent.mouseLocation
            let onItem = self.item?.button?.window?.frame.insetBy(dx: -4, dy: -8).contains(at) ?? false
            if !onItem, !p.frame.insetBy(dx: -8, dy: -8).contains(at) { self.close() }
        }
    }

    private func openAfter(_ seconds: Double, _ run: @escaping @MainActor () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { MenuPanel.shared.openWork = nil; run() } }
        openWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    // MARK: drops on the menu bar item

    /// Holding a drag over the item opens the panel, so it can be dropped on a section too.
    fileprivate func dragOnItem(files: Bool) {
        item?.button?.highlight(true)
        guard panel == nil, openWork == nil else { return }
        openAfter(0.5) {
            MenuPanel.shared.open()
            MenuPanel.shared.openedByHover = true
            MenuPanel.shared.model.asked = files ? .shelf : .downloads
        }
    }

    fileprivate func dragLeftItem() {
        openWork?.cancel()
        openWork = nil
        if panel == nil { item?.button?.highlight(false) } else { pointerLeft() }
    }

    // MARK: self test

    /// Developer self test: MASTERDL_PANEL_DEMO = "downloads" | "clipboard" | "shelf" | "link:<url>" | "flash" holds that state.
    private func runDemo(_ spec: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            if spec.hasPrefix("link:") {
                CornerCard.shared.hold = true
                CornerCard.shared.offer(link: String(spec.dropFirst(5)), from: "Safari")
            } else if spec == "flash" {
                CornerCard.shared.hold = true
                CornerCard.shared.flash("Downloading", detail: "Big Buck Bunny, 0:10 to 0:40", symbol: "arrow.down")
            } else {
                demo = true
                show(PanelSection(rawValue: spec) ?? .downloads)
            }
        }
    }
}

/// Everything the menu bar item shows; redrawn only when this changes.
struct StatusLook: Equatable {
    var steps: Int?      // filled width of the bar in half points; nil = idle arrow
    var speed = ""
    var spoken = "Master Downloader"
    private static let bar = NSSize(width: 36, height: 10)

    init(_ jobs: [Job], showProgress: Bool) {
        let active = jobs.filter { $0.status.isActive }
        guard showProgress, !active.isEmpty else { return }
        let f = Self.fraction(active)
        steps = Int((f * Self.bar.width * 2).rounded())
        let bps = active.reduce(0) { $0 + $1.speed }
        if bps > 0 { speed = Format.speed(bps) }
        spoken = "Master Downloader, \(active.count) running, \(Int(f * 100)) percent" + (speed.isEmpty ? "" : ", \(speed)")
    }

    /// Share done of everything whose size is known.
    static func fraction(_ active: [Job]) -> Double {
        // Videos without a known size count in percent, not bytes: they would vanish next to real sizes.
        let sized = active.filter { ($0.totalBytes ?? 0) > 1000 }
        let total = sized.reduce(0.0) { $0 + Double($1.totalBytes ?? 0) }
        if total > 0 { return min(1, sized.reduce(0.0) { $0 + Double($1.downloadedBytes) } / total) }
        return active.isEmpty ? 0 : active.reduce(0) { $0 + $1.progress } / Double(active.count)
    }

    var image: NSImage? {
        guard let steps else {
            let i = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)
            i?.isTemplate = true
            return i
        }
        let i = NSImage(size: Self.bar, flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).addClip()
            NSColor.black.withAlphaComponent(0.28).setFill()
            r.fill()
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: CGFloat(steps) / 2, height: r.height).fill()
            return true
        }
        i.isTemplate = true
        return i
    }
}

/// Lies over the menu bar button for hover and drops; clicks pass on to the button.
private final class StatusCatcher: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL, .string])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { MenuPanel.shared.pointerOnItem() }
    override func mouseExited(with event: NSEvent) { MenuPanel.shared.pointerLeft() }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        MenuPanel.shared.dragOnItem(files: s.draggingPasteboard.types?.contains(.fileURL) == true)
        return .copy
    }
    override func draggingExited(_ s: NSDraggingInfo?) { MenuPanel.shared.dragLeftItem() }
    override func draggingEnded(_ s: NSDraggingInfo) { MenuPanel.shared.dragLeftItem() }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { PanelDrop.take(s.draggingPasteboard) }
}
