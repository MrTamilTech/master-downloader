// Mock backend for UI work: active when there is no Tauri, with ?mock=1, or when the app runs with MASTERDL_MOCK=1.
// Fakes the manager commands only; window/OS commands still go to Rust when it is there.
"use strict";
(() => {
  const active = !window.__TAURI__ || /[?&]mock=1/.test(location.search) || window.__MD_MOCK === true;
  if (!active) return;
  const listeners = {};
  const emit = (evt, p) => (listeners[evt] || []).forEach((cb) => cb(p));
  const t0 = Math.floor(Date.now() / 1000) - 40;
  const MB = 1024 * 1024;
  let n = 0;
  const J = (o) => ({ id: "M" + ++n, url: "", kind: "file", status: "completed", title: "", site: null, thumbnail: null, folder: "C:\\Users\\Sam\\Downloads",
    output_paths: [], downloaded: 0, total: null, speed: 0, eta: null, phase: null, error: null, created_at: Date.now() - n * 60000, finished_at: null,
    per_network: [], torrent: null, request: {}, ...o });
  const jobs = [
    J({ url: "https://www.youtube.com/watch?v=aqz-KE-bpKQ", kind: "video", status: "active", title: "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film", site: "youtube.com", total: 812 * MB, rate: 6.4 * MB, phase: "Downloading", folder: "C:\\Users\\Sam\\Downloads\\Videos" }),
    J({ url: "https://releases.ubuntu.com/24.04/ubuntu-24.04.1-desktop-amd64.iso", kind: "file", status: "active", title: "ubuntu-24.04.1-desktop-amd64.iso", site: "releases.ubuntu.com", total: 5.8 * 1024 * MB, rate: 18.2 * MB, per_network: [["Ethernet", 0], ["Wi-Fi", 0]], folder: "C:\\Users\\Sam\\Downloads\\Software" }),
    J({ url: "magnet:?xt=urn:btih:debian", kind: "torrent", status: "active", title: "debian-12.8.0-amd64-netinst.iso", site: "magnet", total: 631 * MB, rate: 2.1 * MB, torrent: { info_hash: "abc", peers: 37, upload_speed: 120000, uploaded: 0, files: [
      { index: 0, path: "debian-12.8.0/debian-12.8.0-amd64-netinst.iso", size: 631 * MB, selected: true, done: 210 * MB }, { index: 1, path: "debian-12.8.0/SHA256SUMS", size: 2048, selected: true, done: 2048 },
      { index: 2, path: "debian-12.8.0/extras/a-very-long-name-for-a-file-that-nobody-really-needs-but-it-is-here-anyway.txt", size: 48 * 1024, selected: false, done: 0 }] } }),
    J({ url: "https://www.youtube.com/watch?v=lofi", kind: "audio", status: "active", title: "Lofi beats to study to, 1 hour mix", site: "youtube.com", total: 92 * MB, rate: 1.3 * MB, phase: "Downloading", folder: "C:\\Users\\Sam\\Downloads\\Music" }),
    J({ url: "https://download.blender.org/release/Blender4.3/blender-4.3.0-windows-x64.msi", kind: "file", status: "queued", title: "blender-4.3.0-windows-x64.msi", site: "download.blender.org", total: 341 * MB }),
    J({ url: "https://vimeo.com/1084537", kind: "video", status: "paused", title: "Sintel - Open Movie by Blender Foundation", site: "vimeo.com", total: 1.1 * 1024 * MB, downloaded: 402 * MB }),
    J({ url: "https://www.instagram.com/reel/C9xyz/", kind: "video", status: "failed", title: "<img src=x onerror=alert(1)> reel C9xyz", site: "instagram.com", error: "This video is private. Sign in to Instagram in your browser, then press Retry." }),
    J({ url: "https://mango.blender.org/download/tears_of_steel_1080p.mp4", kind: "video", status: "completed", title: "Tears of Steel 1080p", site: "mango.blender.org", total: 563 * MB, downloaded: 563 * MB, output_paths: ["C:\\Users\\Sam\\Downloads\\Videos\\Tears of Steel 1080p.mp4"] }),
    J({ url: "https://podcasts.example.com/ep142.m4a", kind: "audio", status: "completed", title: "The Changelog, episode 142", site: "podcasts.example.com", total: 48 * MB, downloaded: 48 * MB, output_paths: ["C:\\Users\\Sam\\Downloads\\Music\\The Changelog 142.m4a"] }),
    J({ url: "https://example.com/files/annual-report-2026.pdf", kind: "file", status: "completed", title: "annual-report-2026.pdf", site: "example.com", total: 3.2 * MB, downloaded: 3.2 * MB, output_paths: ["C:\\Users\\Sam\\Downloads\\Documents\\annual-report-2026.pdf"] }),
  ];
  const thumb = "data:image/svg+xml," + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 70 70"><defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#2b2a6b"/><stop offset=".6" stop-color="#d9508a"/><stop offset="1" stop-color="#ffb35c"/></linearGradient></defs><rect width="70" height="70" fill="url(#g)"/><circle cx="48" cy="22" r="8" fill="#ffe9b0"/><path d="M0 52L18 32l14 16 12-12 26 24v10H0z" fill="#3a1d58"/></svg>');
  const D = "C:\\Users\\Sam\\Downloads\\";
  jobs.push(
    J({ url: "magnet:?xt=urn:btih:tos", kind: "torrent", status: "seeding", title: "Tears of Steel 1080p", site: "magnet", total: 571 * MB, downloaded: 571 * MB, folder: D + "Torrents", output_paths: [D + "Torrents\\Tears of Steel 1080p"], torrent: { info_hash: "def", peers: 5, upload_speed: 310000, uploaded: 0, files: [] } }),
    J({ url: "https://example.com/blender-4.5.0-linux-x64.tar.xz", status: "completed", title: "blender-4.5.0-linux-x64.tar.xz", total: 356 * MB, downloaded: 356 * MB, folder: D + "Archives", output_paths: [D + "Archives\\blender-4.5.0-linux-x64.tar.xz"] }),
    J({ url: "https://example.com/Setup-Master-Downloader-3.0.0.msi", status: "completed", title: "Setup-Master-Downloader-3.0.0.msi", total: 62 * MB, downloaded: 62 * MB, folder: D + "Software", output_paths: [D + "Software\\Setup-Master-Downloader-3.0.0.msi"] }),
    J({ url: "https://www.youtube.com/watch?v=sintel", kind: "video", status: "completed", title: "Sintel - Open Movie by Blender Foundation, the whole film in 4K with director commentary and all the extras - a very long file name that must truncate", site: "youtube.com", thumbnail: thumb, request: { clips: [{}] }, total: 730 * 1024, downloaded: 730 * 1024, folder: D + "Videos\\Clips", output_paths: [D + "Videos\\Clips\\Sintel clip.mp4"] }),
    J({ url: "https://example.com/a-really-long-download-name-that-goes-on-and-on-and-on-for-many-many-characters-so-the-card-must-cut-it.bin", status: "active", title: "a-really-long-download-name-that-goes-on-and-on-and-on-for-many-many-characters-so-the-card-must-cut-it.bin", total: 900 * MB, rate: 4 * MB, folder: D + "Some\\Very\\Deep\\Folder\\Structure\\Here" }),
    J({ url: "https://example.com/gone.zip", status: "failed", title: "gone.zip", error: "The server says this file was not found (404).", site: "example.com" }),
  );
  jobs.slice(-6).forEach((j, i) => { if (j.status !== "active") jobs[jobs.indexOf(j)].finished_at = j.created_at = Date.now() - (0.03 + i * 0.01) * 86400000; });
  // finished ones spread over days
  const day = 86400000;
  [[6, 0.02], [7, 0.1], [8, 1.1], [9, 1.2]].forEach(([i, d]) => { jobs[i].finished_at = jobs[i].created_at = Date.now() - d * day; });
  jobs[4].created_at = Date.now() - 30000;
  jobs.push(J({ url: "https://download.kde.org/krita-5.3.0-setup.exe", status: "queued", title: "krita-5.3.0-setup.exe", total: 180 * MB, created_at: Date.now() - 20000 }), J({ url: "https://files.example.com/dataset.zip?token=1", status: "queued", title: "dataset.zip", total: 2.4 * 1024 * MB, created_at: Date.now() - 10000 }));
  Object.assign(jobs.find((j) => j.title === "gone.zip"), { downloaded: 88 * MB, total: 341 * MB, error: "The server answered 403 Forbidden", request: { referrer: "https://example.com/downloads" } });
  if (/[?&]empty=1/.test(location.search)) jobs.length = 0;
  if (/[?&]idle=1/.test(location.search)) jobs.splice(0, 6);
  const copied = /[?&]empty=1/.test(location.search) ? [] : ["https://archive.org/details/night_of_the_living_dead", "https://www.youtube.com/watch?v=aqz-KE-bpKQ"];
  // progress is a function of time, so every window shows the same numbers
  const tick = () => {
    const now = Date.now() / 1000;
    for (const j of jobs) {
      if (j.status !== "active" || !j.rate) continue;
      const base = j.base ?? (j.base = (((n * 7919 + j.id.charCodeAt(1)) % 37) / 100) * j.total);
      const wob = 1 + 0.25 * Math.sin(now / 3 + j.id.length);
      j.downloaded = Math.min(j.total, ((base + (now - t0) * j.rate) % (j.total * 0.97)));
      j.speed = j.rate * wob;
      j.eta = (j.total - j.downloaded) / j.speed;
      if (j.per_network.length) j.per_network = [["Ethernet", j.downloaded * 0.62], ["Wi-Fi", j.downloaded * 0.38]];
    }
  };
  tick();
  setInterval(() => {
    tick();
    emit("md-event", { type: "jobs", jobs: jobs.filter((j) => j.status === "active").map((j) => ({ ...j })) });
  }, 1000);

  const defaults = { download_folder: "C:\\Users\\Sam\\Downloads", auto_folders: true, max_active: 3, connections: 8, speed_limit_kbps: 0, disabled_networks: [], use_all_networks: true,
    close_to_tray: true, start_at_login: true, start_minimized: false, check_updates: true, notifications: true, clipboard_watch: true, island: true, hotkey: "Ctrl+Alt+D",
    quality: "best", container: "mp4", precise_cut: true, audio_format: "mp3", auto_update_ytdlp: true, seed_after: false, theme: "system" };
  const forced = window.__MD_MOCK_THEME || (location.search.match(/[?&]theme=(\w+)/) || [])[1];
  const load = () => { try { return { ...defaults, ...JSON.parse(localStorage.getItem("md-mock-settings") || "{}"), ...(forced ? { theme: forced } : {}) }; } catch { return { ...defaults }; } };
  const find = (id) => jobs.find((j) => j.id === id);
  const upd = (j, o) => { Object.assign(j, o); emit("md-event", { type: "jobs", jobs: [{ ...j }] }); };
  const kindOf = (u) => (u.startsWith("magnet:") || u.endsWith(".torrent") ? "torrent" : /youtu|vimeo|instagram|tiktok|x\.com|twitter|pinterest|twitch/.test(u) ? "video" : "file");
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));

  const impl = {
    jobs: () => jobs.map((j) => ({ ...j })),
    job: ({ id }) => find(id) || null,
    add: async ({ req }) => {
      const out = req.urls.map((u) => J({ url: u, kind: req.audio_format ? "audio" : req.kind || kindOf(u), status: req.start === false ? "paused" : "active", title: u.split("/").pop() || u, site: siteOf(u), total: 120 * MB, rate: 3 * MB, created_at: Date.now(), request: req }));
      jobs.unshift(...out);
      emit("md-event", { type: "jobs", jobs: out });
      return out;
    },
    probe: async ({ url }) => {
      await wait(500 + Math.random() * 700);
      const k = kindOf(url);
      if (/bad|nothing/.test(url)) throw "Can't read this link: no video or file found";
      if (k === "video") {
        const list = /list=|playlist/.test(url);
        return { url, kind: "video", title: list ? "Blender Open Movies (playlist)" : "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film", site: siteOf(url),
          duration: 634, heights: [2160, 1440, 1080, 720, 480, 360], is_playlist: list,
          audio_languages: list ? [] : [{ code: "en", original: true }, { code: "es-419", original: false }, { code: "hi", original: false }, { code: "ta", original: false }],
          sizes: list ? [] : [{ height: 2160, any: 3300 * MB, mp4: 3300 * MB }, { height: 1080, any: 520 * MB, mp4: 410 * MB }, { height: 720, any: 210 * MB, mp4: 190 * MB }], audio_size: 10 * MB, playlist_count: list ? 14 : null, is_live: false };
      }
      if (k === "torrent") return { url, kind: "torrent", title: "debian-12.8.0-amd64-netinst.iso", site: "magnet", filesize: 631 * MB, heights: [] };
      return { url, kind: "file", title: url.split("/").pop(), filename: url.split("/").pop(), site: siteOf(url), filesize: 341 * MB, heights: [] };
    },
    pause: ({ id }) => { const j = find(id); if (j) upd(j, { status: "paused", speed: 0, eta: null }); },
    resume: ({ id }) => { const j = find(id); if (j) upd(j, { status: j.rate ? "active" : "queued" }); },
    retry: ({ id }) => { const j = find(id); if (j) upd(j, { status: "queued", error: null }); },
    remove: ({ id }) => { const i = jobs.findIndex((j) => j.id === id); if (i >= 0) { jobs.splice(i, 1); emit("md-event", { type: "removed", ids: [id] }); } },
    clear_finished: ({ completed, failed }) => {
      const gone = jobs.filter((j) => (completed && j.status === "completed") || (failed && j.status === "failed"));
      gone.forEach((g) => jobs.splice(jobs.indexOf(g), 1));
      emit("md-event", { type: "removed", ids: gone.map((g) => g.id) });
      return gone;
    },
    restore: ({ jobs: back }) => { back.forEach((j) => { jobs.push(j); emit("md-event", { type: "jobs", jobs: [{ ...j }] }); }); },
    pause_all: () => jobs.forEach((j) => ["active", "queued"].includes(j.status) && upd(j, { status: "paused", speed: 0 })),
    resume_all: () => jobs.forEach((j) => j.status === "paused" && upd(j, { status: j.rate ? "active" : "queued" })),
    networks: () => [
      { name: "Ethernet", display_name: "Ethernet", kind: "ethernet", addresses: ["192.168.1.24"], enabled: !load().disabled_networks.includes("Ethernet") },
      { name: "Wi-Fi", display_name: "Wi-Fi", kind: "wifi", addresses: ["192.168.1.31"], enabled: !load().disabled_networks.includes("Wi-Fi") },
    ],
    get_settings: () => load(),
    set_settings: ({ settings }) => {
      try { localStorage.setItem("md-mock-settings", JSON.stringify(settings)); } catch {}
      emit("md-event", { type: "settings", settings });
      return settings;
    },
    update_ytdlp: async () => { await wait(1200); return "yt-dlp 2026.11.20 is up to date"; },
    app_info: () => ({ name: "Master Downloader", version: "3.2.0", data_dir: "C:\\Users\\Sam\\AppData\\Roaming\\Master Downloader", api_port: 47913, extension_dir: "C:\\Users\\Sam\\AppData\\Local\\Master Downloader\\extension", ytdlp: "C:\\Users\\Sam\\AppData\\Local\\Master Downloader\\bin\\yt-dlp.exe", ffmpeg: "C:\\Users\\Sam\\AppData\\Local\\Master Downloader\\bin\\ffmpeg.exe", os: "windows" }),
    refresh_link: async ({ id, url }) => {
      await wait(900);
      if (/other/.test(url)) throw "This is a different file: 12.0 MB instead of 341.0 MB. Your download was left as it was. To get this file too, add the link as a new download.";
      const j = find(id); upd(j, { url, status: "queued", error: null }); return j;
    },
    move_in_queue: ({ ids, to }) => {
      const q = jobs.filter((j) => j.status === "queued").sort((a, b) => (a.queue_order ?? a.created_at) - (b.queue_order ?? b.created_at)), i = q.findIndex((j) => j.id === ids[0]), start = q[0].queue_order ?? q[0].created_at;
      const [j] = q.splice(i, 1); q.splice(to === "next" ? 0 : to === "up" ? i - 1 : i + 1, 0, j);
      q.forEach((x, n) => upd(x, { queue_order: start + n * 0.01 }));
    },
    disk_free: () => (/[?&]full=1/.test(location.search) ? 150 * MB : 214 * 1024 * MB),
    check_update: async () => { await wait(600); return /[?&]new=1/.test(location.search) ? { version: "3.3.0", page: "" } : null; },
    update_notice: () => (/[?&]new=1/.test(location.search) ? { version: "3.3.0", page: "" } : null),
    update_known: () => null, close_update_notice: () => {}, open_release: () => {}, open_referrer: () => {},
    select_files: ({ id, indexes }) => { const j = find(id); if (j) j.torrent = { ...j.torrent, files: j.torrent.files.map((f) => ({ ...f, selected: indexes.includes(f.index) })) }; },
    copied_links: () => [...copied],
    clear_copied_links: () => { copied.length = 0; },
    card_action: async ({ action }) => { await wait(400); return action === "clip" ? "" : "Big Buck Bunny 60fps 4K"; },
    clipboard_links: () => ["https://www.youtube.com/watch?v=aqz-KE-bpKQ", "https://archive.org/details/night_of_the_living_dead"],
  };
  // pages opened in a browser: ?add=<url> &action=clip, ?mode=flash
  if (!window.__TAURI__) {
    const q = new URLSearchParams(location.search);
    impl.take_pending_add = () => [{ urls: q.getAll("add"), action: q.get("action") || "", start_at: +q.get("start_at") || null, title: q.get("title") }];
    impl.card_pending = () => (q.get("mode") === "flash" ? { mode: "flash", title: "Big Buck Bunny 4K.mp4", ok: !q.has("bad"), hold: true } : { mode: "link", url: q.get("url") || "https://www.youtube.com/watch?v=aqz-KE-bpKQ", hold: true });
  }
  // screenshots: ?demo=select (three finished ticked, remove popover open), ?demo=details, ?demo=trash, ?demo=selectmode
  const demo = new URLSearchParams(location.search).get("demo");
  if (demo) for (const ev of ["resize", "blur"]) addEventListener(ev, (e) => e.stopImmediatePropagation(), true); // headless captures resize/blur; keep popovers open
  if (demo) setTimeout(() => {
    const q = (sel) => document.querySelector(sel), done = [...document.querySelectorAll(".dl:not(.run) input[type=checkbox]")];
    if (demo === "select") { [0, 1, 3].forEach((i) => done[i]?.click()); done[0]?.scrollIntoView({ block: "center" }); setTimeout(() => q("#selRemove")?.click(), 100); }
    if (demo === "selectmode") { q("#select")?.click(); }
    if (demo === "details") q(".dl.run [data-main]")?.click();
    if (demo === "details2") q(".dl:not(.run) [data-main]")?.click();
    if (demo === "trash") { const b = document.querySelector(".dl:not(.run) .bt[aria-label=Remove]"); b?.scrollIntoView({ block: "center" }); setTimeout(() => b?.click(), 100); }
    if (demo === "scroll") document.querySelector("#list")?.scrollTo(0, 99999);
  }, 900);
  window.MDMock = {
    active: true,
    has: (cmd) => cmd in impl,
    call: async (cmd, args) => { (window.__MD_CALLS = window.__MD_CALLS || []).push({ cmd, args }); return (await impl[cmd](args || {})) ?? null; }, // null like Tauri
    on: (evt, cb) => (listeners[evt] = listeners[evt] || []).push(cb),
  };
})();
