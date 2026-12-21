import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, networks, video, torrents, copied, automation, browser, phone, shortcuts, look
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .networks: "Networks"
        case .video: "Video and clips"
        case .torrents: "Torrents"
        case .copied: "Copied links"
        case .automation: "Automation"
        case .browser: "Browser and AI"
        case .phone: "Phone and editors"
        case .shortcuts: "Shortcuts"
        case .look: "Look"
        }
    }
}

struct SettingInfo {
    let page: SettingsPage
    let title: String
    let note: String
    /// Extra words people may search for.
    let words: String
    init(_ page: SettingsPage, _ title: String, _ note: String = "", _ words: String = "") {
        self.page = page; self.title = title; self.note = note; self.words = words
    }
}

/// Every setting and every how-to. Rows take their words from here, so a row without a search entry cannot exist.
enum SettingID: String, CaseIterable, Identifiable {
    // General
    case downloadFolder, sortFolders, duplicates, openWhenDone, revealWhenDone, concurrent
    case schedule, scheduleHours, whenQueueDone, openAtLogin, dockIcon, updates, sounds, quietCalls, haptics, eventSounds
    // Networks
    case networkList, combine, perNetwork, perFile, hedging, retries, forgetServers, speedLimit, battery, batterySpeed
    case networkLimits, capResetDay, helpCaps, proxy, helpProxy
    // Video and clips
    case quality, container, audioFormat, preciseClips, embedSubs, subLanguages, translateSubs, splitChapters, sponsorBlock, helpSponsor
    case fragments, fileTemplate, helpTemplate, cookies, helpCookies, ytdlp, ytdlpDaily, ffmpeg, jsRuntime, helpYtdlp
    case autoTranscribe, whisperTool, whisperModel, helpWhisper
    // Torrents
    case torrentPort, dht, lsd, upnp, torrentNetworks, torrentDown, torrentUp, torrentFiles, stopSeeding, seedRatio, seedMinutes
    case encryption, blocklist, helpBlocklist, player, searchSources, helpSearch
    // Copied links
    case catchLinks, autoStart, linkCard, cardCorner, cardSeconds, cardPreview
    case menuProgress, panelSize, panelHover, panelDelay, shelfClear, history, historySize, clearHistory, clipPrivacy
    // Automation
    case rules, helpRules, unzip, trashArchive, script, helpScript, copyTo, moveTo, icloud, airdrop, cloud, helpRclone
    case renameTemplate, helpRename, autoLog, feeds
    // Browser and AI
    case helpExtension, helpExtensionUse, helpTakeOver, helpClaudeCode, helpClaudeDesktop, helpCursor, helpOtherAI, helpTerminal
    case apiAddress, apiToken, helpAPI
    // Phone and editors
    case phone, phonePort, phoneLink, phoneReset, helpPhone
    case resolveStatus, resolveScript, resolveAuto, helpResolve, helpPremiere, helpAfterEffects, helpRaycast, helpShortcutsApp, masterApps
    // Shortcuts
    case keyPanel, keyPaste, keyOpen
    // Look
    case marker, theme

    var id: String { rawValue }
    var isHelp: Bool { rawValue.hasPrefix("help") }

    var info: SettingInfo {
        switch self {
        case .downloadFolder: .init(.general, "Download folder", "Where finished files go", "save location directory path")
        case .sortFolders: .init(.general, "Sort into folders by type", "Videos, Music, Software, Archives, Documents, Images and Torrents", "category organise organize")
        case .duplicates: .init(.general, "If the file already exists", "", "duplicate conflict rename overwrite keep both same name")
        case .openWhenDone: .init(.general, "Open each file when it is done", "", "launch finished")
        case .revealWhenDone: .init(.general, "Show each file in Finder when it is done", "", "reveal finished")
        case .concurrent: .init(.general, "Downloads at the same time", "The rest wait in line", "queue concurrent parallel simultaneous")
        case .schedule: .init(.general, "Only download at set hours", "Good for night downloads or free data hours", "schedule time window night")
        case .scheduleHours: .init(.general, "Hours", "Outside these hours downloads wait. A torrent that is already running carries on", "schedule from to start stop time")
        case .whenQueueDone: .init(.general, "When everything is done", "macOS may ask once to let the app control System Events", "schedule sleep shut down shutdown quit")
        case .openAtLogin: .init(.general, "Open at login", "Starts with your Mac and waits in the menu bar", "launch startup start login item boot background")
        case .dockIcon: .init(.general, "Show in the Dock", "When off, the app is only in the menu bar", "dock icon menu bar")
        case .updates: .init(.general, "Tell me about new versions", "Asks GitHub when the app starts, and then once a day. Nothing is installed by itself", "update upgrade release check version")
        case .sounds: .init(.general, "Play sounds", "", "audio mute")
        case .quietCalls: .init(.general, "Stay quiet during calls", "Silent while Zoom, Teams, FaceTime, Webex or Slack is in front. Failed downloads still make a sound", "mute meeting")
        case .haptics: .init(.general, "Trackpad taps", "A light tap when you drop or copy something", "haptic feedback vibration")
        case .eventSounds: .init(.general, "Sound for each event", "", "added finished failed clip ready link caught chime preview")

        case .networkList: .init(.networks, "Your networks", "Switch a network off to leave it out of downloads", "wifi wi-fi ethernet iphone usb hotspot interface on off today")
        case .combine: .init(.networks, "Use all networks at once", "Splits each file across every network that is on", "combine multi bonding hotspot faster")
        case .perNetwork: .init(.networks, "Connections per network", "More can be faster; some sites allow only a few", "streams segments")
        case .perFile: .init(.networks, "Connections per file", "The most one file may use, over all networks", "streams segments max maximum")
        case .hedging: .init(.networks, "Race the last slow parts", "Near the end, a slow part is also asked for on another network and the faster answer wins", "hedging")
        case .retries: .init(.networks, "Tries per connection", "How often a dropped connection is opened again before giving up", "retry retries error")
        case .forgetServers: .init(.networks, "What the app learned about servers", "It remembers how many connections each server accepts. Forget it if a site changed", "reset limits hosts learned")
        case .speedLimit: .init(.networks, "Speed limit", "For everything together", "throttle bandwidth cap global")
        case .battery: .init(.networks, "Slow down on battery", "", "power saver laptop unplugged")
        case .batterySpeed: .init(.networks, "Speed limit on battery", "For everything together while unplugged", "power laptop")
        case .networkLimits: .init(.networks, "Limits for each network", "", "metered hotspot monthly data cap quota usage this month speed cap gb per-network")
        case .capResetDay: .init(.networks, "Monthly count starts again on day", "Use the day your phone plan renews", "reset data cap usage month")
        case .helpCaps: .init(.networks, "Use a phone plan without going over", "", "data cap hotspot metered limit")
        case .proxy: .init(.networks, "Proxy address", "Leave empty to connect directly", "socks5 http vpn tunnel")
        case .helpProxy: .init(.networks, "How to write a proxy address", "", "socks5 http vpn format user password")

        case .quality: .init(.video, "Quality", "The best version up to this size", "resolution 1080 4k 720 default")
        case .container: .init(.video, "File type", "MP4 plays everywhere and opens in every editor", "format mp4 mkv webm container h264 original")
        case .audioFormat: .init(.video, "Audio type", "For audio-only downloads", "mp3 m4a opus flac wav format")
        case .preciseClips: .init(.video, "Cut clips exactly", "Off is faster, but a clip may start a moment early", "frame accurate precise cut trim")
        case .embedSubs: .init(.video, "Put subtitles inside the video", "", "captions srt embed")
        case .subLanguages: .init(.video, "Subtitle languages", "Codes with commas between them. en.* means every kind of English", "captions ta en hi")
        case .translateSubs: .init(.video, "Translate subtitles to", "YouTube's own translation, saved as an .srt next to the video, or inside it when the switch above is on", "captions tamil hindi auto")
        case .splitChapters: .init(.video, "Split videos by chapters", "One extra file for each chapter", "chapter markers")
        case .sponsorBlock: .init(.video, "Cut out sponsor parts", "YouTube only", "sponsorblock ads skip remove segments")
        case .helpSponsor: .init(.video, "What cutting sponsor parts does", "", "sponsorblock ads")
        case .fragments: .init(.video, "Parts at the same time", "For videos that come in many small parts", "parallel fragments hls dash concurrent speed")
        case .fileTemplate: .init(.video, "File names for videos", "", "template filename naming yt-dlp")
        case .helpTemplate: .init(.video, "Words you can use in video file names", "", "template filename tokens title uploader")
        case .cookies: .init(.video, "Use my sign-in from", "For members-only, private and age-limited videos", "cookies browser login chrome safari firefox brave edge arc vivaldi opera")
        case .helpCookies: .init(.video, "Download videos that need you to sign in", "", "cookies browser login members private age full disk access keychain")
        case .ytdlp: .init(.video, "yt-dlp", "Finds the video behind a link", "update install tool engine")
        case .ytdlpDaily: .init(.video, "Update yt-dlp every day", "Video sites change often", "automatic tool")
        case .ffmpeg: .init(.video, "ffmpeg", "Joins, cuts and converts", "tool convert")
        case .jsRuntime: .init(.video, "JavaScript helper", "YouTube needs deno or QuickJS", "js runtime deno quickjs tool")
        case .helpYtdlp: .init(.video, "When videos stop working", "", "yt-dlp update error fix ffmpeg deno homebrew")
        case .autoTranscribe: .init(.video, "Write subtitles for every finished video", "Runs on this Mac. Nothing is uploaded", "transcribe whisper speech text automatic")
        case .whisperTool: .init(.video, "whisper-cli", "The program that listens to speech", "transcribe whisper tool")
        case .whisperModel: .init(.video, "Speech model", "", "transcribe whisper ggml file download")
        case .helpWhisper: .init(.video, "Turn speech into subtitles", "", "transcribe whisper install homebrew model srt")

        case .torrentPort: .init(.torrents, "Port", "Other people connect to you here", "listening peers")
        case .dht: .init(.torrents, "Find people without a tracker", "Known as DHT. Magnet links need it", "dht peers")
        case .lsd: .init(.torrents, "Look on the local network", "Finds other computers at home with the same torrent", "lsd local peer discovery")
        case .upnp: .init(.torrents, "Open the port on the router", "Uses UPnP or NAT-PMP when the router allows it", "nat port mapping forwarding")
        case .torrentNetworks: .init(.torrents, "Use all networks for torrents", "Works while Use all networks at once is on too", "combine multi peers")
        case .torrentDown: .init(.torrents, "Download limit", "For all torrents together", "speed throttle")
        case .torrentUp: .init(.torrents, "Upload limit", "For all torrents together", "speed throttle")
        case .torrentFiles: .init(.torrents, "Let me choose files first", "A torrent waits until you pick what you want", "select magnet ask")
        case .stopSeeding: .init(.torrents, "Stop sharing when the download is done", "Sharing for a while keeps a torrent alive for others", "seeding seed")
        case .seedRatio: .init(.torrents, "Stop sharing at ratio", "1 means you gave back as much as you took. 0 means never stop for this reason", "seeding seed upload")
        case .seedMinutes: .init(.torrents, "Stop sharing after", "0 means no time limit", "seeding seed minutes time")
        case .encryption: .init(.torrents, "Encrypted connections", "", "privacy peer encryption require prefer off")
        case .blocklist: .init(.torrents, "Blocklist address", "", "ip filter level1 privacy url")
        case .helpBlocklist: .init(.torrents, "What a blocklist is and where to get one", "", "ip filter level1 iblocklist privacy")
        case .player: .init(.torrents, "Play while downloading in", "", "stream streaming vlc iina quicktime play now")
        case .searchSources: .init(.torrents, "Search sources", "Places the Torrent search page looks in. None are added for you", "torznab jackett prowlarr indexer api key")
        case .helpSearch: .init(.torrents, "Set up torrent search with Jackett or Prowlarr", "", "torznab indexer api key install")

        case .catchLinks: .init(.copied, "Notice links I copy", "Copy a video, file or magnet link anywhere and the app offers to get it", "clipboard watch copy catch")
        case .autoStart: .init(.copied, "Start copied links right away", "No question first. Uses the best quality", "clipboard automatic auto")
        case .linkCard: .init(.copied, "Show a card in the corner", "For copied links and short messages. It never takes the keyboard", "notch island popup notification")
        case .cardCorner: .init(.copied, "Corner", "", "card position bottom top left right")
        case .cardSeconds: .init(.copied, "Keep the card for", "Then it goes away by itself", "seconds time")
        case .cardPreview: .init(.copied, "Try it", "Shows a sample card in the corner you chose", "preview card")
        case .menuProgress: .init(.copied, "Show progress in the menu bar", "", "speed icon notch")
        case .panelSize: .init(.copied, "Panel size", "The panel under the menu bar icon", "small medium notch island width")
        case .panelHover: .init(.copied, "Open the panel by pointing at it", "No click needed", "hover pointer notch")
        case .panelDelay: .init(.copied, "Wait before it opens", "Longer avoids opening it by accident", "delay hover milliseconds")
        case .shelfClear: .init(.copied, "Clear the shelf after", "The shelf holds files you drop on the panel. The files themselves stay where they are", "days notch")
        case .history: .init(.copied, "Keep what I copy", "A list of copied text, links, files and pictures, on this Mac only", "clipboard history")
        case .historySize: .init(.copied, "Items to keep", "", "clipboard history limit size")
        case .clearHistory: .init(.copied, "Clear copied items", "Pinned items stay", "clipboard history delete")
        case .clipPrivacy: .init(.copied, "What is never read", "Password apps (1Password, Bitwarden, Passwords, Keychain, Dashlane, LastPass, Enpass, KeePassXC) and anything an app marks as secret", "privacy password clipboard secret")

        case .rules: .init(.automation, "Rules", "A rule sets the folder, quality and more when a download matches. The first match wins", "conditions site folder preset")
        case .helpRules: .init(.automation, "Make your first rule", "", "example youtube conditions")
        case .unzip: .init(.automation, "Unzip archives", "zip and tar work right away. rar and 7z need a small extra tool", "extract unar 7z rar")
        case .trashArchive: .init(.automation, "Then move the archive to the Trash", "", "delete zip")
        case .script: .init(.automation, "Run a command", "A shell command, or the path of a script", "shell hook MDL variables")
        case .helpScript: .init(.automation, "What your command is told about the file", "", "script shell MDL_PATH MDL_TITLE MDL_URL MDL_KIND MDL_SITE variables")
        case .copyTo: .init(.automation, "Copy to a folder", "", "after download")
        case .moveTo: .init(.automation, "Move to a folder", "Torrents are never moved, so sharing keeps working", "after download")
        case .icloud: .init(.automation, "Copy to iCloud Drive", "Into a folder named Master Downloader, so your phone has it too", "phone sync")
        case .airdrop: .init(.automation, "Offer AirDrop", "Opens the AirDrop window for each finished file", "phone share")
        case .cloud: .init(.automation, "Upload to cloud", "", "google drive dropbox onedrive rclone sync")
        case .helpRclone: .init(.automation, "Upload to almost any cloud with rclone", "", "google drive s3 mega backblaze install")
        case .renameTemplate: .init(.automation, "Rename finished files", "Leave empty to keep the names. Torrents are never renamed", "filename template pattern title date quality")
        case .helpRename: .init(.automation, "Words you can use when renaming", "", "filename template tokens title date time site quality")
        case .autoLog: .init(.automation, "What automation did", "", "log history output error")
        case .feeds: .init(.automation, "Feeds and stats", "Feeds and Stats have their own pages in the main window", "rss podcast youtube channel statistics")

        case .helpExtension: .init(.browser, "Add Master Downloader to Chrome, Edge, Brave or Arc", "", "extension install load unpacked developer mode chrome://extensions pin")
        case .helpExtensionUse: .init(.browser, "What the browser button can do", "", "extension shortcuts clip mp3 grab links page grabber pill option key")
        case .helpTakeOver: .init(.browser, "Choose which browser downloads come here", "", "take over intercept catch minimum size mb extension options chrome")
        case .helpClaudeCode: .init(.browser, "Claude Code", "", "mcp ai agent terminal")
        case .helpClaudeDesktop: .init(.browser, "Claude desktop app", "", "mcp ai agent claude_desktop_config.json")
        case .helpCursor: .init(.browser, "Cursor", "", "mcp ai agent mcp.json")
        case .helpOtherAI: .init(.browser, "Antigravity, Windsurf and other AI tools", "", "mcp agent mcpServers json")
        case .helpTerminal: .init(.browser, "Use it from Terminal", "", "masterdl command line cli symlink")
        case .apiAddress: .init(.browser, "Address", "Only this Mac can reach it", "local api port localhost 127.0.0.1")
        case .apiToken: .init(.browser, "Key", "", "local api token api.json secret")
        case .helpAPI: .init(.browser, "Call it from your own script", "", "local api curl json http example")

        case .phone: .init(.phone, "Control downloads from my phone", "A small web page on your own Wi-Fi. Off until you turn it on", "remote iphone android")
        case .phonePort: .init(.phone, "Port", "Change it only if another app uses this number", "remote phone")
        case .phoneLink: .init(.phone, "Open this on your phone", "", "remote qr code link scan")
        case .phoneReset: .init(.phone, "Sign out every phone", "Makes a new key. Old links and QR codes stop working", "remote access key regenerate token reset")
        case .helpPhone: .init(.phone, "Set up your phone", "", "remote wifi qr iphone android cannot connect firewall")
        case .resolveStatus: .init(.phone, "Connection", "", "davinci resolve status check")
        case .resolveScript: .init(.phone, "Download window inside Resolve", "Workspace, Scripts, Master Downloader", "davinci resolve script install menu")
        case .resolveAuto: .init(.phone, "Send finished downloads to Resolve", "Into the bin Master Downloader of the open project, while Resolve is running", "davinci resolve import media pool automatic")
        case .helpResolve: .init(.phone, "Set up DaVinci Resolve", "", "davinci external scripting studio free")
        case .helpPremiere: .init(.phone, "Premiere Pro", "", "adobe uxp panel plugin token")
        case .helpAfterEffects: .init(.phone, "After Effects", "", "adobe aftereffects panel jsx")
        case .helpRaycast: .init(.phone, "Raycast", "", "script commands launcher")
        case .helpShortcutsApp: .init(.phone, "Shortcuts app", "", "siri automation run shell script url scheme masterdl://")
        case .masterApps: .init(.phone, "Master Editor and Master Mask", "", "editor mask background removal")

        case .keyPanel: .init(.shortcuts, HotKeyAction.togglePanel.title, HotKeyAction.togglePanel.detail, "hotkey keyboard global notch")
        case .keyPaste: .init(.shortcuts, HotKeyAction.pasteLink.title, HotKeyAction.pasteLink.detail, "hotkey keyboard global clipboard quick add")
        case .keyOpen: .init(.shortcuts, HotKeyAction.openApp.title, HotKeyAction.openApp.detail, "hotkey keyboard global window")

        case .marker: .init(.look, "Bar colours", "The bar that shows progress: a colour for each kind of file, or one colour for all", "accent color tint yellow lime mint sky peach lilac highlighter")
        case .theme: .init(.look, "Light or dark", "", "theme appearance mode system")
        }
    }

    /// Every word in the query must appear in the title, note, extra words or page name. Title matches come first.
    static func search(_ q: String) -> [SettingID] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = allCases.filter { $0 != .masterApps || EditorPaths.hasMasterApps }.filter { id in
            let i = id.info
            let hay = "\(i.title) \(i.note) \(i.words) \(i.page.title)".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        func inTitle(_ id: SettingID) -> Bool { words.allSatisfy { id.info.title.lowercased().contains($0) } }
        return hits.filter(inTitle) + hits.filter { !inTitle($0) }
    }
}

struct SettingsSearchResults: View {
    let query: String
    let hits: [SettingID]
    let chosen: Int
    let onPick: (SettingID) -> Void

    var body: some View {
        if hits.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing matches \u{201C}\(query)\u{201D}").font(Type.heading).foregroundStyle(Ink.text)
                Text("Try one word, such as folder, speed, Chrome or subtitles.").font(Type.body).foregroundStyle(Ink.dim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.top, 10)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(hits.enumerated()), id: \.element) { i, id in
                            Button { onPick(id) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 16) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(id.info.title).font(Type.heading).foregroundStyle(Ink.text)
                                        if !id.info.note.isEmpty { Text(id.info.note).font(Type.small).foregroundStyle(Ink.dim).lineLimit(1) }
                                    }
                                    Spacer(minLength: 0)
                                    Text(id.info.page.title).font(Type.body).foregroundStyle(Ink.dim)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 6).fill(i == chosen ? Ink.soft : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(i)
                            .accessibilityAddTraits(i == chosen ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: chosen) { _, c in proxy.scrollTo(c) }
            }
        }
    }
}
