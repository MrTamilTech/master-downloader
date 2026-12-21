// Shared by every window: backend calls (Tauri or mock), events, formatting, small parts, theme.
// Rule: text from outside (titles, links, errors) only ever becomes a text node or a plain attribute. No innerHTML anywhere.
"use strict";
const T = window.__TAURI__;
const MOCK = window.MDMock && window.MDMock.active ? window.MDMock : null;

/** Call a Rust command. In mock mode manager commands are faked; window/OS commands still reach Rust when it is there. */
async function call(cmd, args = {}) {
  if (MOCK && MOCK.has(cmd)) return MOCK.call(cmd, args);
  if (T) return T.core.invoke(cmd, args);
  return null; // plain browser preview without mock
}
/** Call for a button: a failure is shown, not thrown. */
async function act(cmd, args) {
  try { return await call(cmd, args); } catch (e) { toast(String(e)); return undefined; }
}
/** Listen to a backend event (payload only). Bound to this window: a plain global listener would also get other windows' events. */
function on(evt, cb) {
  if (MOCK) MOCK.on(evt, cb);
  if (T) T.webviewWindow.getCurrentWebviewWindow().listen(evt, (e) => cb(e.payload));
}
function closeWindow() { if (T) T.window.getCurrentWindow().close(); else window.close(); }

// ---------- building pages ----------
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
/** h("div", {class, onclick, title}, "text", node, ...): strings become text nodes. */
function h(tag, attrs, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k === "value" || k === "checked") e[k] = v;
    else e.setAttribute(k === "cls" ? "class" : k, v === true ? "" : v);
  }
  e.append(...kids.flat().filter((x) => x != null && x !== false && x !== ""));
  return e;
}
const word = (text, run, cls = "", attrs = {}) => h("button", { type: "button", class: "word " + cls, onclick: run, ...attrs }, text);
const softBtn = (text, run, attrs = {}) => h("button", { type: "button", class: "soft", onclick: run, ...attrs }, text);

/** Words in a row, one chosen. options: [[value, label]] */
function choice(label, options, value, set) {
  const box = h("div", { class: "choice", role: "radiogroup", "aria-label": label });
  const pick = (v, focus) => {
    for (const b of box.children) {
      const isOn = b.dataset.v === String(v);
      b.setAttribute("aria-checked", isOn);
      b.tabIndex = isOn ? 0 : -1;
      if (isOn && focus) b.focus();
    }
  };
  for (const [v, l] of options) box.append(h("button", { type: "button", role: "radio", "data-v": v, onclick: () => { pick(v); set(v); } }, l));
  box.addEventListener("keydown", (e) => {
    const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (!step) return;
    e.preventDefault();
    const i = options.findIndex(([v]) => String(v) === document.activeElement.dataset.v);
    const v = options[(i + step + options.length) % options.length][0];
    pick(v, true); set(v);
  });
  pick(value);
  return box;
}

// ---------- formatting ----------
function fmtBytes(n) {
  if (n == null || isNaN(n)) return "";
  if (n < 1024) return Math.round(n) + " B";
  const u = ["KB", "MB", "GB", "TB"];
  let i = -1;
  do { n /= 1024; i++; } while (n >= 1024 && i < u.length - 1);
  return n.toFixed(n < 10 ? 2 : n < 100 ? 1 : 0).replace(/\.0+$/, "") + " " + u[i];
}
function fmtSpeed(b) {
  if (!(b > 0)) return "";
  const mb = b / 1048576;
  return mb >= 1024 ? (mb / 1024).toFixed(1) + " GB/s" : mb >= 1 ? mb.toFixed(mb < 100 ? 1 : 0) + " MB/s" : Math.round(b / 1024) + " KB/s";
}
function fmtTime(s) {
  if (s == null || !isFinite(s)) return "";
  s = Math.max(0, Math.round(s));
  const hr = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = s % 60;
  return hr ? `${hr}:${String(m).padStart(2, "0")}:${String(x).padStart(2, "0")}` : `${m}:${String(x).padStart(2, "0")}`;
}
function fmtLeft(s) {
  if (s == null || !isFinite(s) || s <= 0) return "";
  s = Math.round(s);
  if (s < 60) return s + " s";
  if (s < 600) return `${Math.floor(s / 60)} min ${s % 60} s`;
  if (s < 3600) return Math.round(s / 60) + " min";
  if (s < 172800) return `${Math.floor(s / 3600)} h ${Math.floor((s % 3600) / 60)} min`;
  return Math.round(s / 86400) + " days";
}
/** "90", "1:30", "1:02:03" -> seconds; "" -> null; bad -> NaN */
function parseTime(t) {
  t = String(t || "").trim();
  if (!t) return null;
  const p = t.split(":").map((x) => (x.trim() === "" ? NaN : Number(x)));
  if (p.some((x) => isNaN(x) || x < 0) || p.length > 3) return NaN;
  return p.reduce((a, x) => a * 60 + x, 0);
}
function siteOf(url) {
  try { const u = new URL(url); return u.protocol === "magnet:" ? "Magnet link" : u.hostname.replace(/^www\./, ""); } catch { return ""; }
}
const plural = (n, one, many = one + "s") => `${n} ${n === 1 ? one : many}`;
const isLink = (s) => /^(https?:\/\/\S+\.\S+|magnet:\?\S+)$/i.test(s);
const linksIn = (text) => String(text || "").split(/\s+/).filter(isLink);
const KIND = { video: "Video", audio: "Audio", torrent: "Torrent", file: "File" };
const AUDIO = ["mp3", "m4a", "opus", "wav", "flac"];
const RUNNING = ["active", "queued", "paused"];

// ---------- icons and cards ----------
const ring = (x, y, r) => `M${x - r} ${y}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0`;
const ICONS = {
  pause: "M8 5v14M16 5v14", play: "M7 4.5v15l12-7.5z", trash: "M4 7h16M9 7V4h6v3M6.5 7l1 13h9l1-13M10 11v5M14 11v5",
  folder: "M3 6.5h6l2 2.5h10v10H3z", open: "M14 4h6v6M20 4l-9 9M18 14v6H4V6h6", check: "M5 12.5l4.5 4.5L19 7", plus: "M12 5v14M5 12h14",
  link: "M10 14a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-1 1M14 10a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l1-1", net: "M3 9.5a13 13 0 0 1 18 0M6.5 13a8 8 0 0 1 11 0M10 16.5a3 3 0 0 1 4 0",
  gear: "M4 7h9M17 7h3M4 17h3M11 17h9" + ring(15, 7, 2) + ring(9, 17, 2), music: "M9 18V6l10-2v12" + ring(6.5, 18, 2.5) + ring(16.5, 16, 2.5),
  box: "M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9", disc: ring(12, 12, 9) + ring(12, 12, 2.5), doc: "M6 3h8l4 4v14H6zM9 12h6M9 16h6",
  x: "M6 6l12 12M18 6L6 18", down: "M12 4v11M7 11l5 5 5-5M5 20h14", more: "M5 12h.01M12 12h.01M19 12h.01", share: "M12 20V9M7 13l5-5 5 5M5 4h14",
  filter: "M4 6h16M7 12h10M10 18h4", cut: "M8 8l12 11M8 16L20 5" + ring(6, 6, 2.5) + ring(6, 18, 2.5), up: "M12 20V9M7 14l5-5 5 5M5 4h14", spark: "M12 3l2.2 6.8L21 12l-6.8 2.2L12 21l-2.2-6.8L3 12l6.8-2.2z", retry: "M20 12a8 8 0 1 1-2.6-5.9M20 4v5h-5", file: "M6 3h8l4 4v14H6zM14 3v4h4", clear: "M5 7h14M8 7V4h8v3M7 7l1 13h8l1-13M9 12l6 5M15 12l-6 5",
};
const SVGNS = "http://www.w3.org/2000/svg";
/** A small line icon; decorative, so hidden from screen readers. */
function icon(name) {
  const s = document.createElementNS(SVGNS, "svg"), p = document.createElementNS(SVGNS, "path");
  s.setAttribute("viewBox", "0 0 24 24"); s.setAttribute("class", "i"); s.setAttribute("aria-hidden", "true");
  p.setAttribute("d", ICONS[name] || ICONS.file);
  if (name === "more") p.setAttribute("stroke-width", "3.4");
  s.append(p);
  return s;
}
/** A coloured button: cls "amber glow", "green tint", ... Words hide on narrow cards; the label stays for tooltips and screen readers. */
function btn(cls, ic, label, run, attrs = {}) {
  return h("button", { type: "button", class: "bt " + cls + (label ? "" : " ic"), title: label || attrs["aria-label"], "aria-label": label || attrs["aria-label"], onclick: run, ...attrs }, icon(ic), label && h("span", { class: "w" }, label));
}
const EXT = {
  video: "mp4 mkv webm mov avi m4v wmv flv ts", audio: "mp3 m4a opus wav flac aac ogg wma",
  app: "exe msi dmg iso apk pkg deb rpm appimage msix", zip: "zip rar 7z tar gz xz bz2 tgz zst cab",
  doc: "pdf doc docx txt xls xlsx ppt pptx csv epub md rtf odt",
};
/** Colour class from the job kind, else from the file extension. */
function kindClass(j) {
  if (j.kind === "video") return "k-video";
  if (j.kind === "audio") return "k-audio";
  if (j.kind === "torrent") return "k-torrent";
  const name = ((j.output_paths || [])[0] || j.title || j.url || "").split(/[?#]/)[0], ext = (name.match(/\.(\w{1,8})$/) || [])[1]?.toLowerCase();
  const hit = ext && Object.keys(EXT).find((k) => EXT[k].split(" ").includes(ext));
  return hit ? "k-" + hit : "k-other";
}
const KIND_ICON = { "k-video": "play", "k-audio": "music", "k-app": "disc", "k-zip": "box", "k-torrent": "share", "k-doc": "doc", "k-other": "file" };
/** "C:\Users\Sam\Downloads\Apps" -> "Downloads › Apps" */
function shortPath(p) {
  const parts = String(p || "").split(/[\\/]+/).filter(Boolean);
  return parts.slice(-2).join(" › ") || String(p || "");
}
const dirOf = (p) => String(p || "").replace(/[\\/][^\\/]*$/, "");
const pctOf = (j) => (j.status === "completed" || j.status === "seeding" ? 1 : j.total ? Math.min(1, j.downloaded / j.total) : 0);
function kindLabel(j) {
  if (j.request?.clips?.length) return "Clip";
  if (j.request?.playlist_items) return "Playlist";
  return KIND[j.kind] || "File";
}
/**
 * One download as a glass card. o: {actions: [button], onCheck(checked, event), onMain(event), nets(j) -> [{color, name, speed}]}.
 * Returns {el, update(j), ck}. Text from outside only ever becomes text nodes or plain attributes.
 */
function jobCard(j, o) {
  const run = RUNNING.includes(j.status), kc = kindClass(j);
  const ck = h("input", { type: "checkbox", "aria-label": "Select", onchange: (e) => o.onCheck?.(e.target.checked, e) });
  const th = h("div", { class: "th", "aria-hidden": "true" }, icon(KIND_ICON[kc]));
  if (j.thumbnail) th.prepend(h("img", { src: j.thumbnail, alt: "", loading: "lazy", referrerpolicy: "no-referrer", onerror: (e) => e.target.remove() }));
  const nm = h("button", { type: "button", class: "nm", "data-main": "", onclick: o.onMain }), fx = h("span", { class: "fx" });
  const place = (j.status === "completed" && dirOf((j.output_paths || [])[0])) || j.folder;
  const chip = place && h("button", { type: "button", class: "loc", title: place, "aria-label": "Show folder " + place, onclick: () => act("reveal_path", { path: (j.output_paths || [])[0] || place }) }, icon("folder"), h("span", {}, shortPath(place)));
  const mt = h("div", { class: "mt" }, fx, chip);
  const bar = run && h("i"), pc = run && h("div", { class: "pc" });
  const mid = h("div", { class: "mid" }, nm, run && h("div", { class: "bar", "aria-hidden": "true" }, bar), mt);
  const why = h("div", { class: "why pick", hidden: true });
  const main = h("div", { class: "main" }, h("label", { class: "ckw" }, ck, h("span", {}, icon("check"))), th, mid, pc, h("div", { class: "acts" }, o.actions));
  const el = h("div", { class: `dl ${kc} ${run ? "run" : ""} ${j.status === "paused" ? "off" : j.status === "queued" ? "wait" : ""}`, "data-id": j.id }, main, why);
  return {
    el, ck, main: why,
    update(x) {
      const name = x.title || x.url;
      if (nm.textContent !== name) { nm.textContent = name; nm.title = name; }
      const parts = [];
      if (run) {
        const b = x.status === "paused" ? "Paused" : x.status === "queued" ? "Waiting" : x.phase && x.phase !== "Downloading" && !(x.speed > 0) ? x.phase : fmtSpeed(x.speed) || "Starting";
        const of = x.total ? `${fmtBytes(x.downloaded)} of ${fmtBytes(x.total)}` : fmtBytes(x.downloaded);
        parts.push(h("b", {}, b), x.downloaded > 0 && h("span", {}, of), x.status === "active" && fmtLeft(x.eta) && h("span", {}, fmtLeft(x.eta) + " left"));
        for (const n of o.nets?.(x) || []) parts.push(h("span", { class: "net" }, (() => { const i = h("i"); i.style.background = n.color; return i; })(), n.name + (n.speed ? " " + n.speed : "")));
        bar.style.width = (pctOf(x) * 100).toFixed(1) + "%";
        pc.textContent = x.total ? Math.floor(pctOf(x) * 100) + "%" : "";
      } else {
        const bad = x.status === "failed" || x.status === "canceled", when = new Date(x.finished_at || x.created_at);
        const lead = bad ? (x.status === "failed" ? "Failed" : "Canceled") : x.status === "seeding" ? "Sharing" + (x.torrent?.upload_speed > 0 ? ", " + fmtSpeed(x.torrent.upload_speed) : "") : kindLabel(x);
        parts.push(h("b", { class: bad ? "bad" : "" }, lead), !bad && fmtBytes(x.total || x.downloaded) && h("span", {}, fmtBytes(x.total || x.downloaded)), h("span", {}, when.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })));
        why.hidden = !(x.status === "failed" && x.error); why.textContent = x.error || "";
      }
      fx.replaceChildren(...parts.filter(Boolean));
    },
  };
}

// ---------- theme ----------
function applyTheme(theme) {
  if (theme === "light" || theme === "dark") document.documentElement.dataset.theme = theme;
  else delete document.documentElement.dataset.theme;
}
async function initTheme() {
  on("md-event", (e) => { if (e && e.type === "settings") applyTheme(e.settings.theme); });
  const s = await call("get_settings");
  if (s) applyTheme(s.theme);
  return s;
}

// ---------- menus and popovers ----------
let openPop = null;
function closePop() {
  if (!openPop) return;
  const { el, from, done } = openPop;
  openPop = null;
  const inside = el.contains(document.activeElement);
  el.remove();
  from?.setAttribute("aria-expanded", "false");
  if (inside) from?.focus({ preventScroll: true });
  done?.();
}
/** Shows el at a point, or next to a button (above it when there is no room below). */
function showPop(el, at, done) {
  const from = at instanceof Element ? at : null;
  const again = from && openPop?.from === from;
  closePop();
  if (again) return false; // the button closes its own popover
  document.body.append(el);
  const r = el.getBoundingClientRect();
  const b = from?.getBoundingClientRect();
  const x = b ? b.right - r.width : at.x;
  const y = b ? (b.bottom + 6 + r.height < innerHeight ? b.bottom + 6 : b.top - 6 - r.height) : at.y;
  el.style.left = Math.max(8, Math.min(x, innerWidth - r.width - 8)) + "px";
  el.style.top = Math.max(8, Math.min(y, innerHeight - r.height - 8)) + "px";
  from?.setAttribute("aria-expanded", "true");
  openPop = { el, from, done };
  return true;
}
/** items: "-" or {label, run, note, on, danger} */
function showMenu(items, at) {
  const m = h("div", { class: "menu", role: "menu" });
  for (const it of items) {
    if (!it) continue;
    if (it === "-") { if (m.lastChild && m.lastChild.tagName !== "HR") m.append(h("hr")); continue; }
    m.append(h("button", { type: "button", role: it.on == null ? "menuitem" : "menuitemradio", "aria-checked": it.on == null ? null : String(it.on), class: it.danger ? "bad" : "",
      onclick: () => { closePop(); it.run(); } }, h("span", {}, it.label), it.note != null && h("span", { class: "dim" }, String(it.note))));
  }
  m.addEventListener("keydown", (e) => {
    const all = $$("button", m), i = all.indexOf(document.activeElement);
    const to = { ArrowDown: i + 1, ArrowUp: i - 1, Home: 0, End: all.length - 1 }[e.key];
    if (to != null) { e.preventDefault(); all[(to + all.length) % all.length].focus(); }
    if (e.key === "Tab") { e.preventDefault(); closePop(); }
  });
  if (showPop(m, at)) (m.querySelector('[aria-checked="true"]') || m.querySelector("button"))?.focus({ preventScroll: true });
}
addEventListener("mousedown", (e) => { if (openPop && !openPop.el.contains(e.target) && !openPop.from?.contains(e.target)) closePop(); });
addEventListener("keydown", (e) => { if (e.key === "Escape" && openPop) { e.stopImmediatePropagation(); closePop(); } }, true);
addEventListener("blur", () => closePop());
addEventListener("resize", () => closePop());

// ---------- messages ----------
let toastTimer = null;
/** A short message; action = {label, run}. */
function toast(text, action, ms = 6000) {
  $$(".toast").forEach((t) => t.remove());
  clearTimeout(toastTimer);
  const t = h("div", { class: "toast", role: "status" }, h("span", { class: "grow" }, text));
  if (action) t.append(h("button", { type: "button", onclick: () => { t.remove(); action.run(); } }, action.label));
  else if (ms > 3000) t.append(h("button", { type: "button", onclick: () => t.remove() }, "Dismiss"));
  document.body.append(t);
  toastTimer = setTimeout(() => t.remove(), ms);
}

// ---------- help ----------
/** A command or address to copy; the button says "Copied" for a moment. */
function copyBox(text) {
  const b = word("Copy", async () => {
    if ((await act("copy_text", { text })) === undefined) return;
    b.textContent = "Copied";
    setTimeout(() => (b.textContent = "Copy"), 1600);
  });
  return h("div", { class: "copybox" }, h("code", { class: "pick" }, text), b);
}
/** steps: [[text, ...copyBox / button]] */
function howTo(title, steps, attrs = {}) {
  return h("details", { class: "howto", ...attrs }, h("summary", {}, title),
    h("ol", { class: "steps" }, steps.map(([say, ...more], i) => h("li", {}, h("span", { class: "no", "aria-hidden": "true" }, String(i + 1)), h("div", { class: "do" }, h("span", {}, say), more)))));
}

// No browser context menu / reload keys in the app windows.
if (T) {
  addEventListener("contextmenu", (e) => { if (!e.target.closest("input, textarea, .pick")) e.preventDefault(); });
  addEventListener("keydown", (e) => { if (e.key === "F5" || (e.ctrlKey && e.key.toLowerCase() === "r")) e.preventDefault(); });
}

/** What to do about a new version: shown in the main window and in Settings. */
const updateSteps = () => [
  ["Open the release page and download the file that ends in windows-setup.exe.", softBtn("Open the release page", () => act("open_release"))],
  ["Run it. Windows may say it protected your PC, because the app is not signed: click More info, then Run anyway."],
  ["It replaces this version. Your list, settings and unfinished downloads stay."],
];

/** A yes/no question in the window. Esc and the first button mean no. */
function ask(title, text, yes) {
  return new Promise((done) => {
    const d = h("dialog", { class: "ask", "aria-label": title }, h("h2", {}, title), text.split("\n").map((l) => h("p", { class: "dim" }, l)),
      h("div", { class: "askrow" }, softBtn("Keep it", () => d.close("no")), h("button", { type: "button", class: "primary", onclick: () => d.close("yes") }, yes)));
    d.addEventListener("close", () => { d.remove(); done(d.returnValue === "yes"); });
    document.body.append(d);
    d.showModal();
  });
}

// ---------- removing ----------
/** Asks before files go to the Recycle Bin (the backend never deletes for good); then run(ids, true). */
async function binMany(list, run) {
  const one = list.length === 1, n = one ? (list[0].output_paths || []).length : 0;
  const yes = await ask(one ? (n > 1 ? `Move ${n} files to the Recycle Bin?` : "Move this file to the Recycle Bin?") : `Move the files of ${list.length} downloads to the Recycle Bin?`,
    one ? `${list[0].title || list[0].url}\nIt also leaves the list.` : "They also leave the list.", "Move to Recycle Bin");
  if (yes) run(list.map((j) => j.id));
}
/** The small remove popover shared by every card: remove(ids, deleteFiles) does the work. */
function removeMenu(list, from, remove) {
  if (!list.length) return;
  const ids = list.map((j) => j.id);
  const files = list.some((j) => (j.output_paths || []).length && (["completed", "seeding"].includes(j.status) || j.kind !== "file"));
  const loose = list.some((j) => !["completed", "seeding"].includes(j.status));
  const row = (ic, cls, title, note, run) => h("button", { type: "button", role: "menuitem", onclick: () => { closePop(); run(); } }, h("span", { class: "bt ic red " + cls }, icon(ic)), h("span", {}, h("b", {}, title), h("small", {}, note)));
  const box = h("div", { class: "menu rm red", role: "menu", "aria-label": "Remove" },
    row("x", "glow", "Remove from list", loose ? "Finished files stay. Unfinished parts are deleted" : "The files stay in their folders", () => remove(ids, false)),
    files && row("trash", "tint", "Remove and move files to Recycle Bin", "You can restore them from the Recycle Bin", () => binMany(list, (x) => remove(x, true))));
  box.addEventListener("keydown", (e) => {
    const all = $$("button", box), i = all.indexOf(document.activeElement), to = { ArrowDown: i + 1, ArrowUp: i - 1 }[e.key];
    if (to != null) { e.preventDefault(); all[(to + all.length) % all.length].focus(); }
    if (e.key === "Tab") { e.preventDefault(); closePop(); }
  });
  if (showPop(box, from)) $("button", box).focus({ preventScroll: true });
}
