// Main window: one column of downloads grouped by day, rows that open in place, a command bar at the bottom.
// The backend pushes changes at most once a second and only while this window is on screen; nothing here polls.
"use strict";
const jobs = new Map(); // id -> job
const rows = new Map(); // id -> {el, update, key}
const speeds = new Map(); // id -> last speeds, one per update (for the bars)
const netSeen = new Map(); // id -> {at, bytes: {name: n}, speed: {name: n}}
let filter = "all", query = "", settings = null, nets = [], openId = null, order = "";
const sel = new Set(); // ticked downloads
let selMode = false, anchor = null;
const selecting = () => selMode || sel.size > 0;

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
// The line of waiting downloads: when it was added, until someone moves it (engine/queue.rs).
const placeOf = (j) => j.queue_order ?? j.created_at;
/** Which moves would change something for this one: {next, up, down}. */
function movesOf(j) {
  if (j.status !== "queued") return {};
  const at = placeOf(j), others = [...jobs.values()].filter((x) => x.status === "queued" && x.id !== j.id);
  const up = others.some((x) => placeOf(x) < at);
  return { next: up, up, down: others.some((x) => placeOf(x) > at) };
}
const move = (id, to) => act("move_in_queue", { ids: [id], to });
function groups() {
  const list = [...jobs.values()].filter(visible).sort((a, b) => whenOf(b) - whenOf(a));
  const now = list.filter(isNow), out = [];
  if (now.length) {
    const rank = { active: 0, queued: 1, paused: 2 };
    // running first; inside each, the oldest on top so rows don't jump when something is added
    now.sort((a, b) => rank[a.status] - rank[b.status] || (a.status === "queued" ? placeOf(a) - placeOf(b) : a.created_at - b.created_at));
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
      nodes.push(h("div", { class: "group" }, h("h2", {}, g.title), h("span", { class: "dim cut", id: g.id }, note)));
      for (const j of g.list) nodes.push(rowFor(j).el);
    }
    if (!gs.length) nodes.push(emptyView());
    main.replaceChildren(...nodes);
    main.scrollTop = top;
    if (focus && focus !== document.activeElement && main.contains(focus)) focus.focus({ preventScroll: true });
  }
  updateHeader();
  paintSel();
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
function netsOf(x) {
  const seen = netSeen.get(x.id), per = (x.per_network || []).filter((n) => n[1] > 0);
  return per.length > 1 ? per.map(([n], i) => ({ color: `var(--m${i % 6})`, name: netName(n), speed: fmtSpeed(seen?.speed[n]) })) : [];
}
function rowFor(j) {
  let r = rows.get(j.id);
  const key = [j.status, openId === j.id, (j.output_paths || []).length, !!j.thumbnail, j.folder, Object.values(movesOf(j))].join();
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
  const id = j.id, open = openId === id;
  const c = jobCard(j, { actions: cardButtons(j), onMain: (e) => cardClick(e, id), onCheck: (on) => pick(id, on), nets: netsOf });
  $("[data-main]", c.el).setAttribute("aria-expanded", String(open));
  const more = open ? details(j) : null;
  if (more) c.el.append(more.el);
  c.ck.checked = sel.has(id);
  c.el.classList.toggle("sel", sel.has(id));
  r.card = c;
  r.el.replaceChildren(c.el);
  r.update = (x) => { c.update(x); more?.update(x); };
}
/** The visible coloured buttons on a card. */
function cardButtons(j) {
  const id = j.id, path = mainPath(j), done = j.status === "completed", out = [];
  if (["active", "queued"].includes(j.status)) out.push(btn("amber glow", "pause", "Pause", () => act("pause", { id })));
  if (movesOf(j).next) out.push(btn("blue tint", "up", "Start next", () => move(id, "next")));
  if (canRelink(j) && j.status === "failed") out.push(btn("blue tint", "link", "New link", () => newLink(id), { title: "Carry on with a fresh link to the same file" }));
  if (j.status === "seeding") out.push(btn("amber tint", "pause", "Pause", () => act("pause", { id })));
  if (j.status === "paused") out.push(btn("green glow", "play", "Resume", () => act("resume", { id })));
  if (j.status === "failed" || j.status === "canceled") out.push(btn("blue glow", "retry", "Retry", () => act("retry", { id })));
  if (done && path) out.push(btn("green tint", "open", "Open", () => openFile(j)));
  if (done || j.status === "seeding") out.push(btn("blue tint", "folder", "Show", () => act("reveal_path", { path: path || j.folder })));
  out.push(btn("red tint", "trash", "", (e) => removePop([id], e.currentTarget), { "aria-label": "Remove", title: "Remove", "aria-haspopup": "menu" }));
  return out;
}
function cardClick(e, id) {
  if (e.ctrlKey || e.metaKey) { pick(id, !sel.has(id)); return; }
  if (e.shiftKey) { range(id); return; }
  if (selecting()) { pick(id, !sel.has(id)); return; }
  toggle(id);
}
function details(j) {
  const live = h("div", {}), words = h("div", { class: "words" }, actionsOf(j).filter((a) => a && a !== "-").map((a) => btn(a.danger ? "red tint" : a.icon === "pause" ? "amber tint" : "", a.icon || "file", a.label, a.run)));
  const box = h("div", { class: "more" }, live);
  const paths = j.output_paths || [];
  const fact = (k, v, t) => v && [h("dt", { class: "cut", title: t || k }, k), h("dd", { class: "pick" }, v)];
  const places = () => (paths.length ? [...paths.slice(0, 8).map((p) => fact(p.split(/[\\/]/).pop(), dirOf(p), p)), paths.length > 8 && fact("and more", plural(paths.length - 8, "other file"))] : [fact("Saved in", j.folder)]);
  if (!isNow(j)) {
    live.append(h("dl", { class: "facts" }, [...places(), fact("From", j.url),
      j.status === "failed" && needsLogin(j.error) && [h("dt", {}, "Try this"), h("dd", {}, word("Download it with the browser button, signed in", () => openSettings("browser")))]].flat(2).filter(Boolean)));
    box.append(words);
    return { el: box, update() {} };
  }
  live.className = "live";
  const list = h("div", { class: "nets" }), bars = h("div", { class: "bars", "aria-hidden": "true" }), note = h("div", { class: "barnote" });
  live.append(list, h("div", {}, bars, note));
  const files = j.kind === "torrent" ? torrentFiles(j.id) : null;
  if (files) box.append(files.el);
  box.append(h("dl", { class: "facts", style: "margin-top:12px" }, places().flat().filter(Boolean)), words);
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
  // a click on the empty part of a card works like a click on its name
  el.addEventListener("click", (e) => { if (e.target.closest(".main") && !e.target.closest("button, label, input, a")) cardClick(e, id); });
  el.addEventListener("keydown", (e) => {
    if (!e.target.matches("[data-main]")) return;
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
const canRelink = (j) => j.kind === "file" && ["failed", "paused", "queued"].includes(j.status);
/** Gives a stopped download a fresh link to the same file, so it carries on instead of starting over. */
async function newLink(id) {
  const j = jobs.get(id);
  if (!j) return;
  const copied = ((await call("clipboard_links").catch(() => null)) || [])[0];
  const field = h("input", { class: "field", "aria-label": "New link", placeholder: "https://", spellcheck: "false", value: /^https?:/i.test(copied || "") && copied !== j.url ? copied : "", oninput: () => { bad.textContent = ""; go.disabled = !field.value.trim(); } });
  const bad = h("p", { class: "bad pick", role: "alert" });
  const go = h("button", { type: "submit", class: "primary" }, "Carry on");
  const d = h("dialog", { class: "ask calm", "aria-label": "Use a new link" }, h("form", { onsubmit: async (e) => {
    e.preventDefault();
    if (go.disabled) return;
    go.disabled = field.disabled = true; go.textContent = "Checking the file"; bad.textContent = "";
    try {
      const x = await call("refresh_link", { id, url: field.value.trim() });
      d.close();
      toast(x?.downloaded > 0 ? "Same file. The download carries on" : "The download starts with the new link", null, 3000);
    } catch (err) { bad.textContent = String(err); go.disabled = field.disabled = false; go.textContent = "Carry on"; field.focus(); }
  } }, h("h2", {}, "Use a new link"), h("p", { class: "cut", title: j.title }, j.title),
    h("p", { class: "dim" }, "Many sites give links that stop working after a while. Open the page again, copy the new download link and paste it here." + (j.downloaded > 0 ? ` Master Downloader checks that it is the same file and keeps the ${fmtBytes(j.downloaded)} you already have.` : "")),
    /^https?:/i.test(j.request?.referrer || "") && h("div", { class: "words" }, softBtn("Open the page it came from", () => act("open_referrer", { id }), { title: j.request.referrer })),
    field, bad, h("div", { class: "askrow" }, softBtn("Cancel", () => d.close()), go)));
  go.disabled = !field.value;
  d.addEventListener("close", () => d.remove());
  document.body.append(d);
  d.showModal();
  field.focus(); field.select();
}
const mainPath = (j) => (j.output_paths || [])[0];
async function openFile(j) { try { await call("open_path", { path: mainPath(j) }); } catch { toast("The file can't be opened. It may have been moved or deleted."); } }
async function copy(text, what) { if ((await act("copy_text", { text })) !== undefined) toast(what + " copied", null, 2000); }
function removeJob(id) {
  // keyboard users stay where they were
  const all = $$("[data-main]"), i = all.findIndex((b) => b.closest(".row").dataset.id === id), next = all[i + 1] || all[i - 1];
  act("remove", { id, deleteFiles: false });
  next?.focus();
}
/** Take several downloads off the list; the files are only touched when deleteFiles is true (Recycle Bin). */
function removeMany(ids, deleteFiles) {
  for (const id of ids) { sel.delete(id); act("remove", { id, deleteFiles }); }
  paintSel();
}
const binJobs = (list) => binMany(list, (ids) => removeMany(ids, true));
const binFile = (j) => binJobs([j]);
const removePop = (ids, from) => removeMenu(ids.map((id) => jobs.get(id)).filter(Boolean), from, removeMany);

// ---------- selecting ----------
function pick(id, on) {
  on ? sel.add(id) : sel.delete(id);
  anchor = id;
  paintSel();
}
function range(id) {
  const ids = shown(), a = ids.indexOf(anchor), b = ids.indexOf(id);
  if (a < 0 || b < 0) { pick(id, true); return; }
  ids.slice(Math.min(a, b), Math.max(a, b) + 1).forEach((x) => sel.add(x));
  paintSel();
}
const shown = () => $$(".row").map((r) => r.dataset.id).filter((id) => jobs.has(id));
function clearSel() { sel.clear(); selMode = false; anchor = null; paintSel(); }
function paintSel() {
  for (const id of [...sel]) if (!jobs.has(id)) sel.delete(id);
  for (const [id, r] of rows) if (r.card) { const on = sel.has(id); r.card.ck.checked = on; r.card.el.classList.toggle("sel", on); }
  const on = selecting(), list = [...sel].map((id) => jobs.get(id)).filter(Boolean), all = shown();
  $("#normal").hidden = on;
  $("#selbar").hidden = !on;
  dress($("#select"), "check", on ? "Done" : "Select");
  if (!on) return;
  $("#selN").textContent = `${sel.size} selected`;
  $("#selSize").textContent = fmtBytes(list.reduce((a, j) => a + (j.total || j.downloaded || 0), 0));
  const allOn = all.length > 0 && all.every((id) => sel.has(id));
  $("#selAllBox").checked = allOn;
  dress($("#selAll"), null, allOn ? "Select none" : "Select all");
  $("#selOpen").disabled = !list.some((j) => j.status === "completed" && mainPath(j));
  $("#selShow").disabled = !list.some((j) => mainPath(j) || j.folder);
  $("#selRemove").disabled = !sel.size;
  dress($("#selRemove"), "trash", sel.size ? `Remove ${sel.size}` : "Remove");
}
function selectAll() { const all = shown(); all.every((id) => sel.has(id)) ? sel.clear() : all.forEach((id) => sel.add(id)); paintSel(); }
async function openSelected() {
  const list = [...sel].map((id) => jobs.get(id)).filter((j) => j?.status === "completed" && mainPath(j));
  if (list.length > 5 && !(await ask(`Open ${list.length} files?`, "They all open at once.", "Open them"))) return;
  list.forEach(openFile);
}
function showSelected() {
  const paths = new Set([...sel].map((id) => jobs.get(id)).filter(Boolean).map((j) => mainPath(j) || j.folder).filter(Boolean));
  [...paths].slice(0, 8).forEach((path) => act("reveal_path", { path }));
}
/** Icon and words inside a header or dock button; the words hide on narrow windows, the label stays as tooltip and aria-label. */
function dress(el, ic, label) {
  if (el.dataset.label === label && el.dataset.ic === String(ic)) return;
  el.dataset.label = label; el.dataset.ic = String(ic);
  el.replaceChildren(...[ic && icon(ic), h("span", { class: "w" }, label)].filter(Boolean));
  el.setAttribute("aria-label", label);
  if (!el.dataset.tipset && el.title) el.dataset.tipset = "1";
  if (!el.dataset.tipset) el.title = label;
}
/** Everything you can do with a download (the words under an open row and the right-click menu). */
function actionsOf(j) {
  const id = j.id, path = mainPath(j), done = j.status === "completed";
  return [
    ["active", "queued", "seeding"].includes(j.status) && { icon: "pause", label: "Pause", run: () => act("pause", { id }) },
    j.status === "paused" && { icon: "play", label: "Resume", run: () => act("resume", { id }) },
    (j.status === "failed" || j.status === "canceled") && { icon: "retry", label: "Retry", run: () => act("retry", { id }) },
    canRelink(j) && { icon: "link", label: "Use a new link", run: () => newLink(id) },
    movesOf(j).next && { icon: "up", label: "Start next", run: () => move(id, "next") },
    movesOf(j).up && { icon: "up", label: "Move up", run: () => move(id, "up") },
    movesOf(j).down && { icon: "down", label: "Move down", run: () => move(id, "down") },
    done && path && { icon: "open", label: "Open", run: () => openFile(j) },
    { icon: "folder", label: "Show in folder", run: () => act("reveal_path", { path: path || j.folder }) },
    "-",
    { icon: "link", label: "Copy link", run: () => copy(j.url, "Link") },
    path && { icon: "file", label: "Copy file path", run: () => copy(j.output_paths.join("\n"), "Path") },
    done && { icon: "down", label: "Download again", run: () => act("retry", { id }) },
    "-",
    { icon: "x", label: "Remove from list", run: () => removeMany([id], false) },
    (path || j.downloaded > 0) && { icon: "trash", label: "Delete file", danger: true, run: () => binFile(j) },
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
  dress($("#show"), "filter", "Show: " + filterOf(k)[1].toLowerCase());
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

// ---------- a new version ----------
/** One line over the list; closed until the version after this one. */
async function news() {
  const r = await call("update_notice").catch(() => null), box = $("#news");
  box.hidden = !r;
  if (!r) return;
  const how = h("ol", { class: "steps", hidden: true }, updateSteps().map(([say, ...more], i) => h("li", {}, h("span", { class: "no", "aria-hidden": "true" }, String(i + 1)), h("div", { class: "do" }, h("span", {}, say), more))));
  const b = btn("blue tint", "down", "How to update", () => { how.hidden = !how.hidden; b.setAttribute("aria-expanded", String(!how.hidden)); }, { "aria-expanded": "false" });
  box.replaceChildren(h("div", { class: "top" }, icon("spark"), h("b", { class: "grow cut" }, `Version ${r.version} is out`), btn("", "open", "What's new", () => act("open_release")), b,
    btn("", "x", "", () => { box.hidden = true; act("close_update_notice"); }, { "aria-label": "Close until the next version" })), how);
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
  dress($("#nets"), "net", "Networks");
  dress($("#pauseAll"), "pause", "Pause all");
  dress($("#resumeAll"), "play", "Resume all");
  dress($("#clear"), "clear", "Clear");
  dress($("#folder"), "folder", "Open folder");
  dress($("#add"), "plus", "Add");
  dress($("#settings"), "gear", "Settings");
  dress($("#selOpen"), "open", "Open");
  dress($("#selShow"), "folder", "Show in folder");
  dress($("#selDone"), "x", "Done");
  $("#select").onclick = () => { if (selecting()) clearSel(); else { selMode = true; paintSel(); } };
  $("#selDone").onclick = clearSel;
  $("#selAll").onclick = selectAll;
  $("#selAllBox").onchange = selectAll;
  $("#selOpen").onclick = openSelected;
  $("#selShow").onclick = showSelected;
  $("#selRemove").onclick = (e) => removePop([...sel], e.currentTarget);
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
    if (e.detail < 2) { first = e.target.closest("button:not([data-main]), label, input, .more") ? null : e.target.closest(".row")?.dataset.id; return; }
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
    const typing = e.target.closest?.("input:not([type=checkbox]), textarea, select");
    if (e.key === "Escape" && !e.defaultPrevented && !document.querySelector("dialog[open]") && selecting()) { e.preventDefault(); clearSel(); return; }
    if (e.key === "Delete" && !typing && !e.ctrlKey && !e.altKey) {
      if (sel.size) { e.preventDefault(); removeMany([...sel], false); }
      else if (e.target.matches?.("[data-main]")) { e.preventDefault(); removeJob(e.target.closest(".row").dataset.id); }
      return;
    }
    if (e.ctrlKey && !e.altKey && e.key.toLowerCase() === "a" && !typing) { e.preventDefault(); selMode = true; sel.clear(); shown().forEach((id) => sel.add(id)); paintSel(); return; }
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
  on("update", news);
  on("show-job", showJob);
  settings = await initTheme();
  await loadNets();
  setFilter("all");
  await reload();
  news();
  const id = await call("take_pending_show");
  if (id) showJob(id);
}
init();
