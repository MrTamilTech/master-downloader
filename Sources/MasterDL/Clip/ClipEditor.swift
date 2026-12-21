import AppKit
import AVKit
import MasterCore
import SwiftUI

/// Opens the clip editor in its own window (from the panel, the browser pill, the Add sheet…).
@MainActor
enum ClipWindow {
    private static var opened: [NSWindow: (model: ClipModel, tokens: [NSObjectProtocol])] = [:]

    static func open(url: String, startAt: Double?, title: String?, info: LinkInfo? = nil, precise: Bool? = nil) {
        let model = ClipModel(url: url, startAt: startAt, title: title, info: info)
        if let precise { model.precise = precise }
        let host = NSHostingController(rootView: ClipEditorView(model: model))
        host.sizingOptions = []
        let w = NSWindow(contentViewController: host)
        w.title = title.map { "Clip: \($0)" } ?? "Clip"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        // An empty toolbar only makes the title bar as tall as our own top line.
        w.toolbar = NSToolbar(identifier: "clip")
        w.toolbarStyle = .unified
        w.titlebarSeparatorStyle = .none
        w.isReleasedWhenClosed = false
        w.backgroundColor = NSColor(Ink.bg)
        w.minSize = NSSize(width: 900, height: 620)
        w.setContentSize(NSSize(width: 940, height: 740))
        w.center()
        model.close = { [weak w] in w?.close() }
        let center = NotificationCenter.default
        opened[w] = (model, [
            center.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak w] _ in
                MainActor.assumeIsolated { if let w { closed(w) } }
            },
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: w, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.pause() }
            },
        ])
        model.start()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Stops the player and lets go of the window, its views and the video.
    private static func closed(_ w: NSWindow) {
        guard let e = opened.removeValue(forKey: w) else { return }
        e.tokens.forEach(NotificationCenter.default.removeObserver)
        e.model.teardown()
        // After the close has finished: the button that closed it may still be on the stack.
        DispatchQueue.main.async { w.contentViewController = nil }
    }
}

struct ClipPlayerSurface: NSViewRepresentable {
    let player: AVPlayer?
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.allowsVideoFrameAnalysis = false   // no text scanning of paused frames
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player = nil }
}

struct ClipEditorView: View {
    @ObservedObject var model: ClipModel

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.leading, 84).padding(.trailing, 20).frame(height: 52)
            VStack(alignment: .leading, spacing: 10) {
                preview
                if model.canClip || (model.loading && model.error == nil) {
                    ClipTimeline(model: model).frame(height: 54).padding(.top, 8)
                    transport
                }
                if model.canClip {
                    clipList
                    if let c = model.clip, let i = model.index { editRow(c, i) }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 14)
            Rule()
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .background(Backdrop())
        .background(ClipKeys(model: model))
        .ignoresSafeArea(edges: .top)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(model.title ?? "Clip").font(Type.heading).foregroundStyle(Ink.text).lineLimit(1)
            if let s = model.info?.site { Text(AddFormats.site(s)).font(Type.body).foregroundStyle(Ink.dim).lineLimit(1) }
            Spacer(minLength: 0)
            Text("Space plays, I and O set the ends").font(Type.body).foregroundStyle(Ink.dim).fixedSize()
                .help("Space plays or pauses. I sets the start, O sets the end. Comma and period move one frame. Left and right arrows move 1 second, with Shift 5 seconds. Command-Return downloads.")
        }
    }

    // MARK: preview

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hasPicture ? Ink.onMark : hasMessage ? Ink.bg : Ink.soft)
                .strokeBorder(hasMessage ? Ink.line : .clear)
            if let e = model.error {
                message { AddTroubleView(raw: e) { model.retry() } }
            } else if let c = model.cannotClip {
                message {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(c.say).font(Type.heading).foregroundStyle(Ink.text)
                        Text(c.advice).font(Type.body).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                        Button("Open in Add downloads") { let u = model.url; model.close(); AppModel.shared.openAdd(u) }.buttonStyle(.inkPrimary).padding(.top, 4)
                    }
                }
            } else if let p = model.player {
                ClipPlayerSurface(player: p).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle()).onTapGesture { model.togglePlay() }
                    .accessibilityLabel("Video preview")
                if !model.previewReady { note("Loading the preview") }
            } else if model.loading {
                Text("Checking this link").font(Type.body).foregroundStyle(Ink.dim)
            } else {
                if let t = model.info?.thumbnail, let u = URL(string: t) {
                    AsyncImage(url: u) { $0.resizable().aspectRatio(contentMode: .fit) } placeholder: { Color.clear }
                        .clipShape(RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
                }
                note((model.previewFailed ? "The preview of this video cannot play here." : "This site has no preview.") + " Type the start and end below. The download still works.")
                    .padding(.horizontal, 115).padding(.vertical, 14)   // beside the clock
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Without a picture it is the only way to see what "Set start" and "Set end" will use.
            if model.canClip, !model.loading || model.player != nil { ClipClock(head: model.playhead).padding(14) }
        }
        .frame(minHeight: 180, maxHeight: .infinity)
    }

    private var hasMessage: Bool { model.error != nil || model.cannotClip != nil }
    private var hasPicture: Bool {
        model.error == nil && model.cannotClip == nil && (model.player != nil || (!model.loading && model.info?.thumbnail != nil))
    }

    private func message<V: View>(@ViewBuilder _ v: () -> V) -> some View { v().frame(maxWidth: 520, alignment: .leading).padding(24) }

    private func note(_ s: String) -> some View {
        Text(s).font(Type.body).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(Ink.onMark))
    }

    // MARK: transport

    private var transport: some View {
        HStack(alignment: .center, spacing: 18) {
            Text("0:00").font(Type.body).foregroundStyle(Ink.dim)
            Spacer(minLength: 0)
            Group {
                Button("Back 5 s") { model.nudge(-5) }.help("Shift and left arrow")
                Button("Previous frame") { model.nudge(-1.0 / 30) }.help("Comma")
                Button { model.togglePlay() } label: { Text(model.playing ? "Pause" : "Play").frame(width: 44) }.disabled(model.player == nil).help("Space")
                Button("Next frame") { model.nudge(1.0 / 30) }.help("Period")
                Button("Forward 5 s") { model.nudge(5) }.help("Shift and right arrow")
            }
            .buttonStyle(.inkText)
            Toggle(isOn: $model.loop) { Text("Repeat clip").font(Type.body).foregroundStyle(Ink.text) }.toggleStyle(.ink)
                .disabled(model.player == nil).opacity(model.player == nil ? 0.4 : 1)
                .help("Starts the clip again when it reaches its end").padding(.leading, 8)
            Spacer(minLength: 0)
            Text(model.duration > 0 ? Format.duration(model.duration) : "").font(Type.body).foregroundStyle(Ink.dim)
        }
        .monospacedDigit()
        .disabled(!model.canClip)
    }

    // MARK: clips

    private var clipList: some View {
        ScrollView {
            ClipFlow(spacing: 24, lineSpacing: 2) {
                ForEach(Array(model.clips.enumerated()), id: \.element.id) { i, c in
                    let on = c.id == model.selected
                    Button { model.select(c.id) } label: {
                        HStack(spacing: 8) {
                            Text(short(c.label.isEmpty ? model.name(i) : c.label)).font(Type.heading)
                            Text("\(ClipTime.text(c.start)) to \(ClipTime.text(c.end))").font(Type.body).monospacedDigit()
                        }
                        .foregroundStyle(Ink.text).padding(.vertical, 4)
                        .overlay(alignment: .bottom) { if on && model.clips.count > 1 { Rectangle().fill(Ink.text).frame(height: 2) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Go to this clip")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                Button("Add clip") { model.addClip() }.buttonStyle(.inkText)
                    .help("Adds another part, starting at the playhead. All clips download together, one file each.")
                if let ch = model.info?.chapters, !ch.isEmpty { ClipChapters(model: model, chapters: ch) }
                if model.clips.count > 1 { Button("Remove all") { model.removeAll() }.buttonStyle(.inkDanger) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: model.clips.count > 2 ? 54 : 26)
    }

    private func short(_ s: String) -> String { s.count > 26 ? s.prefix(25) + "…" : s }

    private func editRow(_ c: ClipSegment, _ i: Int) -> some View {
        HStack(spacing: 10) {
            TextField("Name of clip \(i + 1)", text: Binding(get: { model.clip?.label ?? "" }, set: { model.rename($0) }))
                .inkField().frame(minWidth: 110, maxWidth: 200).accessibilityLabel("Name of clip \(i + 1), optional")
            Text("Start").font(Type.body).foregroundStyle(Ink.dim).padding(.leading, 6)
            ClipTimeField(edge: .start, value: c.start, model: model)
            Button("Set start") { model.setStart(model.current); Sounds.haptic() }.buttonStyle(.inkText).fixedSize().help("Start at the playhead (I)")
            Text("End").font(Type.body).foregroundStyle(Ink.dim).padding(.leading, 6)
            ClipTimeField(edge: .end, value: c.end, model: model)
            Button("Set end") { model.setEnd(model.current); Sounds.haptic() }.buttonStyle(.inkText).fixedSize().help("End at the playhead (O)")
            Spacer(minLength: 0)
            Text(ClipTime.length(c.length)).font(Type.body).foregroundStyle(Ink.dim).monospacedDigit().fixedSize()
            Button("Remove") { model.removeSelected() }.buttonStyle(.inkDanger).fixedSize().accessibilityLabel("Remove clip \(i + 1)")
        }
        .id(c.id)
    }

    // MARK: footer

    private var footer: some View {
        let n = model.usable.count
        let spoken = AudioLanguage.list(model.info?.formats ?? [])
        return VStack(alignment: .leading, spacing: 10) {
            if let e = model.addError { AddTroubleView(raw: e, adding: true) }
            HStack(spacing: 12) {
                Choice(selection: $model.audioOnly, options: [(false, "Video"), (true, "Audio")])
                if model.audioOnly {
                    Choice(selection: $model.audioFormat, options: AddFormats.audio)
                } else {
                    AddChoice(selection: $model.quality, options: AddFormats.qualities(model.info?.qualities ?? [], selected: model.quality), limit: 4)
                }
                Choice(selection: $model.precise, options: [(false, "Fast cut"), (true, "Exact cut")])
                Spacer(minLength: 0)
                Button(model.adding ? "Adding" : n > 1 ? "Download \(n) clips" : "Download clip") { Task { await model.download(full: false) } }
                    .buttonStyle(.inkPrimary).fixedSize().keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canDownload || n == 0)
            }
            HStack(spacing: 18) {
                Text(model.precise ? "Exact cut starts and ends right where you set it. It takes a little longer."
                     : "Fast cut is instant, but it can start a second or two early.")
                    .font(Type.small).foregroundStyle(Ink.dim).lineLimit(1)
                Spacer(minLength: 0)
                if spoken.count > 1 {
                    Text("Sound in").font(Type.small).foregroundStyle(Ink.dim)
                    Pick(label: "Sound in", selection: $model.audioLanguage, options: AddFormats.languages(spoken))
                }
                if !model.audioOnly, model.canClip, !(model.info?.chapters.isEmpty ?? true) {
                    Toggle(isOn: $model.splitChapters) { Text("With one file per chapter").font(Type.small).foregroundStyle(Ink.text) }
                        .toggleStyle(AddCheck()).help("For the full video: also saves every chapter as its own file")
                }
                Button("Download the full video") { Task { await model.download(full: true) } }.buttonStyle(.inkText)
                    .disabled(!model.canDownload)
            }
        }
    }
}

private struct ClipClock: View {
    @ObservedObject var head: ClipPlayhead
    var body: some View {
        Text(ClipTime.text(head.time)).font(Type.heading).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(Ink.onMark))
            .allowsHitTesting(false)
            .accessibilityLabel("Playhead at \(ClipTime.text(head.time))")
    }
}

/// An exact time you can type. Return, Tab or leaving the field sets it; so does anything else you do with the clips.
struct ClipTimeField: View {
    var edge: ClipDraft.Edge
    var value: Double
    @ObservedObject var model: ClipModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("0:00.00", text: $text)
            .monospacedDigit().inkField().frame(width: 96)
            .focused($focused)
            .help("Minutes and seconds, such as 1:23.40")
            .accessibilityLabel("\(edge == .start ? "Start" : "End"), minutes and seconds")
            .onAppear { text = ClipTime.text(value) }
            .onChange(of: value) { _, _ in show() }
            .onChange(of: model.edits) { _, _ in show() }
            .onChange(of: text) { _, t in
                guard focused else { return }
                model.type(t == ClipTime.text(value) ? nil : ClipTime.parse(t), edge)
            }
            .onChange(of: focused) { _, on in if !on { commit() } }
            .onSubmit(commit)
    }

    /// The clip's real time, unless a time for this end is being typed.
    private func show() { if model.draft?.edge != edge { text = ClipTime.text(value) } }

    private func commit() {
        guard model.draft?.edge == edge else { text = ClipTime.text(value); return }
        model.commitDraft()
        if let c = model.clip { model.seek(edge == .start ? c.start : max(c.start, c.end - 2)) }
    }
}

/// Keys while the clip window is in front and no text field is being typed in.
struct ClipKeys: NSViewRepresentable {
    let model: ClipModel
    func makeNSView(context: Context) -> NSView {
        let v = KeyView()
        v.model = model
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class KeyView: NSView {
        weak var model: ClipModel?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let m = self.model, e.window === self.window,
                      e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                      !(e.window?.firstResponder is NSTextView) else { return e }
                // With "Keyboard navigation" on, Space presses the focused button instead.
                if e.keyCode == 49, NSApp.isFullKeyboardAccessEnabled, e.window?.firstResponder !== e.window { return e }
                return MainActor.assumeIsolated { Self.handle(e, m) } ? nil : e
            }
        }

        @MainActor static func handle(_ e: NSEvent, _ m: ClipModel) -> Bool {
            guard m.canClip else { return false }
            let shift = e.modifierFlags.contains(.shift)
            // Letters by what they type; by place on the keyboard for non-Latin layouts.
            let typed = e.charactersIgnoringModifiers?.lowercased() ?? ""
            let places: [UInt16: String] = [34: "i", 31: "o", 43: ",", 47: "."]
            let key = typed.allSatisfy(\.isASCII) ? typed : places[e.keyCode] ?? ""
            switch (key, e.keyCode) {
            case ("i", _): m.setStart(m.current); Sounds.haptic()
            case ("o", _): m.setEnd(m.current); Sounds.haptic()
            case (",", _): m.nudge(-1.0 / 30)
            case (".", _): m.nudge(1.0 / 30)
            case (_, 49): if !e.isARepeat { m.togglePlay() }
            case (_, 123): m.nudge(shift ? -5 : -1)
            case (_, 124): m.nudge(shift ? 5 : 1)
            default: return false
            }
            return true
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// "Pick chapters": one click on Use sets the clip; tick several to get one clip each.
struct ClipChapters: View {
    @ObservedObject var model: ClipModel
    let chapters: [Chapter]
    @State private var shown = false

    var body: some View {
        Button("Pick chapters") { shown.toggle() }
            .buttonStyle(.inkText)
            .popover(isPresented: $shown, arrowEdge: .bottom) { ClipChapterList(model: model, chapters: chapters) { shown = false } }
    }
}

struct ClipChapterList: View {
    @ObservedObject var model: ClipModel
    let chapters: [Chapter]
    var done: () -> Void

    var body: some View {
        let n = model.chapterPicks.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text("Chapters").font(Type.heading).foregroundStyle(Ink.text)
                Spacer()
                Button("Select all") { model.chapterPicks = Set(chapters.indices) }
                Button("Select none") { model.chapterPicks = [] }
            }
            .buttonStyle(.inkText)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                        HStack(spacing: 14) {
                            Toggle(isOn: Binding(get: { model.chapterPicks.contains(i) },
                                                 set: { if $0 { model.chapterPicks.insert(i) } else { model.chapterPicks.remove(i) } })) {
                                HStack {
                                    Text(c.title).foregroundStyle(Ink.text).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(Format.duration(c.start)).foregroundStyle(Ink.dim).monospacedDigit()
                                }
                                .font(Type.body)
                            }
                            .toggleStyle(AddCheck())
                            Button("Use") { model.useChapters([c]); done() }.buttonStyle(.inkText)
                                .accessibilityLabel("Set the clip to \(c.title)")
                        }
                    }
                }
            }
            .frame(width: 400, height: min(280, CGFloat(chapters.count) * 25))
            Rule()
            HStack {
                Text(n > 1 ? "Adds \(n) clips, one for each chapter" : n == 1 ? "Sets the chosen clip to this chapter" : "Tick several to get one clip each")
                    .font(Type.small).foregroundStyle(Ink.dim)
                Spacer()
                Button(n > 1 ? "Add clips" : "Use chapter") {
                    model.useChapters(model.chapterPicks.sorted().map { chapters[$0] })
                    model.chapterPicks = []
                    done()
                }
                .buttonStyle(.inkPrimary).disabled(n == 0)
            }
        }
        .frame(width: 400)
        .padding(16)
        .background(Backdrop(clear: false))
    }
}

/// Lays words out like text: left to right, then the next line.
struct ClipFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func places(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0, out: [CGPoint] = []
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > width { x = 0; y += line + lineSpacing; line = 0 }
            out.append(CGPoint(x: x, y: y))
            x += z.width + spacing
            line = max(line, z.height)
            widest = max(widest, x - spacing)
        }
        return (out, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        places(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, p) in zip(subviews, places(bounds.width, subviews).points) {
            s.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
}
