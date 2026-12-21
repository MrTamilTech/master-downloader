import AppKit
import MasterCore
import SwiftUI

// The parts every screen is built from. Look: flat paper, dark ink, one highlighter.
// Nothing here animates on its own; views redraw only when their values change.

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
            .clipShape(RoundedRectangle(cornerRadius: 5))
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
                ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i + count - v.count) * (w + gap), y: size.height - h, width: w, height: h), cornerRadius: 1), with: .color(Ink.text))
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

/// `.primary` ink fill, `.soft` grey fill, `.text` bold words only, `.danger` red words only.
struct InkButton: ButtonStyle {
    enum Kind { case primary, soft, text, danger }
    var kind: Kind = .soft
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        let words = kind == .text || kind == .danger
        c.label
            .font(Type.heading).lineLimit(1)
            .foregroundStyle(kind == .primary ? Ink.bg : kind == .danger ? Ink.bad : Ink.text)
            .padding(.horizontal, words ? 0 : 14).padding(.vertical, words ? 4 : 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(kind == .primary ? Ink.text : kind == .soft ? (c.isPressed ? Ink.softer : Ink.soft) : .clear))
            .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == InkButton {
    static var inkPrimary: InkButton { InkButton(kind: .primary) }
    static var inkSoft: InkButton { InkButton(kind: .soft) }
    static var inkText: InkButton { InkButton(kind: .text) }
    static var inkDanger: InkButton { InkButton(kind: .danger) }
}

/// Square switch; the knob carries the marker colour when on.
struct InkSwitch: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        HStack(spacing: 10) {
            c.label
            Button { c.isOn.toggle() } label: {
                RoundedRectangle(cornerRadius: 5).fill(c.isOn ? Ink.text : Ink.softer)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: c.isOn ? .trailing : .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(c.isOn ? Theme.mark : Color.white).frame(width: 14, height: 14).padding(3)
                    }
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
                        .background(RoundedRectangle(cornerRadius: 5).fill(on ? Ink.bg : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Ink.soft))
        .fixedSize()
    }
}

/// Flat grey text field background.
struct InkField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(Type.body).foregroundStyle(Ink.text)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(Ink.soft))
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

/// One setting: name, one line of plain explanation, control on the right, hairline below.
struct SettingRow<Control: View>: View {
    var title: String
    var note: String = ""
    @ViewBuilder var control: Control
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Type.heading).foregroundStyle(Ink.text)
                    if !note.isEmpty { Text(note).font(Type.small).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
                control
            }
            .padding(.vertical, 12)
            Rule()
        }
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
        .background(RoundedRectangle(cornerRadius: 6).fill(Ink.soft))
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
                    Text(open ? "Hide steps" : "Show steps").font(Type.body).foregroundStyle(Ink.dim)
                }
                .padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").font(Type.heading).foregroundStyle(Ink.onMark).frame(width: 20, height: 20)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.mark))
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
            Rule()
        }
    }
}
