import AppKit
import MasterCore
import SwiftUI

/// The whole video as a strip of paper; every clip is a marker stroke on it.
/// Drag either end of a stroke. Click or drag anywhere else to move the playhead.
struct ClipTimeline: View {
    @ObservedObject var model: ClipModel
    @State private var hand = ClipHand()

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let d = model.duration
            let x = { (t: Double) in d > 0 ? CGFloat(t / d) * w : 0 }
            let colors = Theme.marks(model.clips.count)
            ZStack(alignment: .topLeading) {
                Ink.soft
                if d > 0 {
                    frames(width: w, height: h)
                    chapterTicks(x, height: h)
                    ForEach(Array(model.clips.enumerated()), id: \.element.id) { i, c in
                        stroke(i, c, color: colors[i], width: max(4, x(c.end) - x(c.start)), height: h)
                            .offset(x: x(c.start)).zIndex(c.id == model.selected ? 1 : 0)
                    }
                    ClipPlayheadLine(head: model.playhead, x: x, height: h).zIndex(2)
                } else {
                    Text(model.loading ? "" : "The length of this video is not known. Type the start and end below.")
                        .font(Type.body).foregroundStyle(Ink.dim).frame(width: w, height: h)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .modifier(Rim(radius: 12))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { hand.move(from: $0.startLocation.x, to: $0.location.x, width: w, model: model) }
                .onEnded { _ in hand.letGo() })
            .onContinuousHover { p in
                if case .active(let at) = p, d > 0, ClipHand.find(at.x, width: w, model: model) != .head { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue("\(ClipTime.text(model.current)) of \(ClipTime.text(model.duration)), \(model.clips.count) clips")
        .accessibilityAdjustableAction { model.nudge($0 == .increment ? 5 : -5) }
    }

    /// Faint grey frames of the video: only there to find a scene.
    private func frames(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(model.thumbs.enumerated()), id: \.offset) { _, img in
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: width / CGFloat(max(1, model.thumbs.count)), height: height).clipped()
            }
        }
        .opacity(0.3)
    }

    private func chapterTicks(_ x: @escaping (Double) -> CGFloat, height: CGFloat) -> some View {
        ForEach(Array((model.info?.chapters ?? []).dropFirst().enumerated()), id: \.offset) { _, c in
            Rectangle().fill(Ink.dim).frame(width: 1, height: 7).offset(x: x(c.start), y: height - 7)
        }
    }

    private func stroke(_ i: Int, _ c: ClipSegment, color: Color, width: CGFloat, height: CGFloat) -> some View {
        Rectangle().fill(color).frame(width: width, height: height)
            .overlay(alignment: .leading) {
                if width > 74 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.label.isEmpty ? model.name(i) : c.label).font(Type.heading)
                        Text(ClipTime.length(c.length)).font(Type.body).monospacedDigit()
                    }
                    .lineLimit(1).foregroundStyle(Ink.onMark).padding(.horizontal, 13)
                }
            }
            .overlay {
                if c.id == model.selected, width > 16 {
                    HStack { grip; Spacer(minLength: 0); grip }.padding(.horizontal, 4)
                }
            }
    }

    private var grip: some View { RoundedRectangle(cornerRadius: 1).fill(Ink.onMark.opacity(0.6)).frame(width: 3, height: 20) }
}

private struct ClipPlayheadLine: View {
    @ObservedObject var head: ClipPlayhead
    var x: (Double) -> CGFloat
    var height: CGFloat
    var body: some View {
        // Paper-coloured edges keep the line visible on ink, paper and marker.
        Rectangle().fill(Ink.text).frame(width: 2, height: height)
            .padding(.horizontal, 1).background(Ink.bg)
            .offset(x: x(head.time) - 2)
    }
}

/// What the pointer holds while it drags on the timeline.
@MainActor
final class ClipHand {
    enum Grab: Equatable { case start(UUID), end(UUID), head }
    private(set) var grab: Grab?

    func move(from: CGFloat, to: CGFloat, width: CGFloat, model: ClipModel) {
        let d = model.duration
        guard d > 0, width > 0 else { return }
        if grab == nil {
            let g = Self.find(from, width: width, model: model)
            grab = g
            switch g {
            case .start(let id), .end(let id): model.select(id, jump: false)
            case .head: if let c = Self.clip(under: from, width: width, model: model) { model.select(c.id, jump: false) }
            }
            // A click on an end only selects it; it moves once the pointer does.
            if g != .head { return }
        }
        let t = max(0, min(d, Double(to / width) * d))
        switch grab {
        case .start: model.drag(start: t)
        case .end: model.drag(end: t)
        default: model.seek(t)
        }
    }

    func letGo() {
        if let g = grab, g != .head { Sounds.haptic() }
        grab = nil
    }

    /// The nearest clip end within reach; the chosen clip wins when two are equally close.
    static func find(_ px: CGFloat, width: CGFloat, model: ClipModel) -> Grab {
        guard model.duration > 0 else { return .head }
        let reach: CGFloat = 14, scale = width / CGFloat(model.duration)
        var best = Grab.head, distance = CGFloat.infinity
        for c in model.clips {
            let a = CGFloat(c.start) * scale, b = max(a + 4, CGFloat(c.end) * scale)
            let bonus: CGFloat = c.id == model.selected ? 2 : 0
            // Short strokes keep a middle to click on.
            let inside = min(reach, (b - a) / 3)
            let left = abs(px - a), right = abs(px - b)
            if left <= (px > a ? inside : reach), left - bonus < distance { best = .start(c.id); distance = left - bonus }
            if right <= (px < b ? inside : reach), right - bonus < distance { best = .end(c.id); distance = right - bonus }
        }
        return best
    }

    private static func clip(under px: CGFloat, width: CGFloat, model: ClipModel) -> ClipSegment? {
        let t = Double(px / width) * model.duration
        let hits = model.clips.filter { $0.start <= t && t <= $0.end }
        return hits.first { $0.id == model.selected } ?? hits.first
    }
}
