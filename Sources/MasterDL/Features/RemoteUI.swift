import AppKit
import CoreImage.CIFilterBuiltins
import MasterCore
import SwiftUI

/// Phone and editors page, first half: the phone remote.
struct RemoteSettingsSection: View {
    @ObservedObject var model: SettingsModel
    @State private var hosts = RemoteServer.lanHosts()
    @State private var status = RemoteServer.shared.status
    @State private var copied = ""
    @State private var confirmReset = false
    /// Counts changes to the server; each one is followed for a few seconds, then nothing runs.
    @State private var changes = 0

    private var token: String { model.s.remoteToken }

    var body: some View {
        if Where.temporary { SetNote(Where.temporaryNote, bad: true) }
        SetSwitch(.phone, Binding(get: { model.s.remoteEnabled }, set: turn),
                  note: model.s.remoteEnabled ? "\(SettingID.phone.info.note.prefix { $0 != "." }). \(status)" : nil)
            .onAppear { RemoteServer.shared.start() }
            .task(id: changes) {
                for _ in 0..<8 {
                    refresh()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if Task.isCancelled { return }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
            .onReceive(DownloadManager.shared.$networks.removeDuplicates()) { _ in refresh() }

        phoneLink.modifier(Dimmed(off: !model.s.remoteEnabled))
        SetRow(.phonePort) { NumberBox("Phone remote port", Binding(get: { model.s.remotePort }, set: { model.s.remotePort = $0; apply() }), in: 1024...65535) }
            .modifier(Dimmed(off: !model.s.remoteEnabled))
        SetRow(.phoneReset) { Button("Sign out") { confirmReset = true }.buttonStyle(.inkSoft) }
            .modifier(Dimmed(off: !model.s.remoteEnabled))
            .confirmationDialog("Sign out every phone?", isPresented: $confirmReset) {
                Button("Sign out", role: .destructive) { model.s.remoteToken = RemoteServer.generateToken(); copied = ""; apply() }
            } message: { Text("Each phone needs the new QR code after this.") }
        SetHelp(.helpPhone, Guides.phone)
        SetNote("Anyone on the same network who gets the link can control your downloads. Do not use this on public Wi-Fi in cafés, airports or hotels.")
    }

    @ViewBuilder private var phoneLink: some View {
        if !model.s.remoteEnabled {
            SetRow(.phoneLink, note: "The QR code appears here when the switch above is on") { EmptyView() }
        } else if hosts.isEmpty {
            SetRow(.phoneLink, note: "This Mac has no Wi-Fi or Ethernet address. Connect it to your network first") { EmptyView() }
        } else {
            HStack(alignment: .top, spacing: 20) {
                if let qr = Self.qrImage(RemoteServer.url(host: hosts[0], port: model.s.remotePort, token: token)) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132).padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.line))
                        .accessibilityLabel("QR code with the link for your phone")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(SettingID.phoneLink.info.title).font(Type.heading).foregroundStyle(Ink.text)
                    Text("Point the phone's camera at the code, or send yourself a link. The link holds the access key.").font(Type.small).foregroundStyle(Ink.dim)
                        .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                    ForEach(hosts, id: \.self) { h in
                        HStack(spacing: 14) {
                            Text("http://\(h):\(String(model.s.remotePort))").font(Type.code).foregroundStyle(Ink.text).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button(copied == h ? "Copied" : "Copy link") { Copying.text(RemoteServer.url(host: h, port: model.s.remotePort, token: token)); copied = h }
                                .buttonStyle(.inkText).accessibilityLabel("Copy the link for \(h)")
                        }
                    }
                }
            }
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rule() }
            .anchor(.phoneLink)
        }
    }

    private func turn(_ on: Bool) {
        if on && model.s.remoteToken.isEmpty {
            let stored = SettingsStore.shared.current.remoteToken
            model.s.remoteToken = stored.isEmpty ? RemoteServer.generateToken() : stored
        }
        model.s.remoteEnabled = on
        apply()
    }

    private func apply() {
        RemoteServer.shared.start()
        RemoteServer.shared.apply()
        changes += 1
    }

    private func refresh() {
        let h = RemoteServer.lanHosts()
        if h != hosts { hosts = h }
        let s = RemoteServer.shared.status
        if s != status { status = s }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: out.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
