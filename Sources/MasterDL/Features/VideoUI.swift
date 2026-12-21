import AppKit
import MasterCore
import SwiftUI

/// Downloads the Whisper base model, only when the person clicks.
@MainActor
final class WhisperModelDownload: ObservableObject {
    static let shared = WhisperModelDownload()
    @Published var progress: Double?
    @Published var error: String?

    var running: Bool { progress != nil }

    func start(then: (() -> Void)? = nil) {
        guard !running else { return }
        progress = 0
        error = nil
        Task {
            do {
                _ = try await Whisper.downloadBaseModel { f in Task { @MainActor in WhisperModelDownload.shared.progress = f } }
                progress = nil
                objectWillChange.send()
                then?()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                progress = nil
            }
        }
    }
}

/// Video page, middle part: subtitles, chapters, sponsor parts and speech to text.
struct VideoSettingsSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var download = WhisperModelDownload.shared

    private static let languages: [(value: String, title: String)] = [
        ("", "Off"), ("ta", "Tamil"), ("en", "English"), ("hi", "Hindi"), ("te", "Telugu"), ("ml", "Malayalam"), ("kn", "Kannada"),
        ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("pt", "Portuguese"), ("ja", "Japanese"), ("ko", "Korean"),
        ("zh-Hans", "Chinese (Simplified)"), ("ar", "Arabic"), ("ru", "Russian"),
    ]

    var body: some View {
        let speech = Whisper.findModel()
        SetHead("Subtitles and chapters")
        SetSwitch(.embedSubs, $model.s.embedSubtitles)
        SetRow(.subLanguages) { WordField(label: SettingID.subLanguages.info.title, text: $model.s.subtitleLanguages, prompt: "en.*,ta", code: true).frame(width: 180) }
            .modifier(Dimmed(off: !model.s.embedSubtitles))
        SetRow(.translateSubs) {
            Pick(label: SettingID.translateSubs.info.title, selection: $model.s.translateSubtitlesTo, options: Self.languages, other: { $0 })
        }
        SetSwitch(.splitChapters, $model.s.splitByChapters)
        SetSwitch(.sponsorBlock, $model.s.sponsorBlock)
        SetHelp(.helpSponsor, Guides.sponsor)

        SetHead("Speech to subtitles")
        SetSwitch(.autoTranscribe, $model.s.autoTranscribe, note: speech == nil ? "Needs a speech model first. See the steps below" : nil)
            .modifier(Dimmed(off: speech == nil))
        SetRow(.whisperTool) {
            Text(Whisper.cli.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not installed").font(Type.body).foregroundStyle(Whisper.cli == nil ? Ink.bad : Ink.dim)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        SetRow(.whisperModel, note: speech.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None found on this Mac") {
            HStack(spacing: 14) {
                if speech == nil && !download.running { Button("Download, 142 MB") { download.start() }.buttonStyle(.inkSoft) }
                if !model.s.whisperModel.isEmpty { Button("Find it for me") { model.s.whisperModel = "" }.buttonStyle(.inkText) }
                Button("Choose a file") { choose() }.buttonStyle(speech == nil ? .inkText : .inkSoft)
            }
        }
        if let p = download.progress {
            MarkerRow(name: "Speech model", trailing: "\(Int(p * 100))%", strokes: [(Theme.mark, p)], compact: true).padding(.vertical, 10)
        }
        if let e = download.error { SetNote("The model could not be downloaded: \(e) Try again.", bad: true) }
        SetHelp(.helpWhisper, Guides.whisper { download.start() })
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.message = "Choose a Whisper model, a file named ggml-….bin"
        if p.runModal() == .OK, let u = p.url { model.s.whisperModel = u.path }
    }
}

/// Extra context-menu items for video/audio jobs (transcribe, split by chapter…).
struct VideoJobActions: View {
    let job: Job

    private var hasFile: Bool { job.outputPath.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    private var isVideoJob: Bool { job.kind == .video || job.kind == .audio }

    var body: some View {
        if isVideoJob {
            if job.video?.isLive == true && job.status.isActive {
                Button("Stop and save the recording") { _ = DownloadManager.shared.stopRecording(job.id) }
            }
            if job.status == .completed && hasFile {
                Divider()
                if job.transcribeStatus == "running" {
                    Button("Transcribing…") {}.disabled(true)
                } else {
                    Menu("Transcribe to subtitles (SRT)") {
                        Button("Detect language") { VideoJobRunner.transcribe(job.id, language: nil) }
                        Button("English") { VideoJobRunner.transcribe(job.id, language: "en") }
                        Button("Tamil") { VideoJobRunner.transcribe(job.id, language: "ta") }
                    }
                }
                if let t = job.transcriptPath, FileManager.default.fileExists(atPath: t) {
                    Button("Show subtitles in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: t)]) }
                }
                if job.kind == .video && job.video?.isClip != true && job.outputPaths == nil {
                    Button("Split by chapters") { VideoJobRunner.split(job.id) }
                }
                if let files = job.outputPaths, files.count > 1 {
                    Button("Show all \(files.count) files in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
                    }
                }
            }
        }
    }
}

/// What the menu items do, with plain-language feedback.
@MainActor
enum VideoJobRunner {
    static func transcribe(_ id: String, language: String?) {
        guard Whisper.cli != nil else {
            let a = NSAlert()
            a.messageText = "The speech tool is not installed"
            a.informativeText = "Transcribing needs whisper-cli. Copy this command, paste it in Terminal and press Return. Then try again.\n\nbrew install whisper-cpp"
            a.addButton(withTitle: "Copy command")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn {
                Copying.text("brew install whisper-cpp")
                AppModel.shared.showToast("Copied. Paste it in Terminal.")
            }
            return
        }
        guard Whisper.findModel() != nil else {
            let a = NSAlert()
            a.messageText = "A Whisper model is needed"
            a.informativeText = "Transcription runs on this Mac with a small speech model (base, about 142 MB). Download it now?"
            a.addButton(withTitle: "Download model (base, ~142 MB)")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn {
                AppModel.shared.showToast("Downloading the Whisper model…")
                WhisperModelDownload.shared.start { transcribe(id, language: language) }
            }
            return
        }
        AppModel.shared.showToast("Transcribing…")
        Task {
            do {
                let srt = try await DownloadManager.shared.transcribeNow(id, language: language)
                AppModel.shared.showToast("Subtitles saved: \((srt as NSString).lastPathComponent)")
            } catch {
                alert("Couldn't transcribe", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    static func split(_ id: String) {
        AppModel.shared.showToast("Splitting by chapters…")
        Task {
            do {
                let files = try await DownloadManager.shared.splitByChapters(id)
                AppModel.shared.showToast("\(files.count) chapter files saved")
            } catch {
                alert("Couldn't split", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
