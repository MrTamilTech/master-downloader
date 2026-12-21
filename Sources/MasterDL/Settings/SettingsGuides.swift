import AppKit
import MasterCore
import SwiftUI

// Step-by-step help shown right where a feature is set up. Every path is the real one on this Mac.

@MainActor
enum Guides {
    private static func link(_ title: String, _ url: String) -> (title: String, run: @MainActor () -> Void) { (title, { Where.open(url) }) }
    private static func show(_ title: String, _ path: String) -> (title: String, run: @MainActor () -> Void) { (title, { Where.reveal(path) }) }
    private static let homebrew = Step("Install Homebrew if you do not have it. It is a free installer for small tools. The page shows one line to paste into Terminal.", button: link("Open brew.sh", "https://brew.sh"))

    // MARK: networks

    static let caps = [
        Step("Share your phone's internet with this Mac, over USB or its hotspot. It then appears at the top of this page."),
        Step("Under Limits for each network, type the most it may use in a month, in GB. A little below your real plan is safer, because other apps use data too."),
        Step("Set the day your plan renews, so the count starts again on the right day."),
        Step("At the cap the network is left out of downloads, as if it were switched off. Downloads carry on over your other networks. Only what Master Downloader downloads is counted."),
    ]

    static let proxy = [
        Step("A web (HTTP) proxy. Write its address and port.", copy: "http://proxy.example.com:8080"),
        Step("A SOCKS5 proxy, which many VPN apps offer on this Mac.", copy: "socks5://127.0.0.1:1080"),
        Step("With a user name and password. Write @ inside a password as %40 and : as %3A.", copy: "socks5://name:password@proxy.example.com:1080"),
        Step("Paste yours in the field above and press Test. It opens a small Apple page through the proxy and shows how long that took."),
        Step("Files, videos, link checks and torrents all use it. A file through a proxy goes over one path, so your networks are not combined. A proxy set on one download wins over this one."),
    ]

    // MARK: video

    static let videoNames = [
        Step("The title. The number keeps long titles short enough for a file name.", copy: "%(title).180B"),
        Step("The channel, the upload date (year, month, day) and the video's own code.", copy: "%(uploader)s %(upload_date)s [%(id)s]"),
        Step("The height of the picture, such as 1080.", copy: "%(height)sp"),
        Step("Always end with the file type.", copy: ".%(ext)s"),
        Step("A ready example: channel, date and title. Clips get their start and end time added by themselves.", copy: "%(uploader)s - %(upload_date)s - %(title).150B.%(ext)s"),
    ]

    static let sponsor = [
        Step("SponsorBlock is a free public list. Viewers of YouTube mark where the paid parts of a video begin and end."),
        Step("With this on, three kinds of parts are cut out of the file: sponsors, the channel's own adverts, and requests to like and subscribe."),
        Step("If nobody has marked a video yet, it is saved whole. Other sites are not affected."),
    ]

    static func cookies(_ browser: String) -> [Step] {
        [
            Step("Sign in to the site in your normal browser, and check that the video plays there."),
            Step("Choose that browser in Use my sign-in from, above. Its sign-in is read only while a video is being fetched, and goes only to that video's site."),
            Step("Chrome, Brave, Edge, Vivaldi and Opera: macOS asks for your Mac password to open the browser's Safe Storage key. Choose Always Allow, or it asks every time."),
            Step("Safari: macOS blocks other apps from its sign-ins. Open Full Disk Access, switch on Master Downloader (add it with + if it is missing), then quit and open the app again.",
                 button: link("Open Full Disk Access", "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")),
            Step("Firefox needs no permission."),
            Step("Add the link again. If the site still asks you to sign in, open the video once more in that browser and try again. Use a site's rules sensibly: many downloads in a row can get an account paused."),
        ]
    }

    static func ytdlp(update: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Video sites change often, and yt-dlp follows them. Update it first. This is the fix most of the time.", button: ("Update yt-dlp now", update)),
            Step("The update is the app's own copy. It is used before any other copy on this Mac, so Homebrew does not matter here.", button: show("Show the copy", Paths.bin.path)),
            Step("If ffmpeg or the JavaScript helper says Not installed, you are running a build without them. Install both with Homebrew, then open the app again.", copy: "brew install ffmpeg deno"),
            Step("If only one site fails, the video may need you to sign in. See Download videos that need you to sign in, on this page."),
        ]
    }

    static func whisper(download: @escaping @MainActor () -> Void) -> [Step] {
        [
            homebrew,
            Step("Install whisper-cpp. Paste this in Terminal.", copy: "brew install whisper-cpp"),
            Step("Download the speech model, about 142 MB. It knows about 100 languages.", button: ("Download the model", download)),
            Step("In the downloads list, right-click a finished video and choose Transcribe to subtitles (SRT), then the language. An .srt file with the same name appears next to it."),
            Step("For better results with Tamil and other languages, get a bigger model such as ggml-large-v3-turbo.bin (1.6 GB) and choose it above.",
                 button: link("Open the model list", "https://huggingface.co/ggerganov/whisper.cpp/tree/main")),
        ]
    }

    // MARK: torrents

    static let blocklist = [
        Step("A blocklist is a list of internet addresses the app will not connect to for torrents. It does not hide you, and it is no replacement for a VPN."),
        Step("Copy this address of a well known free list, or use one you trust.", copy: "https://list.iblocklist.com/?list=ydxerpxkpcfqjaybcssw&fileformat=p2p&archiveformat=gz"),
        Step("Paste it in Blocklist address and press Update. The number of rules appears below the field. After that it is refreshed every day."),
        Step("Lists in the P2P text format and eMule .dat format work, plain or .gz. Empty the field and press Update to remove the list."),
    ]

    static let torrentSearch = [
        Step("Jackett and Prowlarr are free helper apps. They search the torrent sites you choose, and Master Downloader asks them. You need only one. Jackett is the simpler one."),
        homebrew,
        Step("Install Jackett and keep it running.", copy: "brew install jackett && brew services start jackett"),
        Step("Open Jackett in your browser. Press Add indexer and add the sites you want.", button: link("Open Jackett", "http://localhost:9117")),
        Step("Here, press Add a source and paste this as the address. It searches every site you added.", copy: "http://localhost:9117/api/v2.0/indexers/all/results/torznab/"),
        Step("In Jackett, copy the API Key at the top of the page and paste it as the key. Then press Test."),
        Step("With Prowlarr instead: the key is in Settings, General. Each indexer has its own address, where 1 is the indexer's number.", copy: "http://localhost:9696/1/api", button: link("Get Prowlarr", "https://prowlarr.com")),
        Step("Search from Torrent search in the main window. Download only what you have the right to."),
    ]

    // MARK: automation

    static func firstRule(add: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Try a ready one. It saves every YouTube video as a 1080p MP4 in a YouTube folder inside Downloads.", button: ("Add the YouTube rule", add)),
            Step("Press Edit on it to see how it is made. The first part says when it applies: here, the site contains youtu. The second part says what to do."),
            Step("Copy a YouTube link and download it. The file lands in the new folder."),
            Step("When several things are filled in, all of them must match. When several rules match, only the highest one is used, so move the special ones up."),
            Step("The pattern field understands regular expressions. This one matches zip files on a GitHub releases page.", copy: #"/releases/.*\.zip$"#),
        ]
    }

    static let script = [
        Step("Your command starts after each finished download, in the folder of the file. These words hold the details: MDL_PATH (the file), MDL_TITLE, MDL_URL, MDL_KIND (file, video, audio or torrent) and MDL_SITE."),
        Step("Example: add every finished file to a list on the Desktop.", copy: #"echo "$MDL_TITLE, $MDL_URL" >> ~/Desktop/downloads.txt"#),
        Step("Example: say the name out loud, for videos only.", copy: #"[ "$MDL_KIND" = video ] && say "$MDL_TITLE is ready""#),
        Step("Keep the quotes, because names can have spaces. For longer work, write a script file, make it executable and put only its path here.", copy: "chmod +x ~/my-script.sh"),
        Step("It runs in zsh and is stopped after 10 minutes. What it prints is under What automation did, at the end of this page."),
    ]

    static func rclone(check: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Google Drive, Dropbox and OneDrive need nothing extra: install their own Mac app and the folder appears in the Upload to cloud list. rclone is for everything else."),
            homebrew,
            Step("Install rclone. Paste this in Terminal.", copy: "brew install rclone"),
            Step("Connect your cloud. Choose n for new, give it a short name, pick the service and follow the questions.", copy: "rclone config"),
            Step("Look again here, then choose it under Upload to cloud. Files go into a folder named Master Downloader.", button: ("Look again", check)),
        ]
    }

    static let rename = [
        Step("The name, the day and the quality, such as My Video-2026-01-31-1080p.mp4.", copy: "{title}-{date}-{quality}"),
        Step("Sorted by site, such as youtube.com My Video.mp4.", copy: "{site} {title}"),
        Step("All the words: {title} {date} {time} {site} {quality} {ext} {id} {n} {kind}. {n} counts your finished downloads and {id} is the download's own short code."),
        Step("The file type is added by itself unless you write {ext}. A file is never overwritten: if the name exists, a number is added. A rule's own rename wins over this one."),
    ]

    // MARK: browser

    /// Browsers that take the extension, with the page that lists extensions.
    private static let browsers: [(id: String, name: String, page: String)] = [
        ("com.google.Chrome", "Chrome", "chrome://extensions"),
        ("com.microsoft.edgemac", "Edge", "edge://extensions"),
        ("com.brave.Browser", "Brave", "brave://extensions"),
    ]

    static func browserExtension() -> [Step] {
        let folder = Where.browserExtension
        let found = browsers.compactMap { b in NSWorkspace.shared.urlForApplication(withBundleIdentifier: b.id).map { (b, $0) } }
        var steps = found.prefix(2).map { b, app in
            Step("Open the extensions page in \(b.name).", copy: b.page, button: ("Open it in \(b.name)", {
                guard let u = URL(string: b.page) else { return }
                NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }))
        }
        if steps.count == 2 { steps[1].say = "Or, if you use \(found[1].0.name), open its page instead." }
        if steps.isEmpty { steps = [Step("Open your browser, paste this in the address bar and press Return.", copy: "chrome://extensions")] }
        steps.append(Step("Other browsers have the same page. In Arc it is arc://extensions and in Brave brave://extensions."))
        return steps + [
            Step("Switch on Developer mode. In Chrome it is at the top right, in Edge at the left. It only means you may add an extension from a folder."),
            Step("Copy the folder's path. You need it in the next step.", copy: folder, button: show("Show the folder", folder)),
            Step("Press Load unpacked. In the window that opens press Shift, Command and G, paste the path, press Return, then press Select. You can also drag the folder from Finder onto the extensions page."),
            Step("Press the puzzle piece next to the address bar, then the pin beside Master Downloader, so its button stays visible."),
            Step("Check it: press the button. It says Connected and the app's version. If it says Not running, open Master Downloader first."
                + (APIServer.shared.port != 47913 && APIServer.shared.port != 0 ? " This copy of the app uses port \(APIServer.shared.port): open Options in the extension and type that number." : "")),
            Step("If you move or rename the app, the folder moves with it and the browser drops the extension. Do these steps again with the new path. After an app update, press the round arrow on the extension's card."),
        ]
    }

    static let extensionUse = [
        Step("On a page with a video, point at the video. A small Download label appears at its top left corner. Move onto it for Clip, MP3 and Hide."),
        Step("The button next to the address bar does the same for the whole page: Download this page's video, Clip from here, MP3 only."),
        Step("All links lists every file, picture and video link. Choose by type or by words such as .pdf, then download them together."),
        Step("Right-click a link, a video or selected text and open Master Downloader for Download and Download as MP3. Links and videos also have Clip a part."),
        Step("Keys: Option, Shift and D downloads the page's video. Option, Shift and C clips it from the current time. Change them on this page.", copy: "chrome://extensions/shortcuts"),
    ]

    static let takeOver = [
        Step("This is set in the extension, because the browser decides before the app knows about a file. Press the Master Downloader button next to the address bar. Take over Chrome's downloads switches it on or off."),
        Step("For the smallest size, press Options at the bottom and change Smallest size to take over. It starts at 1 MB. Use 0 to take everything."),
        Step("To leave one download to the browser, hold Option while you click it."),
        Step("To leave a whole site alone, such as your bank, add it under Leave these sites alone, also in Options."),
        Step("While Master Downloader is closed, the browser downloads files by itself as before."),
    ]

    // MARK: AI tools

    static var claudeCodeCommand: String { "claude mcp add --scope user masterdl -- \"\(Where.cli)\" mcp" }
    static var tryIt: String { "Use Master Downloader to download https://youtu.be/aqz-KE-bpKQ from 1:20 to 1:40 as mp4 and tell me the file path." }

    static let claudeCode = [
        Step("Paste this in Terminal. It adds Master Downloader for all your projects.", copy: claudeCodeCommand),
        Step("Check it. masterdl should say Connected.", copy: "claude mcp list"),
        Step("Start a new Claude Code session and try this.", copy: tryIt),
        Step("To remove it later.", copy: "claude mcp remove --scope user masterdl"),
    ]

    static func claudeDesktop(add: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Quit Claude completely with Command and Q, so it does not write over the change."),
            Step("Let Master Downloader add itself to Claude's settings file. The old file is kept next to it as a backup.", button: ("Add to Claude", add)),
            Step("Or do it by hand: in Claude open Settings, Developer, Edit Config. The file is this one.", copy: MCPConfig.claudeDesktop.path),
            Step("If the file is empty, paste all of this. If it already has mcpServers, add only the masterdl part inside it, with a comma between entries.", copy: MCPConfig.json(Where.cli)),
            Step("Open Claude again and try this.", copy: tryIt),
        ]
    }

    static func cursor(add: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Let Master Downloader add itself to Cursor's file for all projects. An older file is kept as a backup.", button: ("Add to Cursor", add)),
            Step("Or do it by hand. This is the file.", copy: MCPConfig.cursor.path),
            Step("And this goes in it. If it already has mcpServers, add only the masterdl part.", copy: MCPConfig.json(Where.cli)),
            Step("Quit and open Cursor again. In Cursor's settings, masterdl appears in the list of MCP servers. Switch it on if it is off."),
            Step("Ask the agent this.", copy: tryIt),
        ]
    }

    static let otherAI = [
        Step("Most AI tools use the same block. In Antigravity: the agent panel's menu, MCP Servers, Manage MCP Servers, View raw config.", copy: MCPConfig.json(Where.cli)),
        Step("If a tool asks for separate fields, this is the command.", copy: Where.cli),
        Step("And this is the only argument. The connection type is stdio.", copy: "mcp"),
        Step("Restart the tool and ask it this. Master Downloader must be open.", copy: tryIt),
    ]

    static func terminal(install: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("Install the masterdl command. This puts a link to the one inside the app where Terminal looks.", button: ("Install the command", install)),
            Step("Or paste this in Terminal. It asks for your Mac password.", copy: TerminalCommand.sudo(Where.cli)),
            Step("Download something. Keep the quotes around a link.", copy: #"masterdl add "https://youtu.be/aqz-KE-bpKQ" --quality 1080"#),
            Step("Download a part of a video, wait for it and print where it was saved.", copy: #"masterdl add "https://youtu.be/aqz-KE-bpKQ" --clip 1:20-1:40 --wait"#),
            Step("See what is in the list. masterdl --help shows everything else.", copy: "masterdl list"),
            Step("Install it again if you move the app."),
        ]
    }

    static var apiBase: String { "http://127.0.0.1:\(APIServer.shared.port == 0 ? SettingsStore.shared.current.apiPort : APIServer.shared.port)" }
    static var apiToken: String { "TOKEN=$(plutil -extract token raw -o - \(Where.shell(Paths.apiInfoFile.path)))" }
    static var apiList: String { "curl -H \"X-MasterDL-Token: $TOKEN\" \"\(apiBase)/jobs?limit=5\"" }
    static var apiAdd: String { "curl -X POST -H \"X-MasterDL-Token: $TOKEN\" -H \"Content-Type: application/json\" -d '{\"url\": \"https://proof.ovh.net/files/1Mb.dat\"}' \"\(apiBase)/add\"" }

    static var api: [Step] { [
        Step("In Terminal, read the key into a short name. It is made the first time the app opens and stays the same.", copy: apiToken),
        Step("In the same Terminal window, list the five newest downloads.", copy: apiList),
        Step("Start a download. The example is a 1 MB test file.", copy: apiAdd),
        Step("The answer is JSON with the download's id. This waits until it is done. Put the id in place of ID.", copy: "curl -H \"X-MasterDL-Token: $TOKEN\" \"\(apiBase)/jobs/ID/wait\""),
        Step("Every call is described in docs/API.md in the project. Treat the key like a password. Web pages cannot use the API, and browser extensions do not need the key."),
    ] }

    // MARK: phone and editors

    static let phone = [
        Step("Switch on Control downloads from my phone, above. If macOS asks whether the app may accept incoming connections, choose Allow."),
        Step("Connect the phone to the same Wi-Fi as this Mac. Mobile data does not work, and neither do most guest networks."),
        Step("Open the phone's camera, point it at the QR code and tap the link. The phone stays signed in after that. Add the page to its home screen to open it like an app."),
        Step("You can see downloads, pause, resume, retry and remove them, and add links as video, audio, clip or file. Files are saved on this Mac, not on the phone."),
        Step("The phone cannot choose folders, open files on the Mac, or pick files inside a torrent or playlist. It does not work away from home."),
        Step("If the page does not open, try the other address in the list, and check that the Mac is awake."),
    ]

    static func resolve(install: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("For the window inside Resolve, free or Studio: install the script.", button: ("Install the script", install)),
            Step("In Resolve open Workspace, Scripts, Master Downloader. If it is not there, restart Resolve. Paste a link, choose video, audio or clip, and press Download & Import."),
            Step("To send files from here to Resolve you need Resolve Studio. Open its Preferences, System, General, and set External scripting using to Local."),
            Step("Open a project in Resolve and press Check above. It shows the project's name when it works."),
            Step("Then choose Send to DaVinci Resolve on a finished download, or switch on Send finished downloads to Resolve. Files go into a bin named Master Downloader."),
        ]
    }

    static func premiere(copyToken: @escaping @MainActor () -> Void) -> [Step] {
        [
            Step("You need Premiere Pro 25 or newer. In the Creative Cloud app, install UXP Developer Tool."),
            Step("Open Premiere Pro, then UXP Developer Tool. Press Add Plugin and choose manifest.json in this folder. Press Shift, Command and G to paste the path.",
                 copy: Where.integration("premiere/manifest.json"), button: show("Show the file", Where.integration("premiere/manifest.json"))),
            Step("Press Load. In Premiere open Window, Extensions (UXP), Master Downloader."),
            Step("Copy the key, paste it in the panel and press Save. You do this once.", button: ("Copy the key", copyToken)),
            Step("Paste a link, choose video, audio or clip, and press Download and import. The file goes into a bin named Master Downloader."),
            Step("To keep it without the developer tool: in that tool open the plugin's menu, choose Package, and double-click the .ccx file it makes."),
            Step("The panel finds the app on port 47913. If it says it cannot connect, quit other programs that use that port and open Master Downloader again."),
        ]
    }

    static func afterEffects(install: @escaping @MainActor () -> Void) -> [Step] {
        let file = Where.integration("aftereffects/Master Downloader.jsx")
        return [
            Step("Install the panel. If macOS does not allow it, Finder shows the file and the next step says where it goes.", button: ("Install the panel", install)),
            Step("By hand: copy the file into Scripts, ScriptUI Panels, inside the After Effects folder in Applications.", button: show("Show the file", file)),
            Step("In After Effects open Settings, Scripting & Expressions, and switch on Allow Scripts to Write Files and Access Network."),
            Step("Restart After Effects and open Window, Master Downloader.jsx."),
            Step("After Effects waits while a file downloads, so use it for clips and short videos. The app must be in the Applications folder and open."),
        ]
    }

    static func raycast() -> [Step] {
        let folder = Where.integration("raycast")
        return [
            Step("In Raycast open Settings, Extensions, Script Commands, Add Directory."),
            Step("Choose this folder. Press Shift, Command and G in the window to paste the path.", copy: folder, button: show("Show the folder", folder)),
            Step("Search for Master Downloader in Raycast. There are six commands: download the copied link, its MP3 or a clip of it, list downloads, pause all, resume all."),
        ] + (Where.cli.hasPrefix("/Applications/Master Downloader.app/") ? [] : [
            Step("The scripts look for the app in the Applications folder. This copy is somewhere else, so put its path in the line that starts with MDL= at the top of each script.", copy: Where.cli),
        ])
    }

    static func shortcutsApp() -> [Step] {
        let cli = "\"\(Where.cli)\""
        return [
            Step("Open Shortcuts, then Shortcuts, Settings, Advanced, and switch on Allow Running Scripts.", button: ("Open Shortcuts", { Where.open("shortcuts://") })),
            Step("Make a new shortcut and add the action Run Shell Script. Set Shell to zsh, Input to Shortcut Input and Pass Input to as arguments."),
            Step("Paste this to download a link.", copy: "\(cli) add \"$1\""),
            Step("Or this for audio only.", copy: "\(cli) add \"$1\" --audio mp3"),
            Step("Or this to wait for the file and pass its path to the next action.", copy: "\(cli) add \"$1\" --wait"),
            Step("In the shortcut's details, switch on Use as Quick Action and Services Menu or Show in Share Sheet, and accept URLs. Then it works from Safari and other apps."),
            Step("Without a script: the action Open URLs with this address opens the Add window. URL-encode the link first.", copy: "masterdl://add?url=https%3A%2F%2Fexample.com%2Ffile.zip"),
        ]
    }
}

/// Puts the app into the settings files of AI tools that use the `mcpServers` format.
enum MCPConfig {
    static var claudeDesktop: URL { URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Claude/claude_desktop_config.json") }
    static var cursor: URL { URL(fileURLWithPath: NSHomeDirectory() + "/.cursor/mcp.json") }

    static func json(_ cli: String) -> String {
        let path = cli.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "{\n  \"mcpServers\": {\n    \"masterdl\": {\n      \"command\": \"\(path)\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}"
    }

    /// Adds or updates only the `masterdl` entry. The old file is copied to "<name>.backup" the first time; a file that cannot be read is left alone.
    static func add(to file: URL, app: String, cli: String) -> String {
        let fm = FileManager.default
        let url = file.resolvingSymlinksInPath()
        do {
            var root: [String: Any] = [:]
            let existing = fm.fileExists(atPath: url.path)
            if existing {
                let data = try Data(contentsOf: url)
                if !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], o["mcpServers"] == nil || o["mcpServers"] is [String: Any] else {
                        return "\(app)'s file has something this app cannot read, so nothing was changed. Use the steps by hand."
                    }
                    root = o
                }
                if let m = (root["mcpServers"] as? [String: Any])?["masterdl"] as? [String: Any], m["command"] as? String == cli, m["args"] as? [String] == ["mcp"] {
                    return "\(app) already has it. Nothing was changed."
                }
                // The first backup is the person's own file: never write over it.
                let backup = url.appendingPathExtension("backup")
                if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            servers["masterdl"] = ["command": cli, "args": ["mcp"]] as [String: Any]
            root["mcpServers"] = servers
            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try out.write(to: url)   // in place, so the file keeps its permissions
            return "Added. Open \(app) again to use it."
        } catch {
            return "\(app)'s file could not be changed: \(error.localizedDescription) Use the steps by hand."
        }
    }
}

/// The `masterdl` link in a folder that Terminal searches.
enum TerminalCommand {
    static let folders = ["/opt/homebrew/bin", "/usr/local/bin"]

    static func sudo(_ cli: String) -> String { "sudo mkdir -p /usr/local/bin && sudo ln -sf \"\(cli)\" /usr/local/bin/masterdl" }

    static func install(_ cli: String, into folders: [String] = folders) -> String {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: cli) else { return "The command is missing from this copy of the app. Download the app again." }
        for f in folders where fm.isWritableFile(atPath: f) {
            let link = f + "/masterdl"
            if (try? fm.destinationOfSymbolicLink(atPath: link)) != nil { try? fm.removeItem(atPath: link) }   // only ever replace a link
            else if fm.fileExists(atPath: link) { return "\(link) is another program, so it was left alone." }
            do { try fm.createSymbolicLink(atPath: link, withDestinationPath: cli); return "Installed as \(link). Open a new Terminal window and type masterdl." } catch { continue }
        }
        return "macOS needs your password for this. Use the line in the next step."
    }
}
