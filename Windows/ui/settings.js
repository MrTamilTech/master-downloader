// Settings window: a list of words on the left, rows on the right, search over everything. Saved on each change.
"use strict";
let s = null, info = null, nets = [], newer = null, page = "general", query = "";

async function save(patch) {
  const before = s;
  s = { ...s, ...patch };
  try { s = (await call("set_settings", { settings: s })) || s; return null; }
  catch (e) {
    // a shortcut that can't be registered: everything else is saved, the shortcut goes back
    s = { ...s, hotkey: before.hotkey };
    return String(e);
  }
}

// ---------- rows ----------
/** words: extra search words that are not on screen */
function row(title, note, ctl, words = "") {
  const id = "n" + title.replace(/\W/g, ""), noteEl = h("small", { id }, note || "");
  const kids = [].concat(ctl).filter(Boolean);
  const main = kids.find((c) => c.matches("input, select"));
  if (main) { main.setAttribute("aria-label", title); if (note) main.setAttribute("aria-describedby", id); }
  return h("div", { class: "r", "data-find": `${title} ${note || ""} ${words}`.toLowerCase() }, h("div", { class: "txt" }, h("b", {}, title), note && noteEl), kids.length > 0 && h("div", { class: "ctl" }, kids));
}
const sw = (key, title, note, words) => row(title, note, h("input", { type: "checkbox", class: "switch", checked: !!s[key], onchange: (e) => save({ [key]: e.target.checked }) }), words);
function num(key, title, note, min, max, unit, words) {
  const c = h("input", { type: "number", class: "field num", min, max, value: s[key], onchange: () => {
    let v = Math.round(+c.value);
    if (!isFinite(v) || c.value === "") v = s[key];
    c.value = v = Math.max(min, Math.min(max, v));
    save({ [key]: v });
  } });
  return row(title, note, [c, unit && h("span", { class: "dim" }, unit)], words);
}
function pick(key, title, note, opts, words) {
  const c = h("select", { class: "field", onchange: (e) => save({ [key]: e.target.value }) }, opts.map(([v, l]) => new Option(l, v)));
  c.value = s[key];
  return row(title, note, c, words);
}
const help = (title, steps, words = "") => howTo(title, steps, { "data-find": `${title} ${words}`.toLowerCase() });
const api = () => `http://127.0.0.1:${info?.api_port || 47913}`;

// ---------- pages ----------
const PAGES = [
  ["general", "General", () => {
    const folder = row("Download folder", s.download_folder, softBtn("Choose", async () => {
      const f = await act("pick_folder", { start: s.download_folder });
      if (f) { await save({ download_folder: f }); draw(); }
    }), "save location path");
    const places = [["Videos", "mp4, mkv, webm, mov and everything from video sites"], ["Music", "mp3, m4a, flac, wav and Audio only downloads"], ["Software", "exe, msi, iso, apk"], ["Archives", "zip, rar, 7z, tar"],
      ["Documents", "pdf, docx, xlsx, txt, epub"], ["Images", "jpg, png, webp, psd"], ["Torrents", "every torrent; one with several files gets its own folder"], ["Other", "everything else"]];
    return [
      folder,
      sw("auto_folders", "Sort into folders by type", "Videos, Music, Documents and so on, inside the download folder", "auto folders"),
      num("max_active", "Downloads at the same time", "The others wait for their turn", 1, 20, "", "queue parallel"),
      help("Where your files go", [
        ["New downloads are saved in this folder.", copyBox(s.download_folder), softBtn("Open the folder", () => act("open_downloads"))],
        [s.auto_folders ? "Inside it, each kind of file has its own folder." : "Sorting by type is off, so everything lands directly in that folder. With sorting on, it would be split like this.", h("dl", { class: "places" }, places.map(([a, b]) => [h("dt", {}, a), h("dd", {}, b)]).flat())],
        ["To save just one download somewhere else, press Add and use Choose folder at the bottom of that window."],
        ["To find a file later, click it in the list and choose Show in folder."],
      ], "location saved find file"),
    ];
  }],
  ["networks", "Networks", () => [
    ...(nets.length ? nets.map((n) => row(n.display_name || n.name, [n.kind === "wifi" ? "Wi-Fi" : n.kind === "ethernet" ? "Cable" : "Network", ...(n.addresses || [])].join(", "),
      h("input", { type: "checkbox", class: "switch", checked: !(s.disabled_networks || []).includes(n.name), onchange: (e) => {
        const d = new Set(s.disabled_networks || []);
        e.target.checked ? d.delete(n.name) : d.add(n.name);
        save({ disabled_networks: [...d] });
      } }), "wifi ethernet hotspot use")) : [row("No separate networks found", "Downloads use the default network", null)]),
    sw("use_all_networks", "Use all networks at once", "Splits big files across every network that is on", "combine wifi ethernet hotspot"),
    num("connections", "Connections per file", "More can be faster, but some sites allow only a few", 1, 32, "", "threads segments"),
    num("speed_limit_kbps", "Speed limit", "For everything together. 0 means no limit", 0, 10000000, "KB/s", "throttle bandwidth"),
    help("How to use two networks together", [
      ["Connect both, for example a network cable and Wi-Fi, or Wi-Fi and a phone hotspot over USB. Each one shows up above."],
      ["Turn on the networks you want, and Use all networks at once."],
      ["Start a big file or a torrent. In the list the marker shows one colour for each network, and clicking the download shows the speed of each. Videos from sites use one network."],
    ], "hotspot usb tethering"),
  ]],
  ["video", "Video and clips", () => {
    const tools = row("yt-dlp", info?.ytdlp || "Not here yet. It is downloaded the first time the app starts.", softBtn("Update now", async (e) => {
      const b = e.target, note = $("small", b.closest(".r"));
      b.disabled = true; note.className = ""; note.textContent = "Updating";
      try { note.textContent = (await call("update_ytdlp")) || "Up to date"; } catch (err) { note.className = "bad"; note.textContent = `${err}. Check your connection and try again.`; }
      b.disabled = false;
      info = (await call("app_info")) || info;
    }), "update video sites youtube");
    return [
      pick("quality", "Quality", "For new downloads. You can change it each time", [["best", "Best"], ["2160", "2160p (4K)"], ["1440", "1440p"], ["1080", "1080p"], ["720", "720p"], ["480", "480p"], ["360", "360p"]], "resolution"),
      pick("container", "Video file type", "MP4 plays everywhere", [["mp4", "MP4"], ["mkv", "MKV"], ["webm", "WebM"], ["any", "As it comes"]], "format container"),
      pick("audio_format", "Audio file type", "For Audio only downloads", AUDIO.map((a) => [a, a.toUpperCase()]), "format music"),
      sw("precise_cut", "Exact clip cuts", "Clips start and end on the exact frame. Off is faster, but a clip can start a few seconds early", "precise"),
      sw("auto_update_ytdlp", "Keep yt-dlp up to date", "It is the part that reads video sites. Checked once a day, because sites change often", "update"),
      tools,
      help("How to save only a part of a video", [
        ["Press Add, paste the video link and wait until its title shows."],
        ["Choose Only a part of it and write the start and the end, like 1:20 and 2:05. Add clip gives you more than one part from the same video."],
        ["Press Download. Each part is saved as its own file."],
      ], "clip trim cut"),
    ];
  }],
  ["torrents", "Torrents", () => [
    sw("seed_after", "Share after downloading", "Keeps sending the torrent to other people until you remove it from the list", "seed seeding upload"),
    help("How to add a torrent", [
      ["Copy a magnet link, or drop a .torrent file on the Master Downloader window."],
      ["Magnet links first look for other people who have the files. That can take a minute."],
      ["Click the torrent in the list to see its files. Untick the ones you don't need while it is running."],
    ], "magnet choose files"),
  ]],
  ["copied", "Copied links", () => [
    sw("clipboard_watch", "Notice copied links", "When you copy a link in any app, offer to download it. Nothing is looked up or sent until you choose", "clipboard watch catch"),
    sw("island", "Corner card", "A small card at the bottom right for copied links and finished downloads. Off: copied links only wait in the tray panel", "popup island"),
    row("What is not noticed", "Text that is more than a link, and anything a password manager marks as private. The last 10 links are kept until you quit, and are never saved to disk.", null, "privacy clipboard"),
  ]],
  ["browser", "Browser", () => {
    const noFolder = !info?.extension_dir;
    return [
      help("Add the button to Chrome or Edge", [
        ["Open your browser's extensions page: copy this address, paste it in the address bar and press Enter. For Chrome:", copyBox("chrome://extensions"), h("span", {}, "For Edge:"), copyBox("edge://extensions")],
        ["Turn on Developer mode. In Chrome it is at the top right, in Edge it is on the left."],
        ["Press Load unpacked. When Windows asks for a folder, paste this path in the box at the bottom and press Select Folder.", noFolder ? h("span", { class: "bad" }, "The extension folder is missing. Install Master Downloader again to get it back.") : copyBox(info.extension_dir), !noFolder && softBtn("Open the folder", () => act("open_extension_dir"))],
        ["Pin it: click the puzzle piece next to the address bar and pin Master Downloader."],
        ["Done. Right-click a link, video or page, choose Master Downloader and then Download, or point at a video to get the buttons on it. The browser's own downloads also come here while this app is running; its options page can turn that off."],
      ], "chrome edge extension install set up"),
      help("Download videos that need you to sign in", [
        ["Set up the browser button above."],
        ["Sign in to the site in that browser and open the video."],
        ["Use Download, Clip or MP3 from the button, the right-click menu or the buttons on the video. The browser then passes your sign-in for that one site along with the link. A link you only copy and paste does not have it."],
      ], "cookies private login members"),
      row("Address for other programs", `${api()}. Only programs on this computer can reach it`, null, "api local port extension"),
      help("Use the address from your own scripts", [
        ["Check that the app answers. This needs no key:", copyBox(`curl.exe ${api()}/health`)],
        ["Everything else needs the key of this computer in a header called X-MasterDL-Token. Keep it to yourself.", softBtn("Copy the key", async (e) => {
          const b = e.target;
          if ((await act("copy_api_token")) === undefined) return;
          b.textContent = "Copied"; setTimeout(() => (b.textContent = "Copy the key"), 1600);
        })],
        ["List your downloads. Put the key in place of KEY:", copyBox(`curl.exe -H "X-MasterDL-Token: KEY" ${api()}/jobs`)],
        ["The key and the port are also in the file api.json in the data folder.", softBtn("Open the data folder", () => act("open_data_dir"))],
      ], "api token key port curl"),
    ];
  }],
  ["shortcuts", "Shortcuts", () => {
    const hk = h("input", { class: "field hk", readonly: true, value: s.hotkey || "None" });
    const r = row("Shortcut for any app", "Press it once to add a link. Press it twice quickly to open the tray panel; that works even when the corner card is off", hk, "hotkey global keyboard");
    const note = $("small", r), usual = note.textContent;
    const say = (t, bad) => { note.textContent = t; note.className = bad ? "bad" : ""; };
    const taken = "This shortcut does not work right now, because another app is using it. Choose a different one, or close that app and start Master Downloader again.";
    if (s.hotkey && info?.hotkey_works === false) say(taken, true);
    let rec = false;
    hk.addEventListener("focus", () => { rec = true; hk.value = "Press keys"; say("Press the new shortcut. Esc keeps the old one, Backspace removes it."); });
    hk.addEventListener("blur", () => { if (rec) say(usual); rec = false; hk.value = s.hotkey || "None"; });
    hk.addEventListener("keydown", async (e) => {
      if (!rec || e.key === "Tab") return;
      e.preventDefault(); e.stopPropagation();
      if (e.key === "Escape") { hk.blur(); return; }
      const clear = (e.key === "Backspace" || e.key === "Delete") && !e.ctrlKey && !e.altKey;
      const combo = clear ? "" : comboOf(e);
      if (combo == null) return;
      rec = false;
      const err = await save({ hotkey: combo });
      hk.blur();
      info = (await call("app_info")) || info;
      if (err) say(`${err}. Another app may be using it.${info?.hotkey_works ? " The old shortcut still works." : ""}`, true);
      else if (combo && info?.hotkey_works === false) say(taken, true);
      else say(clear ? "Removed. Click the box to set a new one." : "Saved");
    });
    const keys = [["Ctrl+V", "Paste a copied link"], ["Enter", "Download what is in the box"], ["Ctrl+N", "Add with quality, clips and folder"], ["Ctrl+F", "Find a download"], ["Ctrl+,", "Settings"], ["Up and Down", "Move through the list"], ["Enter on a download", "Show more about it"], ["Double-click", "Open a finished file"], ["Delete", "Remove from the list, the file stays"], ["Ctrl+Enter", "Download, in the Add window"], ["Esc", "Close a small window or menu"]];
    return [r, h("dl", { class: "keys", "data-find": "keys in the window " + keys.flat().join(" ").toLowerCase() }, keys.map(([a, b]) => [h("dt", {}, a), h("dd", {}, b)]).flat())];
  }],
  ["background", "Background", () => [
    sw("close_to_tray", "Keep running when the window is closed", "Downloads go on and the app stays in the tray, next to the clock. To quit, right-click its icon there", "tray close quit"),
    sw("start_at_login", "Start with Windows", "Ready for copied links and the browser button as soon as you sign in", "autostart login boot"),
    sw("start_minimized", "Start without a window", "When it starts with Windows, only the tray icon appears", "minimized tray hidden"),
    sw("notifications", "Notifications", "Tells you when a download finishes or fails", "notify toast"),
    help("Find the tray icon", [
      ["Look next to the clock on the taskbar. If it is not there, click the small arrow to see the hidden icons."],
      ["To keep it in view, drag it from there onto the taskbar."],
      ["Click it to see what is running. Right-click it for the menu."],
    ], "taskbar icon"),
  ]],
  ["look", "Look", () => [row("Theme", "Windows follows the light or dark setting of your computer", choice("Theme", [["system", "Windows"], ["light", "Light"], ["dark", "Dark"]], s.theme, (v) => { applyTheme(v); save({ theme: v }); }), "dark light mode appearance")]],
  ["about", "About", () => [
    row(`Master Downloader ${info?.version || ""}`, newer ? `Version ${newer.version} is out` : "Files, videos from 1000+ sites, playlists and torrents", softBtn("Check for a new version", async (e) => {
      const b = e.target, note = $("small", b.closest(".r"));
      b.disabled = true; note.className = ""; note.textContent = "Looking";
      try { newer = await call("check_update"); if (newer) { draw(); return; } note.textContent = "This is the newest version."; }
      catch (err) { note.className = "bad"; note.textContent = String(err); }
      b.disabled = false;
    }), "version update upgrade release"),
    newer && help(`Update to ${newer.version}`, updateSteps(), "update upgrade"),
    sw("check_updates", "Tell me about new versions", "Asks GitHub when the app starts, and then once a day. Nothing is installed by itself", "update upgrade release"),
    row("Data folder", info?.data_dir, softBtn("Open", () => act("open_data_dir")), "settings file"),
    row("ffmpeg", info?.ffmpeg || "Not here yet. It is downloaded the first time the app starts, or with your first video.", null, "tools"),
  ].filter(Boolean)],
];

function comboOf(e) {
  const mods = [e.ctrlKey && "Ctrl", e.altKey && "Alt", e.shiftKey && "Shift", e.metaKey && "Super"].filter(Boolean);
  let k = e.code;
  if (/^(Control|Alt|Shift|Meta|OS)/.test(k)) return null;
  if (k.startsWith("Key")) k = k.slice(3);
  else if (k.startsWith("Digit")) k = k.slice(5);
  else if (!/^(F\d{1,2}|Space|Backquote|Minus|Equal|BracketLeft|BracketRight|Backslash|Semicolon|Quote|Comma|Period|Slash|Insert|Home|End|PageUp|PageDown|ArrowUp|ArrowDown|ArrowLeft|ArrowRight|Numpad\w+)$/.test(k)) return null;
  if (!mods.length && !/^F\d/.test(k)) return null; // a plain key would block typing everywhere
  return [...mods, k].join("+");
}

// ---------- drawing ----------
function draw() {
  const box = $("#page"), words = query.split(/\s+/).filter(Boolean);
  const openOnes = new Set($$("details[open] > summary", box).map((d) => d.textContent));
  for (const b of $("#nav").children) b.setAttribute("aria-current", !words.length && b.dataset.p === page ? "page" : "false");
  const out = [];
  for (const [id, title, build] of PAGES) {
    if (!words.length) { if (id === page) out.push(h("h1", {}, title), ...build()); continue; }
    const hit = build().filter((r) => words.every((w) => (r.dataset.find + " " + title.toLowerCase()).includes(w)));
    if (hit.length) out.push(h("h1", {}, title), ...hit);
  }
  if (!out.length) out.push(h("h1", {}, "Nothing found"), h("p", { class: "dim" }, `No setting matches "${query}". Try another word, like folder, tray or quality.`));
  box.replaceChildren(...out);
  for (const d of $$("details", box)) if (openOnes.has($("summary", d).textContent)) d.open = true;
}
function go(id) {
  if (!PAGES.some((p) => p[0] === id)) return;
  page = id; query = ""; $("#find").value = "";
  $("#page").replaceChildren();
  draw();
  $("#page").scrollTop = 0;
  if (id === "browser") $("details", $("#page")).open = true;
}
async function refresh() {
  const [i, n] = await Promise.all([call("app_info"), call("networks")]);
  const was = JSON.stringify([info, nets]);
  info = i || info; nets = n || [];
  if (JSON.stringify([info, nets]) !== was && !document.activeElement?.matches(".field")) draw();
}
async function init() {
  s = await initTheme();
  newer = await call("update_known");
  $("#nav").append(...PAGES.map(([id, title]) => h("button", { type: "button", "data-p": id, onclick: () => go(id) }, title)));
  await refresh();
  go(location.hash.slice(1) || page);
  if (!$("#page").children.length) go("general");
  $("#find").addEventListener("input", (e) => { query = e.target.value.trim().toLowerCase(); draw(); });
  on("settings-go", go);
  on("md-event", (e) => {
    if (e?.type !== "settings" || JSON.stringify(e.settings) === JSON.stringify(s)) return;
    s = e.settings;
    if (!document.activeElement?.matches(".field:not(#find)")) draw();
  });
  addEventListener("focus", refresh); // a cable or hotspot may have been plugged in meanwhile
  addEventListener("keydown", (e) => {
    if (e.ctrlKey && e.key.toLowerCase() === "f") { e.preventDefault(); $("#find").select(); }
    if (e.key !== "Escape" || e.defaultPrevented) return;
    if (query) { query = ""; $("#find").value = ""; draw(); } else closeWindow();
  });
}
init();
