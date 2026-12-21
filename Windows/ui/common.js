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

// ---------- marker row ----------
const pctOf = (j) => (j.status === "completed" || j.status === "seeding" ? 1 : j.total ? Math.min(1, j.downloaded / j.total) : 0);
/** Each network's share of the whole file, in order; together they are the progress. */
function strokesOf(j) {
  const p = pctOf(j);
  const net = (j.per_network || []).map((x) => x[1]);
  const sum = net.reduce((a, b) => a + b, 0);
  return sum > 0 ? net.map((b) => (b / sum) * p) : [p];
}
/** "58%   1 min 32 s", "Paused, 35%", "Queued" ... */
function trailOf(j) {
  const pct = j.total ? Math.floor(pctOf(j) * 100) + "%" : "";
  if (j.status === "paused") return pct ? `Paused, ${pct}` : "Paused";
  if (j.status === "queued") return "Waiting";
  if (j.phase && j.phase !== "Downloading" && !(j.speed > 0)) return j.phase;
  if (pct) return [pct, fmtLeft(j.eta)].filter(Boolean).join(", ");
  return [fmtBytes(j.downloaded), fmtSpeed(j.speed)].filter(Boolean).join(", ") || "Starting";
}
function markerRow(compact, attrs) {
  const line = () => { const b = h("b"), s = h("span"); return { el: h("div", { class: "ink" }, b, s), b, s }; };
  const a = line(), c = line();
  const strokes = h("div", { class: "strokes" });
  const over = h("div", { class: "over", "aria-hidden": "true" }, strokes, c.el);
  const el = h("button", { type: "button", class: "mark" + (compact ? " compact" : ""), ...attrs }, a.el, over);
  a.el.setAttribute("aria-hidden", "true");
  const put = (node, text) => { if (node.textContent !== text) node.textContent = text; };
  return {
    el,
    update(j) {
      const name = j.title || j.url, trail = trailOf(j), parts = strokesOf(j);
      for (const l of [a, c]) { put(l.b, name); put(l.s, trail); }
      while (strokes.children.length < parts.length) strokes.append(h("i"));
      while (strokes.children.length > parts.length) strokes.lastChild.remove();
      parts.forEach((p, i) => { strokes.children[i].style.width = (p * 100).toFixed(2) + "%"; strokes.children[i].style.background = `var(--m${i % 6})`; });
      over.style.clipPath = `inset(0 ${(100 - pctOf(j) * 100).toFixed(2)}% 0 0)`;
      el.title = name;
      el.setAttribute("aria-label", `${name}, ${trail}`);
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
