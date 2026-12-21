import AppKit
import MasterCore
import QuickLookThumbnailing
import SwiftUI

// Glass, glow and the pictures of files.
// Lists can hold hundreds of rows, so only bars and windows blur what is behind them; cards are plain see-through fills.
// The only thing that moves by itself is the shine on a running bar, and Core Animation does that without the app.

// MARK: glass

/// The desktop, blurred, behind a window.
private struct Blur: NSViewRepresentable {
    var corner: CGFloat = 0
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        if corner > 0 {
            let side = corner * 2 + 1
            let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: r, xRadius: corner, yRadius: corner).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: corner, left: corner, bottom: corner, right: corner)
            mask.resizingMode = .stretch
            v.maskImage = mask
        }
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Behind every window: frosted glass with soft colours of its own, so it is never grey whatever the desktop is.
struct Backdrop: View {
    /// False for sheets and popovers, which have a window of ours behind them.
    var clear = true
    var corner: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let night = scheme == .dark
        ZStack {
            if clear, !solid { Blur(corner: corner) }
            Ink.bg.opacity(clear && !solid ? (night ? 0.72 : 0.50) : 1)
            GeometryReader { g in
                let r = max(g.size.width, g.size.height) * 0.62
                ZStack {
                    spot(night ? 0xD9521F : 0xFF9D5C, .topLeading, r, night ? 0.30 : 0.42)
                    spot(night ? 0x0A7FD0 : 0x38C8FF, .topTrailing, r, night ? 0.38 : 0.50)
                    spot(night ? 0xC41D68 : 0xFF7DB4, .bottomTrailing, r, night ? 0.36 : 0.42)
                    spot(night ? 0x078F78 : 0x4FE0C4, .bottomLeading, r, night ? 0.32 : 0.42)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func spot(_ c: UInt32, _ at: UnitPoint, _ r: CGFloat, _ strength: Double) -> some View {
        RadialGradient(colors: [Color(nsColor: NSColor(hex: c, strength)), Color(nsColor: NSColor(hex: c, 0))], center: at, startRadius: 0, endRadius: r)
    }
}

/// The bright edge that makes a flat shape look like a piece of glass.
struct Rim: ViewModifier {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let hi = scheme == .dark ? 0.42 : 0.95, lo = scheme == .dark ? 0.07 : 0.35
        content.overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(hi), location: 0), .init(color: .white.opacity(lo), location: 0.38),
                                                     .init(color: .white.opacity(lo), location: 0.62), .init(color: .white.opacity(hi), location: 1)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// One download, one setting, one box: a sheet of glass of its own.
private struct Card: ViewModifier {
    var radius: CGFloat
    var glow: Color?
    var picked: Bool
    var marked: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(Ink.card)
                    .shadow(color: glow?.opacity(scheme == .dark ? 0.42 : 0.30) ?? .black.opacity(scheme == .dark ? 0.30 : 0.12), radius: glow == nil ? 5 : 11, y: 3)
                if picked { shape.fill(Tint.blue.glow.opacity(scheme == .dark ? 0.34 : 0.20)) }
            }
            .modifier(Rim(radius: radius))
            .overlay { if picked || marked { shape.strokeBorder(Tint.blue.glow, lineWidth: 2).allowsHitTesting(false) } }
    }
}

/// A bar that floats over a list: real Liquid Glass where macOS has it, frosted glass before that.
private struct GlassBar: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *) {
            content.background(shape.fill(Ink.soft)).glassEffect(.regular, in: shape)
        } else {
            content.background(shape.fill(Ink.soft)).background(.ultraThinMaterial, in: shape).modifier(Rim(radius: radius))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
    }
}

extension View {
    /// `picked` is ticked; `marked` is only where the keyboard is, or open.
    func card(_ radius: CGFloat = 16, glow: Color? = nil, picked: Bool = false, marked: Bool = false) -> some View {
        modifier(Card(radius: radius, glow: glow, picked: picked, marked: marked))
    }
    func glassBar(_ radius: CGFloat = 22) -> some View { modifier(GlassBar(radius: radius)) }
}

// MARK: buttons

/// Coloured glass. `.full` glows and is for the main thing to do; `.light` is tinted glass; round when it is only a picture.
struct GlowButton: ButtonStyle {
    enum Strength { case full, light }
    var tint: Tint?
    var strength: Strength = .light
    var round = false
    var size: CGFloat = 32

    func makeBody(configuration c: Configuration) -> some View { Face(style: self, c: c) }

    private struct Face: View {
        let style: GlowButton
        let c: Configuration
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let full = style.strength == .full, t = style.tint ?? .blue
            c.label
                .font(.system(size: style.size > 36 ? 14 : 13, weight: .semibold)).lineLimit(1)
                .foregroundStyle(full ? Color.white : style.tint?.words ?? Ink.text)
                .padding(.horizontal, style.round ? 0 : style.size * 0.42)
                .frame(width: style.round ? style.size : nil, height: style.size)
                .background {
                    if full {
                        Capsule().fill(t.fill)
                            .overlay(Capsule().fill(LinearGradient(colors: [.white.opacity(0.34), .clear], startPoint: .top, endPoint: .center)))
                            .shadow(color: t.glow.opacity(enabled ? (hover ? 0.75 : 0.5) : 0), radius: hover ? 11 : 7, y: 3)
                    } else {
                        Capsule().fill(Ink.soft)
                            .shadow(color: (style.tint?.glow ?? .black).opacity(hover ? 0.34 : 0.14), radius: hover ? 7 : 4, y: 2)
                        if let own = style.tint { Capsule().fill(own.glow.opacity(hover ? 0.30 : 0.16)) } else if hover { Capsule().fill(Ink.softer) }
                    }
                }
                .modifier(Rim(radius: style.size / 2))
                .brightness(c.isPressed ? -0.06 : 0)
                .scaleEffect(c.isPressed ? 0.96 : 1)
                .animation(.easeOut(duration: 0.14), value: hover)
                .animation(.easeOut(duration: 0.10), value: c.isPressed)
                .opacity(enabled ? 1 : 0.42)
                .contentShape(Capsule())
                .onHover { hover = $0 && enabled }
        }
    }
}

extension ButtonStyle where Self == GlowButton {
    static func glow(_ t: Tint, size: CGFloat = 32) -> GlowButton { GlowButton(tint: t, strength: .full, size: size) }
    static func glass(_ t: Tint? = nil, size: CGFloat = 32) -> GlowButton { GlowButton(tint: t, size: size) }
    static func glowRound(_ t: Tint, size: CGFloat = 32) -> GlowButton { GlowButton(tint: t, strength: .full, round: true, size: size) }
    static func glassRound(_ t: Tint? = nil, size: CGFloat = 32) -> GlowButton { GlowButton(tint: t, round: true, size: size) }
}

/// A button that is only a picture. The words are its tooltip and what VoiceOver says.
struct IconButton: View {
    var symbol: String
    var say: String
    var style: GlowButton
    var run: () -> Void
    init(_ symbol: String, _ say: String, _ style: GlowButton, run: @escaping () -> Void) { self.symbol = symbol; self.say = say; self.style = style; self.run = run }
    var body: some View {
        Button(action: run) { Image(systemName: symbol) }.buttonStyle(style).help(say).accessibilityLabel(say)
    }
}

/// Picture and words; only the picture when there is little room.
struct WordOrIcon: View {
    var symbol: String
    var title: String
    var words: Bool
    var tint: Tint?
    var run: () -> Void
    var body: some View {
        if words { Button(action: run) { Label(title, systemImage: symbol) }.buttonStyle(.glass(tint)).fixedSize() }
        else { IconButton(symbol, title, .glassRound(tint), run: run) }
    }
}

/// Tick box of a card.
struct Tick: View {
    var on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? AnyShapeStyle(Tint.blue.fill) : AnyShapeStyle(Ink.soft))
            .strokeBorder(on ? .clear : Ink.dim.opacity(0.65), lineWidth: 1.5)
            .frame(width: 21, height: 21)
            .overlay { if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white) } }
            .shadow(color: on ? Tint.blue.glow.opacity(0.5) : .clear, radius: 5, y: 2)
    }
}

// MARK: progress

/// The glowing bar. It slides to a new value; the shine runs only while `moving`.
struct GlowBar: NSViewRepresentable {
    var value: Double
    var tint: Tint
    var moving = false
    /// How far is not known: the whole bar is faintly lit.
    var unknown = false
    var dull = false
    @Environment(\.accessibilityReduceMotion) private var still

    func makeNSView(context: Context) -> Bar { Bar() }
    func updateNSView(_ v: Bar, context: Context) {
        v.show(value: unknown ? 1 : value.isFinite ? min(1, max(0, value)) : 0, tint: tint, shine: moving && !still, faint: unknown, dull: dull)
    }

    final class Bar: NSView {
        private let groove = CALayer(), glow = CALayer(), fill = CAGradientLayer(), gloss = CAGradientLayer(), shine = CAGradientLayer()
        private var value = 0.0
        private var shining = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            [groove, glow, fill].forEach { $0.anchorPoint = .zero; layer?.addSublayer($0) }
            glow.shadowOpacity = 0.85
            glow.shadowRadius = 7
            glow.shadowOffset = .zero
            fill.startPoint = CGPoint(x: 0, y: 0.5); fill.endPoint = CGPoint(x: 1, y: 0.5)
            fill.masksToBounds = true
            gloss.anchorPoint = .zero
            gloss.colors = [NSColor(white: 1, alpha: 0).cgColor, NSColor(white: 1, alpha: 0.42).cgColor]
            fill.addSublayer(gloss)
            shine.startPoint = CGPoint(x: 0, y: 0.5); shine.endPoint = CGPoint(x: 1, y: 0.5)
            shine.colors = [0, 0.7, 0].map { NSColor(white: 1, alpha: $0).cgColor }
            shine.isHidden = true
            fill.addSublayer(shine)
        }
        required init?(coder: NSCoder) { nil }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 11) }

        func show(value v: Double, tint: Tint, shine on: Bool, faint: Bool, dull: Bool) {
            let a = NSColor(hex: tint.a).cgColor, b = NSColor(hex: tint.b).cgColor
            quietly {
                fill.colors = [a, b]
                glow.backgroundColor = a
                glow.shadowColor = a
                fill.opacity = faint ? 0.45 : dull ? 0.55 : 1
                glow.isHidden = faint || dull || v <= 0.004
            }
            let slide = value > 0 && v > value && bounds.width > 0
            value = v
            slide ? place(over: 0.9) : quietly { place(over: 0) }
            shining = on
            run()
        }

        override func layout() { super.layout(); quietly { place(over: 0) }; run(again: true) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); run(again: true) }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); quietly { paintGroove() } }

        private func quietly(_ run: () -> Void) {
            CATransaction.begin(); CATransaction.setDisableActions(true); run(); CATransaction.commit()
        }

        private func paintGroove() {
            effectiveAppearance.performAsCurrentDrawingAppearance { groove.backgroundColor = NSColor(Ink.softer).cgColor }
        }

        private func place(over seconds: Double) {
            let h = bounds.height, w = value <= 0 ? 0 : max(h, bounds.width * value)
            CATransaction.begin()
            CATransaction.setAnimationDuration(seconds)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
            groove.frame = bounds
            paintGroove()
            glow.frame = CGRect(x: 0, y: 0, width: w, height: h)
            fill.frame = glow.frame
            gloss.frame = CGRect(x: 0, y: h * 0.45, width: bounds.width, height: h * 0.55)
            [groove, glow, fill].forEach { $0.cornerRadius = h / 2 }
            CATransaction.commit()
        }

        /// Core Animation repeats this on its own; nothing is redrawn by the app.
        private func run(again: Bool = false) {
            quietly { shine.isHidden = !shining }
            guard shining, window != nil, bounds.width > 0 else { shine.removeAllAnimations(); return }
            guard again || shine.animation(forKey: "run") == nil else { return }
            quietly { shine.bounds = CGRect(x: 0, y: 0, width: 110, height: bounds.height); shine.position = CGPoint(x: -60, y: bounds.midY) }
            let m = CABasicAnimation(keyPath: "position.x")
            m.fromValue = -60
            m.toValue = bounds.width + 60
            m.duration = 2.2
            m.repeatCount = .infinity
            shine.add(m, forKey: "run")
        }
    }
}

// MARK: pictures of files

/// Small pictures of downloads: the finished file itself, or the site's preview of a video that is still coming.
@MainActor
enum Thumbs {
    private static let kept: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 300; return c }()
    private static var none = Set<String>()

    static func key(_ j: Job) -> String? {
        if j.canOpen, let p = j.outputPath, [.video, .picture].contains(FileLook(j)) { return p }
        // Not when a proxy is set: the picture would go around it.
        guard j.proxy == nil, SettingsStore.shared.current.proxyURL.isEmpty, let t = j.thumbnail, t.hasPrefix("https://") else { return nil }
        return t
    }

    static func ready(_ key: String?) -> NSImage? { key.flatMap { kept.object(forKey: $0 as NSString) } }

    static func load(_ key: String) async -> NSImage? {
        if let i = ready(key) { return i }
        if none.contains(key) { return nil }
        let i = key.hasPrefix("/") ? await file(key) : await web(key)
        if let i { kept.setObject(i, forKey: key as NSString) } else if !Task.isCancelled { none.insert(key) }
        return i
    }

    private static func file(_ path: String) async -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let r = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 128, height: 128), scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage
    }

    private static func web(_ link: String) async -> NSImage? {
        guard let u = URL(string: link), let (d, _) = try? await URLSession.shared.data(from: u), d.count < 8 << 20,
              let s = CGImageSourceCreateWithData(d as CFData, nil),
              let c = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary)
        else { return nil }
        return NSImage(cgImage: c, size: .zero)
    }
}

/// The coloured square in front of a download, with its picture when there is one.
struct FileTile: View {
    var look: FileLook
    var key: String?
    var width: CGFloat = 48
    var height: CGFloat?
    @State private var image: NSImage?

    init(_ look: FileLook, key: String? = nil, size: CGFloat = 48, wide: CGFloat? = nil) {
        self.look = look; self.key = key; width = wide ?? size; height = size
        _image = State(initialValue: Thumbs.ready(key))
    }

    init(job: Job, size: CGFloat = 48) { self.init(FileLook(job), key: Thumbs.key(job), size: size) }

    var body: some View {
        let h = height ?? width, shape = RoundedRectangle(cornerRadius: h * 0.26, style: .continuous)
        ZStack {
            Rectangle().fill(look.tint.fill)
            LinearGradient(colors: [.white.opacity(0.30), .clear], startPoint: .top, endPoint: .center)
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: width, height: h) }
            if image == nil || look == .video {
                Image(systemName: look.symbol).font(.system(size: h * 0.36, weight: .semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            }
        }
        .frame(width: width, height: h)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.45), lineWidth: 1))
        .shadow(color: look.tint.glow.opacity(0.42), radius: 7, y: 3)
        .accessibilityHidden(true)
        .task(id: key) { if let key { image = await Thumbs.load(key) } else { image = nil } }
    }
}

// MARK: where a file is

enum Places {
    /// "Movies › Clips": the last two folders, without the home folder.
    static func short(_ folder: String, last n: Int = 2) -> String {
        let home = NSHomeDirectory()
        let inside = folder == home || folder.hasPrefix(home + "/")
        let parts = (inside ? String(folder.dropFirst(home.count)) : folder).split(separator: "/").map(String.init)
        return parts.isEmpty ? (inside ? "Home" : "/") : parts.suffix(n).joined(separator: " › ")
    }

    static func folder(_ j: Job) -> String { j.outputPath.map { ($0 as NSString).deletingLastPathComponent } ?? j.folder }
}

/// The folder a download is saved in. A click shows it in Finder.
struct FolderChip: View {
    let job: Job
    /// Only the folder itself, where there is little room.
    var brief = false
    var body: some View {
        let f = Places.folder(job)
        Button { AppModel.shared.reveal(job) } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder").foregroundStyle(Tint.blue.words)
                Text(Places.short(f, last: brief ? 1 : 2)).lineLimit(1).truncationMode(.head).foregroundStyle(Ink.text)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9).frame(height: 23)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.softer))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Saved in \((f as NSString).abbreviatingWithTildeInPath). Click to show it in Finder.")
        .accessibilityLabel("Saved in \(Places.short(f))").accessibilityHint("Shows it in Finder")
    }
}

// MARK: removing

extension Job {
    /// Finished: taking it off the list leaves its file alone, and it can come back. Anything else loses its unfinished part.
    var keepsFile: Bool { [.completed, .canceled].contains(status) }
}

/// The two ways to remove, spelled out.
struct RemoveChoice: View {
    let jobs: [Job]
    var done: () -> Void

    var body: some View {
        let many = jobs.count > 1, half = jobs.contains { !$0.keepsFile }
        VStack(alignment: .leading, spacing: 4) {
            choice("xmark", "Remove from list", half ? (many ? "Finished files stay. Unfinished parts are deleted" : "The unfinished part is deleted") : many ? "The files stay in their folders" : "The file stays in its folder", full: true) { AppModel.shared.removeFromList(jobs) }
            if jobs.contains(where: { $0.keepsFile || $0.kind == .torrent }) { choice("trash", many ? "Remove and move files to Trash" : "Remove and move file to Trash", many ? "You can put them back from the Trash" : "You can put it back from the Trash", full: false) { AppModel.shared.trash(jobs) } }
        }
        .padding(8).frame(width: 330).background(Ink.soft)
    }

    private func choice(_ symbol: String, _ title: String, _ note: String, full: Bool, run: @escaping () -> Void) -> some View {
        HoverRow {
            done()
            DispatchQueue.main.async { run() }      // the popover goes first: the Trash question is a window of its own
        } label: {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(full ? .white : Tint.red.words).frame(width: 32, height: 32)
                    .background(Circle().fill(full ? AnyShapeStyle(Tint.red.fill) : AnyShapeStyle(Tint.red.glow.opacity(0.18))))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Type.heading).foregroundStyle(Ink.text)
                    Text(note).font(Type.small).foregroundStyle(Ink.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }
}

private struct HoverRow<L: View>: View {
    var run: () -> Void
    @ViewBuilder var label: L
    @State private var hover = false
    var body: some View {
        Button(action: run) { label.contentShape(Rectangle()) }.buttonStyle(.plain)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Tint.red.glow.opacity(0.14) : .clear))
            .onHover { hover = $0 }
    }
}

/// The red button of a card: asks how to remove, right where it is.
struct RemoveButton: View {
    let job: Job
    @State private var asking = false
    var body: some View {
        IconButton("trash", "Remove", .glassRound(.red)) { asking = true }
            .popover(isPresented: $asking, arrowEdge: .bottom) { RemoveChoice(jobs: [job]) { asking = false } }
    }
}
