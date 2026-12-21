import AppKit
import MasterCore
import SwiftUI

struct BrowserPage: View {
    @ObservedObject var model: SettingsModel
    @State private var said: [SettingID: String] = [:]
    @State private var copiedKey = false

    var body: some View {
        if Where.temporary { SetNote(Where.temporaryNote, bad: true) }
        SetHelp(.helpExtension, Guides.browserExtension())
        SetHelp(.helpExtensionUse, Guides.extensionUse)
        SetHelp(.helpTakeOver, Guides.takeOver)

        SetHead("AI tools")
        SetNote("Let an AI app download links, cut clips, pick torrent files and write subtitles for you. Master Downloader must be open.")
        Rule()
        SetHelp(.helpClaudeCode, Guides.claudeCode)
        SetHelp(.helpClaudeDesktop, said: said[.helpClaudeDesktop] ?? "", Guides.claudeDesktop {
            said[.helpClaudeDesktop] = MCPConfig.add(to: MCPConfig.claudeDesktop, app: "Claude", cli: Where.cli)
        })
        SetHelp(.helpCursor, said: said[.helpCursor] ?? "", Guides.cursor {
            said[.helpCursor] = MCPConfig.add(to: MCPConfig.cursor, app: "Cursor", cli: Where.cli)
        })
        SetHelp(.helpOtherAI, Guides.otherAI)

        SetHead("Terminal")
        SetHelp(.helpTerminal, said: said[.helpTerminal] ?? "", Guides.terminal { said[.helpTerminal] = TerminalCommand.install(Where.cli) })

        SetHead("Local API")
        SetRow(.apiAddress) { Text(Guides.apiBase).font(Type.code).foregroundStyle(Ink.text).textSelection(.enabled) }
        SetRow(.apiToken, note: "In \((Paths.apiInfoFile.path as NSString).abbreviatingWithTildeInPath)") {
            HStack(spacing: 14) {
                Button("Show the file") { Where.reveal(Paths.apiInfoFile.path) }.buttonStyle(.inkText)
                Button(copiedKey ? "Copied" : "Copy") { Copying.text(APIServer.shared.token); copiedKey = true }.buttonStyle(.inkSoft)
            }
        }
        SetHelp(.helpAPI, Guides.api)
    }
}
