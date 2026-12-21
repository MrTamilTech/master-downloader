// Main window: one column of downloads grouped by day, rows that open in place, a command bar at the bottom.
// The backend pushes changes at most once a second and only while this window is on screen; nothing here polls.
"use strict";
const jobs = new Map(); // id -> job
const rows = new Map(); // id -> {el, update, key}
const speeds = new Map(); // id -> last speeds, one per update (for the bars)
const netSeen = new Map(); // id -> {at, bytes: {name: n}, speed: {name: n}}
let filter = "all", query = "", settings = null, nets = [], openId = null, order = "";

const FILTERS = [
  ["all", "Everything", () => true],
  ["active", "Not finished", (j) => RUNNING.includes(j.status) || j.status === "seeding"],
  ["completed", "Finished", (j) => j.status === "completed"],
  ["failed", "Failed", (j) => j.status === "failed" || j.status === "canceled"],
  "-",
  ["video", "Videos", (j) => j.kind === "video"],
  ["audio", "Music", (j) => j.kind === "audio"],
  ["torrent", "Torrents", (j) => j.kind === "torrent"],
  ["file", "Files", (j) => j.kind === "file"],
];
const filterOf = (k) => FILTERS.find((f) => f[0] === k);
const isNow = (j) => RUNNING.includes(j.status);
const visible = (j) => filterOf(filter)[2](j) && (!query || [j.title, j.url, j.site].some((s) => s && s.toLowerCase().includes(query)));

// ---------- numbers ----------
function noteProgress(j) {
  if (j.status !== "active") { netSeen.delete(j.id); if (!isNow(j)) speeds.delete(j.id); return; }
  const list = speeds.get(j.id) || [];
  list.push(j.speed || 0);
  if (list.length > 96) list.shift();
  speeds.set(j.id, list);
  if (!j.per_network?.length) return;
  // speed of each network, from how many bytes it added since the last update
  const now = performance.now(), prev = netSeen.get(j.id), bytes = Object.fromEntries(j.per_network);
  if (prev && now - prev.at < 400) return;
  const speed = {};
  if (prev && now - prev.at < 5000) for (const [n, b] of j.per_network) speed[n] = Math.max(0, b - (prev.bytes[n] ?? b)) / ((now - prev.at) / 1000);
  netSeen.set(j.id, { at: now, bytes, speed });
}
const netSpeed = (name) => [...netSeen.values()].reduce((a, n) => a + (n.speed[name] || 0), 0);
const netName = (name) => nets.find((n) => n.name === name)?.display_name || name;

function updateHeader() {
  const all = [...jobs.values()], run = all.filter((j) => j.status === "active");
  const sum = run.reduce((a, j) => a + (j.speed || 0), 0);
  const wait = all.filter((j) => j.status === "queued").length, paused = all.filter((j) => j.status === "paused").length;
  $("#speed").textContent = run.length ? fmtSpeed(sum) || "0 KB/s" : "Nothing running";
  $("#summary").textContent = [run.length && `${run.length} running`, wait && `${wait} waiting`, paused && `${paused} paused`].filter(Boolean).join(", ");
  $("#pauseAll").hidden = !run.length && !wait;
  $("#resumeAll").hidden = !paused;
  $("#clear").hidden = !all.some((j) => ["completed", "failed", "canceled"].includes(j.status));
  const note = $("#note-now");
  if (note) {
    const left = Math.max(0, ...run.map((j) => j.eta || 0));
    note.textContent = left > 0 ? `About ${left < 60 ? fmtLeft(left) : left < 3600 ? Math.ceil(left / 60) + " min" : fmtLeft(left)} left` : "";
  }
  for (const el of $$("[data-net]")) el.textContent = fmtSpeed(netSpeed(el.dataset.net));
}

// ---------- groups ----------
const whenOf = (j) => (isNow(j) ? j.created_at : j.finished_at || j.created_at);
const dayStart = (ms) => new Date(ms).setHours(0, 0, 0, 0);
function dayName(ms) {
  const days = Math.round((dayStart(Date.now()) - dayStart(ms)) / 86400000);
  if (days <= 0) return "Today";
  if (days === 1) return "Yesterday";
  const d = new Date(ms);
  if (days < 7) return d.toLocaleDateString("en", { weekday: "long" });
  return d.toLocaleDateString("en", { day: "numeric", month: "long", year: d.getFullYear() === new Date().getFullYear() ? undefined : "numeric" });
}
function groups() {
  const list = [...jobs.values()].filter(visible).sort((a, b) => whenOf(b) - whenOf(a));
  const now = list.filter(isNow), out = [];
  if (now.length) {
    const rank = { active: 0, queued: 1, paused: 2 };
    // running first; inside each, the oldest on top so rows don't jump when something is added
    now.sort((a, b) => rank[a.status] - rank[b.status] || a.created_at - b.created_at);
    out.push({ title: "Now", id: "note-now", list: now });
  }
  for (const j of list) {
    if (isNow(j)) continue;
    const title = dayName(whenOf(j));
    if (out.at(-1)?.title !== title) out.push({ title, list: [] });
    out.at(-1).list.push(j);
  }
  return out;
}
/** Rebuilds the order of the list; rows themselves are kept. Skipped when nothing moved. */
function layout() {
  const gs = groups();
  const key = JSON.stringify([gs.map((g) => [g.title, g.list.map((j) => [j.id, j.status])]), query && !gs.length ? query : "", filter, jobs.size > 0]);
  if (key !== order) {
    order = key;
    const main = $("#list"), top = main.scrollTop, focus = document.activeElement;
    const nodes = [];
    for (const g of gs) {
      const size = g.list.reduce((a, j) => a + (j.status === "completed" ? j.total || j.downloaded || 0 : 0), 0);
      const bad = g.list.filter((j) => j.status === "failed" || j.status === "canceled").length, ok = g.list.length - bad;
      const note = g.id ? "" : [ok && plural(ok, "file"), size && fmtBytes(size), bad && `${bad} failed`].filter(Boolean).join(", ");
      nodes.push(h("div", { class: "group" }, h("h2", {}, g.title), h("span", { class: "dim", id: g.id }, note)));
      for (const j of g.list) nodes.push(rowFor(j).el);
    }
    if (!gs.length) nodes.push(emptyView());
    main.replaceChildren(...nodes);
    main.scrollTop = top;
    if (focus && focus !== document.activeElement && main.contains(focus)) focus.focus({ preventScroll: true });
  }
  updateHeader();
}
function emptyView() {
  if (jobs.size) {
    return h("div", { id: "empty" }, h("h1", {}, query ? `Nothing matches "${query}"` : "Nothing here"),
      h("p", { class: "dim" }, query ? "To download something new, paste the whole link, starting with https://" : `No downloads under "${filterOf(filter)[1]}".`),
      h("p", { class: "words" }, word("Show everything", () => { setQuery(""); setFilter("all"); })));
  }
  const hk = settings?.hotkey;
  const steps = [
    ["Paste a link here with Ctrl+V and press Enter. You can also drop links and .torrent files on this window."],
    settings?.clipboard_watch && settings?.island && ["Or copy a link in any app. A small card in the corner of the screen offers to download it."],
    hk && [`Press ${hk} in any app to add a link. Press it twice quickly to see your downloads.`],
    ["Add the button to Chrome or Edge to download from the page you are on.", softBtn("Set up the browser button", () => openSettings("browser"))],
  ].filter(Boolean);
  return h("div", { id: "empty" }, h("h1", {}, "No downloads yet"), h("p", { class: "dim" }, "Files, videos, music, playlists and torrents all start with a link."),
    h("ol", { class: "steps" }, steps.map(([say, b], i) => h("li", {}, h("span", { class: "no", "aria-hidden": "true" }, String(i + 1)), h("div", { class: "do" }, h("span", {}, say), b)))));
}

// ---------- rows ----------
function kindOf(j) {
  if (j.request?.clips?.length) return "Clip";
  if (j.request?.playlist_items) return "Playlist";
  return KIND[j.kind] || "File";
}
function doneNote(j) {
  if (j.status === "failed") return "Failed";
  if (j.status === "canceled") return "Canceled";
  if (j.status === "seeding") return "Sharing" + (j.torrent?.upload_speed > 0 ? ", " + fmtSpeed(j.torrent.upload_speed) : "");
  return [kindOf(j), fmtBytes(j.total || j.downloaded)].filter(Boolean).join(", ");
}
function rowFor(j) {
  let r = rows.get(j.id);
  const key = [j.status, openId === j.id, (j.output_paths || []).length].join();
  if (!r) { r = { el: h("div", { class: "row", "data-id": j.id }), key: "" }; rows.set(j.id, r); bindRow(r.el, j.id); }
  if (r.key !== key) {
    const had = r.el.contains(document.activeElement);
    r.key = key;
    build(r, j);
    if (had) $("[data-main]", r.el).focus({ preventScroll: true });
  }
  r.update(j);
  return r;
}
function build(r, j) {
  const open = openId === j.id, when = new Date(whenOf(j));
  const time = h("time", { datetime: when.toISOString(), title: when.toLocaleString() }, when.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }));
  const body = h("div", {}), attrs = { "data-main": "", "aria-expanded": String(open), onclick: () => toggle(j.id) };
  let up;
  if (isNow(j)) {
    const m = markerRow(false, attrs);
    body.append(m.el);
    up = m.update;
  } else {
    const name = h("b", { class: "cut" }), note = h("span", { class: j.status === "failed" ? "bad" : "" });
    const why = h("div", { class: "why pick", hidden: true });
    body.append(h("button", { type: "button", class: "done", ...attrs }, name, note), why);
    up = (x) => {
      name.textContent = x.title || x.url; name.title = name.textContent; note.textContent = doneNote(x);
      why.hidden = !(x.status === "failed" && x.error); why.textContent = x.error || "";
    };
  }
  let more = null;
  if (open) { more = details(j); body.append(more.el); }
  r.el.replaceChildren(time, body);
  r.update = (x) => { up(x); more?.update(x); };
}
function details(j) {
  const live = h("div", {}), words = h("div", { class: "words" }, actionsOf(j).filter((a) => a && a !== "-").map((a) => word(a.label, a.run, a.danger ? "bad" : "")));
  const box = h("div", { class: "more" }, live);
  if (!isNow(j)) {
    const fact = (k, v) => v && [h("dt", {}, k), h("dd", { class: "pick" }, v)];
    live.append(h("dl", { class: "facts" }, [fact("Saved in", j.folder), fact("From", j.url), j.output_paths?.length > 1 && fact("Holds", plural(j.output_paths.length, "file")),
      j.status === "failed" && needsLogin(j.error) && [h("dt", {}, "Try this"), h("dd", {}, word("Download it with the browser button, signed in", () => openSettings("browser")))]].flat()));
    box.append(words);
    return { el: box, update() {} };
  }
  live.className = "live";
  const list = h("div", { class: "nets" }), bars = h("div", { class: "bars", "aria-hidden": "true" }), note = h("div", { class: "barnote" });
  live.append(list, h("div", {}, bars, note));
  const files = j.kind === "torrent" ? torrentFiles(j.id) : null;
  if (files) box.append(files.el);
  box.append(words);
  return {
    el: box,
    update(x) {
      const line = (color, name, sp, bytes) => { const i = h("i"); i.style.background = color; return [i, h("span", { class: "cut", title: name }, name), h("span", { class: "n" }, sp), h("span", { class: "n" }, bytes)]; };
      const per = (x.per_network || []).some((n) => n[1] > 0);
      const seen = netSeen.get(x.id);
      const of = x.total ? `${fmtBytes(x.downloaded)} of ${fmtBytes(x.total)}` : fmtBytes(x.downloaded);
      const extra = [x.phase && !["Downloading", "Paused"].includes(x.phase) ? x.phase : "", per ? of : "", x.torrent ? plural(x.torrent.peers, "peer") : "", x.torrent?.upload_speed > 0 ? `sending ${fmtSpeed(x.torrent.upload_speed)}` : ""].filter(Boolean).join(", ");
      list.replaceChildren(...(per
        ? x.per_network.flatMap(([n, b], i) => (b > 0 ? line(`var(--m${i % 6})`, netName(n), fmtSpeed(seen?.speed[n]), fmtBytes(b)) : []))
        : line("var(--m0)", of || "Nothing yet", fmtSpeed(x.speed), "")), h("span", { class: "all" }, extra));
      const all = speeds.get(x.id) || [], v = squash(all, 24), top = Math.max(...v, 0);
      bars.replaceChildren(...(top > 0 ? v.map((s) => { const b = h("i"); b.style.height = Math.max(2, (s / top) * 100) + "%"; return b; }) : []));
      note.replaceChildren(h("span", {}, top > 0 ? "Peak " + fmtSpeed(Math.max(...all)) : ""), h("span", {}, x.status === "active" ? fmtSpeed(x.speed) : ""));
      files?.update(x);
    },
  };
}
/** The files in a torrent, with a tick for each one to download. */
function torrentFiles(id) {
  const el = h("div", { class: "files", hidden: true });
  let key = "", notes = new Map(), wanted = null; // wanted: what was just chosen, until the engine reports it back
  const send = async (set) => {
    wanted = set;
    if ((await act("select_files", { id, indexes: [...set] })) === undefined) wanted = null;
    key = "";
    const j = jobs.get(id);
    if (j) update(j);
  };
  const update = (j) => {
    const list = j.torrent?.files || [];
    el.hidden = list.length < 2;
    if (el.hidden) return;
    const real = new Set(list.filter((f) => f.selected).map((f) => f.index));
    if (wanted && wanted.size === real.size && [...wanted].every((i) => real.has(i))) wanted = null;
    const sel = wanted || real, can = j.status === "active";
    const now = [list.length, can, [...sel].join()].join("|");
    if (now !== key) {
      key = now;
      const at = $("ul", el)?.scrollTop || 0, had = el.contains(document.activeElement) ? document.activeElement.dataset.i : null;
      notes = new Map();
      const size = list.reduce((a, f) => a + (sel.has(f.index) ? f.size : 0), 0);
      const ul = h("ul", {}, list.map((f) => {
        const n = h("span", { class: "dim" });
        notes.set(f.index, n);
        return h("li", {}, h("label", {}, h("input", { type: "checkbox", "data-i": f.index, checked: sel.has(f.index), disabled: !can, onchange: (e) => {
          const next = new Set(sel);
          e.target.checked ? next.add(f.index) : next.delete(f.index);
          if (!next.size) { e.target.checked = true; toast("Keep at least one file. To stop the torrent, use Pause or Remove from list."); return; }
          send(next);
        } }), h("span", { class: "grow cut", title: f.path }, f.path), n));
      }));
      el.replaceChildren(h("div", { class: "words" }, h("span", { class: "grow" }, can ? `${sel.size} of ${list.length} files, ${fmtBytes(size)}` : "Resume the torrent to change which files it downloads"),
        can && sel.size < list.length && word("Choose all", () => send(new Set(list.map((f) => f.index))))), ul);
      ul.scrollTop = at;
      if (had != null) $(`[data-i="${had}"]`, ul)?.focus({ preventScroll: true });
    }
    for (const f of list) {
      const t = sel.has(f.index) && f.size && f.done ? `${Math.floor((f.done / f.size) * 100)}% of ${fmtBytes(f.size)}` : fmtBytes(f.size);
      const n = notes.get(f.index);
      if (n && n.textContent !== t) n.textContent = t;
    }
  };
  return { el, update };
}
function squash(v, n) {
  if (v.length <= n) return v;
  return Array.from({ length: n }, (_, i) => { const a = Math.floor((i * v.length) / n), b = Math.max(a + 1, Math.floor(((i + 1) * v.length) / n)); return v.slice(a, b).reduce((x, y) => x + y, 0) / (b - a); });
}
const needsLogin = (e) => /sign.?in|log.?in|private|cookie|members.only|confirm your age/i.test(e || "");

function bindRow(el, id) {
  el.addEventListener("contextmenu", (e) => { if (e.target.closest(".pick")) return; e.preventDefault(); showMenu(actionsOf(jobs.get(id)), { x: e.clientX, y: e.clientY }); });
  el.addEventListener("keydown", (e) => {
    if (!e.target.matches("[data-main]")) return;
    if (e.key === "Delete") { e.preventDefault(); removeJob(id); }
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (step) { e.preventDefault(); const all = $$("[data-main]"); all[all.indexOf(e.target) + step]?.focus(); }
    if (e.key === "ContextMenu" || (e.shiftKey && e.key === "F10")) { e.preventDefault(); const r = e.target.getBoundingClientRect(); showMenu(actionsOf(jobs.get(id)), { x: r.left + 20, y: r.bottom }); }
  });
}
function toggle(id) {
  const before = openId;
  openId = openId === id ? null : id;
  for (const x of [before, id]) if (x && jobs.has(x) && rows.has(x)) rowFor(jobs.get(x));
}
async function showJob(id) {
  if (!jobs.has(id)) await reload(); // added while this window got no updates
  const j = jobs.get(id);
  if (!j) return;
  if (!visible(j)) { setQuery(""); setFilter("all"); }
  if (openId !== id) toggle(id);
  rows.get(id)?.el.scrollIntoView({ block: "nearest" });
}

// ---------- actions ----------
const mainPath = (j) => (j.output_paths || [])[0];
async function openFile(j) { try { await call("open_path", { path: mainPath(j) }); } catch { toast("The file can't be opened. It may have been moved or deleted."); } }
async function copy(text, what) { if ((await act("copy_text", { text })) !== undefined) toast(what + " copied", null, 2000); }
function removeJob(id) {
  // keyboard users stay where they were
  const all = $$("[data-main]"), i = all.findIndex((b) => b.closest(".row").dataset.id === id), next = all[i + 1] || all[i - 1];
  act("remove", { id, deleteFiles: false });
  next?.focus();
}
async function binFile(j) {
  const many = (j.output_paths || []).length > 1;
  const yes = await ask(many ? `Move ${j.output_paths.length} files to the Recycle Bin?` : "Move this file to the Recycle Bin?", `${j.title || j.url}\nIt also leaves the list.`, "Move to Recycle Bin");
  if (yes) act("remove", { id: j.id, deleteFiles: true });
}
/** Everything you can do with a download (the words under an open row and the right-click menu). */
function actionsOf(j) {
  const id = j.id, path = mainPath(j), done = j.status === "completed";
  return [
    ["active", "queued", "seeding"].includes(j.status) && { label: "Pause", run: () => act("pause", { id }) },
    j.status === "paused" && { label: "Resume", run: () => act("resume", { id }) },
    (j.status === "failed" || j.status === "canceled") && { label: "Retry", run: () => act("retry", { id }) },
    done && path && { label: "Open", run: () => openFile(j) },
    { label: "Show in folder", run: () => act("reveal_path", { path: path || j.folder }) },
    "-",
    { label: "Copy link", run: () => copy(j.url, "Link") },
    path && { label: "Copy file path", run: () => copy(j.output_paths.join("\n"), "Path") },
    done && { label: "Download again", run: () => act("retry", { id }) },
    "-",
    { label: "Remove from list", run: () => act("remove", { id, deleteFiles: false }) },
    (path || j.downloaded > 0) && { label: "Delete file", danger: true, run: () => binFile(j) },
  ];
}
function clearMenu() {
  const all = [...jobs.values()], n = (...s) => all.filter((j) => s.includes(j.status)).length;
  const run = async (completed, failed) => {
    const gone = (await act("clear_finished", { completed, failed })) || [];
    if (!gone.length) { toast("Nothing to clear", null, 2000); return; }
    removeIds(gone.map((g) => g.id));
    toast(`${plural(gone.length, "download")} cleared from the list. The files stay on disk.`, { label: "Undo", run: () => act("restore", { jobs: gone }) }, 8000);
  };
  const ok = n("completed"), bad = n("failed", "canceled");
  showMenu([
    ok > 0 && { label: "Clear finished", note: ok, run: () => run(true, false) },
    bad > 0 && { label: "Clear failed", note: bad, run: () => run(false, true) },
    ok > 0 && bad > 0 && { label: "Clear finished and failed", note: ok + bad, run: () => run(true, true) },
  ], $("#clear"));
}
function filterMenu() {
  const all = [...jobs.values()];
  showMenu(FILTERS.map((f) => (f === "-" ? f : { label: f[1], note: all.filter(f[2]).length || "", on: f[0] === filter, run: () => setFilter(f[0]) })), $("#show"));
}
function setFilter(k) {
  filter = k;
  $("#show").textContent = "Show: " + filterOf(k)[1].toLowerCase();
  layout();
}
function setQuery(q) { $("#bar").value = q; query = q.trim().toLowerCase(); layout(); }
async function addLinks(urls) {
  if (!urls.length) return false;
  try {
    const added = (await call("add", { req: { urls } })) || [];
    added.forEach((j) => { if (!jobs.has(j.id)) jobs.set(j.id, j); });
    layout();
    toast(`${plural(added.length, "download")} added`, null, 2500);
    return true;
  } catch (e) { toast("Not added. " + e); return false; }
}
const openAdd = (urls) => act("open_add_window", { urls, action: "" });
const openSettings = (section = "") => act("open_settings_window", { section });

// ---------- networks ----------
async function loadNets() { nets = (await call("networks").catch(() => null)) || []; }
async function netsPop() {
  await loadNets();
  const box = h("div", { class: "menu pop", role: "dialog", "aria-label": "Networks" });
  const draw = () => {
    const off = settings?.disabled_networks || [], had = $$("input", box).indexOf(document.activeElement);
    const line = (name, note, net, isOn, set) => h("label", {}, h("span", { class: "grow" }, name, h("small", {}, note)), net && h("span", { class: "dim", "data-net": net }), h("input", { type: "checkbox", class: "switch", checked: isOn, onchange: (e) => set(e.target.checked) }));
    box.replaceChildren(...nets.map((n) => line(n.display_name || n.name, (n.addresses || [])[0] || "", n.name, !off.includes(n.name), (x) => save({ disabled_networks: x ? off.filter((o) => o !== n.name) : [...off, n.name] }))),
      ...(nets.length ? [] : [h("p", { class: "dim" }, "No separate networks found. Downloads use the default network.")]),
      line("Use all networks at once", "Splits big files across every network that is on", null, !!settings?.use_all_networks, (x) => save({ use_all_networks: x })));
    if (had >= 0) $$("input", box)[had]?.focus();
    updateHeader();
  };
  const save = async (patch) => { settings = { ...settings, ...patch }; const s = await act("set_settings", { settings }); if (s) settings = s; draw(); };
  draw();
  // networks come and go (cable, hotspot): looked at again only while this is open
  const t = setInterval(async () => { const was = JSON.stringify(nets); await loadNets(); if (JSON.stringify(nets) !== was) draw(); }, 5000);
  if (showPop(box, $("#nets"), () => clearInterval(t))) $("input", box)?.focus({ focusVisible: false });
  else clearInterval(t);
}

// ---------- events ----------
function forget(id) { jobs.delete(id); rows.delete(id); speeds.delete(id); netSeen.delete(id); if (openId === id) openId = null; }
function removeIds(ids) { ids.forEach(forget); layout(); }
async function reload() {
  const list = (await call("jobs").catch(() => null)) || [];
  const ids = new Set(list.map((j) => j.id));
  [...jobs.keys()].filter((id) => !ids.has(id)).forEach(forget);
  netSeen.clear();
  for (const j of list) { jobs.set(j.id, j); if (rows.has(j.id)) rowFor(j); }
  order = ""; // the day may have changed while we were away
  layout();
}
function wire() {
  $("#pauseAll").onclick = () => act("pause_all");
  $("#resumeAll").onclick = () => act("resume_all");
  $("#clear").onclick = clearMenu;
  $("#folder").onclick = () => act("open_downloads");
  $("#nets").onclick = () => (openPop?.from === $("#nets") ? closePop() : netsPop());
  $("#show").onclick = filterMenu;
  $("#settings").onclick = () => openSettings();
  // Double-click. The first click opens the row and moves things, so the second can land on anything (even "Delete file"):
  // it always belongs to the download that was clicked first.
  let first = null;
  $("#list").addEventListener("click", (e) => {
    if (e.detail < 2) { first = e.target.closest("[data-main]")?.closest(".row").dataset.id; return; }
    const j = jobs.get(first);
    if (!j) return;
    e.preventDefault();
    e.stopPropagation();
    if (e.detail === 2 && j.status === "completed") openFile(j);
  }, true);
  const bar = $("#bar");
  $("#add").onclick = () => { const u = linksIn(bar.value); if (u.length) setQuery(""); openAdd(u); };
  bar.addEventListener("input", () => { query = linksIn(bar.value).length ? "" : bar.value.trim().toLowerCase(); layout(); });
  bar.addEventListener("keydown", async (e) => {
    if (e.key === "Escape" && bar.value) { e.preventDefault(); setQuery(""); return; }
    if (e.key === "ArrowUp" || e.key === "ArrowDown") { e.preventDefault(); $("[data-main]")?.focus(); return; }
    if (e.key !== "Enter") return;
    const urls = linksIn(bar.value);
    if (!urls.length) { if (bar.value.trim() && !$("[data-main]")) toast("That is not a full link. It should start with https:// or magnet:", null, 3500); return; }
    if (await addLinks(urls)) setQuery("");
  });
  addEventListener("keydown", (e) => {
    const k = e.key.toLowerCase(), inField = e.target.closest?.("input:not([type=checkbox]), textarea");
    if (!e.ctrlKey || e.altKey) return;
    if (k === "n") { e.preventDefault(); openAdd([]); }
    else if (k === "f") { e.preventDefault(); bar.focus(); bar.select(); }
    else if (k === ",") { e.preventDefault(); openSettings(); }
    else if (k === "v" && !inField) { e.preventDefault(); bar.focus(); act("clipboard_links").then((u) => { if (u?.length) { setQuery(""); bar.value = u.join(" "); } }); }
  });

  // drops: links as text, .torrent files by content
  const drop = $("#drop");
  let depth = 0;
  const end = () => { depth = 0; drop.hidden = true; };
  addEventListener("dragenter", (e) => { e.preventDefault(); depth++; drop.hidden = false; });
  addEventListener("dragleave", () => { if (--depth <= 0) end(); });
  addEventListener("dragover", (e) => { e.preventDefault(); e.dataTransfer.dropEffect = "copy"; });
  addEventListener("drop", async (e) => {
    e.preventDefault();
    end();
    const files = [...e.dataTransfer.files], tor = files.filter((f) => /\.torrent$/i.test(f.name));
    const urls = linksIn(e.dataTransfer.getData("text/uri-list") || e.dataTransfer.getData("text/plain"));
    for (const f of tor) {
      if (f.size > 20 * 1048576) { toast(`${f.name} is too big for a torrent file.`); continue; }
      const path = await act("save_torrent", { name: f.name, bytes: [...new Uint8Array(await f.arrayBuffer())] });
      if (path) urls.push(path);
    }
    if (urls.length) addLinks(urls);
    else if (!tor.length) toast(files.length ? "Only links and .torrent files can be dropped here." : "There is no link in what you dropped.");
  });
}
async function init() {
  wire();
  on("md-event", (e) => {
    if (!e) return;
    if (e.type === "jobs") {
      for (const j of e.jobs) { jobs.set(j.id, j); noteProgress(j); if (rows.has(j.id)) rowFor(j); }
      layout();
    } else if (e.type === "removed") removeIds(e.ids);
    else if (e.type === "settings") settings = e.settings;
  });
  on("wake", reload);
  on("show-job", showJob);
  settings = await initTheme();
  await loadNets();
  setFilter("all");
  await reload();
  const id = await call("take_pending_show");
  if (id) showJob(id);
}
init();
