import AppKit
import MasterCore
import SwiftUI

// The parts every screen is built from. Look: frosted glass, one colour per kind of file, a glow on what matters.
// The glass itself, the coloured buttons and the running bar are in Glass.swift.

/// Text sizes. Use these, not raw sizes.
enum Type {
    static let title = Font.system(size: 22, weight: .semibold)
    static let name = Font.system(size: 15, weight: .semibold)        // a running download
    static let nameDone = Font.system(size: 15, weight: .medium)
    static let heading = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let code = Font.system(size: 12, design: .monospaced)
}

// MARK: marker row

/// A file name with the marker running over it: the stroke is the progress.
struct MarkerRow: View {
    var name: String
    var trailing: String = ""
    /// Each network's share of the whole file (0…1); together they are the progress.
    var strokes: [(color: Color, part: Double)]
    var compact = false

    private var progress: Double { min(1, max(0, strokes.reduce(0) { $0 + ($1.part.isFinite ? $1.part : 0) })) }

    var body: some View {
        line(Ink.text)
            .background(Ink.soft)
            .overlay {
                GeometryReader { g in
                    let w = g.size.width * progress
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(Array(strokes.enumerated()), id: \.offset) { _, s in
                                Rectangle().fill(s.color).frame(width: g.size.width * max(0, min(1, s.part.isFinite ? s.part : 0)))
                            }
                        }
                        line(Ink.onMark).frame(width: g.size.width)
                    }
                    .frame(width: w, alignment: .leading)
                    .clipped()
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .modifier(Rim(radius: 9))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name), \(Int(progress * 100)) percent, \(trailing)")
    }

    private func line(_ c: Color) -> some View {
        HStack(spacing: 14) {
            Text(name).font(compact ? Type.heading : Type.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if !trailing.isEmpty { Text(trailing).font(Type.body).monospacedDigit().lineLimit(1).fixedSize() }
        }
        .foregroundStyle(c)
        .padding(.horizontal, compact ? 8 : 12)
        .frame(height: compact ? 32 : 38)
    }
}

/// Speed over time as plain bars (newest on the right).
struct MiniBars: View {
    var values: [Double]
    var count = 24
    var body: some View {
        Canvas { ctx, size in
            let v = Self.squash(values, to: count)
            guard let top = v.max(), top > 0 else { return }
            let gap: CGFloat = 2, w = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            for (i, x) in v.enumerated() {
                let h = max(1, size.height * CGFloat(x / top))
                ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i + count - v.count) * (w + gap), y: size.height - h, width: w, height: h), cornerRadius: 1), with: .linearGradient(Gradient(colors: [Tint.sky.glow, Color(nsColor: NSColor(hex: Tint.sky.b))]), startPoint: CGPoint(x: 0, y: size.height), endPoint: .zero))
            }
        }
        .accessibilityHidden(true)
    }

    static func squash(_ values: [Double], to n: Int) -> [Double] {
        let v = values.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        guard v.count > n, n > 0 else { return v }
        return (0..<n).map { i in
            let a = i * v.count / n, b = max(a + 1, (i + 1) * v.count / n)
            return v[a..<b].reduce(0, +) / Double(b - a)
        }
    }
}

// MARK: controls

/// `.primary` glowing blue, `.soft` clear glass, `.text` blue words only, `.danger` red words only.
struct InkButton: ButtonStyle {
    enum Kind { case primary, soft, text, danger }
    var kind: Kind = .soft
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        switch kind {
        case .primary: GlowButton(tint: .blue, strength: .full).makeBody(configuration: c)
        case .soft: GlowButton().makeBody(configuration: c)
        case .text, .danger:
            c.label
                .font(Type.heading).lineLimit(1)
                .foregroundStyle(kind == .danger ? Ink.bad : Tint.blue.words)
                .padding(.vertical, 4)
                .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4)
                .contentShape(Rectangle())
        }
    }
}

extension ButtonStyle where Self == InkButton {
    static var inkPrimary: InkButton { InkButton(kind: .primary) }
    static var inkSoft: InkButton { InkButton(kind: .soft) }
    static var inkText: InkButton { InkButton(kind: .text) }
    static var inkDanger: InkButton { InkButton(kind: .danger) }
}

/// The switch: green and lit when on.
struct InkSwitch: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        HStack(spacing: 10) {
            c.label
            Button { c.isOn.toggle() } label: {
                Capsule().fill(c.isOn ? AnyShapeStyle(Tint.green.fill) : AnyShapeStyle(Ink.dim.opacity(0.42)))
                    .frame(width: 38, height: 22)
                    .overlay(alignment: c.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18).padding(2).shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    }
                    .shadow(color: c.isOn ? Tint.green.glow.opacity(0.5) : .clear, radius: 5, y: 1)
                    .animation(.easeOut(duration: 0.15), value: c.isOn)
            }
            .buttonStyle(.plain)
        }
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

extension ToggleStyle where Self == InkSwitch { static var ink: InkSwitch { InkSwitch() } }

/// A row of words, one chosen (Video / Audio, 720p / 1080p…).
struct Choice<T: Hashable>: View {
    @Binding var selection: T
    var options: [(value: T, title: String)]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let on = o.value == selection
                Button { selection = o.value } label: {
                    Text(o.title).font(on ? Type.heading : Type.body).foregroundStyle(on ? Ink.text : Ink.dim)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background { if on { Capsule().fill(Ink.raise).shadow(color: .black.opacity(0.14), radius: 3, y: 1) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Ink.softer))
        .fixedSize()
    }
}

/// Glass behind a text field.
struct InkField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(Type.body).foregroundStyle(Ink.text)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Ink.soft))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Ink.line))
    }
}

extension View { func inkField() -> some View { modifier(InkField()) } }

struct Rule: View { var body: some View { Rectangle().fill(Ink.line).frame(height: 1) } }

/// Group title: "Today" left, "3 files, 156 MB" right.
struct GroupTitle: View {
    var title: String
    var note = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Type.heading).foregroundStyle(Ink.text)
            Spacer()
            Text(note).font(Type.body).foregroundStyle(Ink.dim).monospacedDigit()
        }
    }
}

// MARK: settings parts

/// One setting on its own card: name, one line of plain explanation, control on the right.
struct SettingRow<Control: View>: View {
    var title: String
    var note: String = ""
    @ViewBuilder var control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Type.heading).foregroundStyle(Ink.text)
                if !note.isEmpty { Text(note).font(Type.small).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .card(14)
        .padding(.bottom, 8)
    }
}

// MARK: how-to help

enum Copying {
    /// Puts text on the clipboard without our own watcher treating it as a copied link.
    @MainActor static func text(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        ClipboardWatcher.shared.ignoreNextChange()
    }
}

/// A command or address to copy; the button says "Copied" for a moment.
struct CopyBox: View {
    var text: String
    @State private var copied = false
    var body: some View {
        HStack(alignment: text.contains("\n") ? .top : .center, spacing: 12) {
            Text(text).font(Type.code).foregroundStyle(Ink.text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Copied" : "Copy") {
                Copying.text(text)
                copied = true
                Task { try? await Task.sleep(nanoseconds: 1_600_000_000); copied = false }
            }
            .buttonStyle(.inkText)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.softer))
    }
}

/// One numbered step, with an optional thing to copy and an optional button that does the step.
struct Step {
    var say: String
    var copy: String?
    var button: (title: String, run: @MainActor () -> Void)?
    init(_ say: String, copy: String? = nil, button: (title: String, run: @MainActor () -> Void)? = nil) { self.say = say; self.copy = copy; self.button = button }
}

/// Step-by-step setup help, right where the feature is.
struct HowTo: View {
    var title: String
    var steps: [Step]
    @State var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack {
                    Text(title).font(Type.heading).foregroundStyle(Ink.text)
                    Spacer()
                    Text(open ? "Hide steps" : "Show steps").font(Type.heading).foregroundStyle(Tint.blue.words)
                }
                .padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").font(Type.heading).foregroundStyle(.white).frame(width: 22, height: 22)
                                .background(Circle().fill(Tint.blue.fill))
                            VStack(alignment: .leading, spacing: 7) {
                                Text(s.say).font(Type.body).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                                if let c = s.copy { CopyBox(text: c) }
                                if let b = s.button { Button(b.title) { b.run() }.buttonStyle(.inkSoft) }
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .padding(.horizontal, 14)
        .card(14)
        .padding(.bottom, 8)
    }
}
