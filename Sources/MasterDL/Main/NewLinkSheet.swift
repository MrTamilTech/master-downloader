import AppKit
import MasterCore
import SwiftUI

/// Gives a stopped download a fresh link to the same file, so it carries on instead of starting over.
struct NewLinkSheet: View {
    let job: Job
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var problem = ""
    @State private var checking: Task<Void, Never>?
    @FocusState private var typing: Bool

    private var page: URL? { job.referrer.flatMap(URL.init).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil } }
    private var clean: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Use a new link").font(Type.title)
                Text(job.title).font(Type.body).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle).help(job.title)
            }
            Text("Many sites give links that stop working after a while. Open the page again, copy the new download link and paste it here."
                 + (job.downloadedBytes > 0 ? " Master Downloader checks that it is the same file and keeps the \(Format.bytes(job.downloadedBytes)) you already have." : ""))
                .font(Type.body).fixedSize(horizontal: false, vertical: true)
            if let page { Button("Open the page it came from") { NSWorkspace.shared.open(page) }.buttonStyle(.inkSoft).help(page.absoluteString) }
            TextField("https://", text: $link).inkField().focused($typing).disabled(checking != nil).accessibilityLabel("New link")
                .onSubmit(use).onChange(of: link) { problem = "" }
            if !problem.isEmpty { Text(problem).font(Type.body).foregroundStyle(Ink.bad).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack(spacing: 10) {
                if checking != nil { ProgressView().controlSize(.small); Text("Checking that it is the same file").font(Type.body).foregroundStyle(Ink.dim) }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.buttonStyle(.inkSoft).keyboardShortcut(.cancelAction)
                Button("Carry on", action: use).buttonStyle(.glow(.blue, size: 36)).keyboardShortcut(.defaultAction).disabled(clean.isEmpty || checking != nil)
            }
        }
        .foregroundStyle(Ink.text)
        .padding(24).frame(width: 520)
        .background(Backdrop(clear: false))
        .onAppear {
            typing = true
            // Most people come here with the new link already copied.
            let s = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if s != job.url, !s.contains(where: \.isWhitespace), s.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil { link = s }
        }
    }

    private func use() {
        guard checking == nil, !clean.isEmpty else { return }
        problem = ""
        let id = job.id, url = clean
        checking = Task {
            do {
                try await DownloadManager.shared.refreshLink(id, to: url)
                AppModel.shared.showToast(job.downloadedBytes > 0 ? "Same file. The download carries on" : "The download starts with the new link")
                dismiss()
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            checking = nil
        }
    }
}
