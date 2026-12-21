// Add window: links box, a look at each link (manager.probe), video options, clips, folder, start now / add paused.
"use strict";
let settings = null, folder = null, startNow = true, going = false;
const items = new Map(); // url -> {url, info, error, loading, check, asked, opts, el}
const asked = new Map(); // url -> what it was opened with: {action, title, start_at, referrer, cookies}
const BATCH = /\[(\d+)-(\d+)\]/;

const ok = (s) => isLink(s) || /^(?:[a-z]:[\\/]|\\\\|\/).+\.torrent$/i.test(s);
const lines = () => [...new Set($("#links").value.split(/\r?\n/).map((s) => s.trim()).filter(Boolean))];
const isTorrent = (u) => /^magnet:|\.torrent(?:[?#].*)?$/i.test(u);
function batchCount(u) {
  if (!isLink(u) || /^magnet:/i.test(u)) return 0; // brackets in a file name are just a name
  const m = u.match(BATCH);
  return m && +m[2] >= +m[1] ? +m[2] - +m[1] + 1 : 0;
}
const newOpts = () => ({ quality: settings?.quality || "best", audio: false, format: settings?.audio_format || "mp3", clips: [], precise: settings?.precise_cut ?? true, items: "", language: "" });
const isMedia = (info) => info?.kind === "video" || info?.kind === "audio";
/** Clip or Audio only was chosen: it must never turn into a plain download without a word. */
const wants = (it) => it.opts.audio || it.opts.clips.length > 0;
const hasOptions = (it) => !it.loading && ok(it.url) && !isTorrent(it.url) && it.info?.kind !== "torrent" && (isMedia(it.info) || wants(it));
/** Why this link can't be cut into clips, or "". */
function cantCut(it) {
  if (it.info?.is_playlist) return "Clips can't be made from a whole playlist. Open the video you want and add its own link.";
  if (it.info?.is_live) return "A live video can't be cut while it is running. Try again when it has ended.";
  return isTorrent(it.url) ? "Clips can't be made from a torrent. Download it first." : "";
}
/** The clips with a time in them; an empty one means the whole video. */
const clipsOf = (it) => it.opts.clips.map((c) => ({ start: parseTime(c.start) ?? 0, end: parseTime(c.end) })).filter((c) => c.start > 0 || c.end != null);
function applyAsked(it, p) {
  it.asked = p;
  if (p.action === "audio") it.opts.audio = true;
  if (p.action !== "clip") return;
  const start = p.start_at > 0 ? fmtTime(Math.floor(p.start_at)) : "", blank = it.opts.clips.find((c) => !c.start && !c.end);
  if (blank) blank.start = start;
  else if (!it.opts.clips.length || start) it.opts.clips.push({ start, end: "" });
}

function sync() {
  const want = lines();
  for (const u of [...items.keys()]) if (!want.includes(u)) { items.get(u).el.remove(); items.delete(u); }
  const cards = $("#cards");
  want.forEach((u, i) => {
    let it = items.get(u);
    if (!it) {
      it = { url: u, info: null, error: null, loading: false, opts: newOpts(), el: h("section", { class: "card", "aria-label": u }) };
      items.set(u, it);
      if (asked.has(u)) applyAsked(it, asked.get(u));
      if (ok(u) && !batchCount(u)) it.check = probe(it);
      render(it);
    }
    if (cards.children[i] !== it.el) cards.insertBefore(it.el, cards.children[i] || null);
  });
  asked.clear();
  space();
  const n = [...items.values()].filter((it) => ok(it.url)).reduce((a, it) => a + (batchCount(it.url) || 1), 0);
  $("#go").disabled = !n || going;
  $("#go").textContent = going ? "Checking the link" : n > 1 ? `Download ${n}` : "Download";
}
async function probe(it) {
  it.loading = true;
  render(it);
  try { it.info = await call("probe", { url: it.url, referrer: it.asked?.referrer || null, cookies: it.asked?.cookies || null }); it.error = it.info?.error || null; }
  catch (e) { it.error = String(e); }
  it.loading = false;
  if (items.get(it.url) === it) render(it);
}

function render(it) {
  space();
  const { url, info, opts } = it, n = batchCount(url);
  const kind = opts.audio ? "audio" : info?.kind || (isTorrent(url) ? "torrent" : null);
  const note = !ok(url) ? null : n ? `${n} files, numbered ${url.match(BATCH)[1]} to ${url.match(BATCH)[2]}` : it.loading ? "Checking the link" : [
    info?.is_playlist ? "Playlist" + (info.playlist_count ? ` of ${info.playlist_count} videos` : "") : info?.is_live ? "Live now" : KIND[kind],
    info?.duration && fmtTime(info.duration), info?.heights?.length && !opts.audio && `up to ${Math.max(...info.heights)}p`, info?.filesize && fmtBytes(info.filesize), info?.site || siteOf(url),
  ].filter(Boolean).join(", ");
  it.el.replaceChildren(
    h("div", { class: "top" }, h("b", { class: "grow cut", title: url }, (isMedia(info) && info.title) || it.asked?.title || info?.title || info?.filename || (n ? url.replace(/^.*\//, "") : url)), word("Remove", () => removeLine(url), "dim", { "aria-label": "Remove this link" })),
    h("p", { class: "note dim", role: "status" }, note || h("span", { class: "bad" }, "This is not a link, so it is skipped. A link starts with https:// or magnet:")));
  if (it.error && !it.loading) it.el.append(h("p", { class: "note bad" }, it.error), h("p", { class: "note dim" }, wants(it) ? `You can still press Download. Master Downloader then tries to get the ${opts.clips.length ? "clip" : "audio"} anyway.` : "You can still press Download. The link is then tried as a plain file."));
  if (opts.clips.length && cantCut(it) && !it.loading) {
    it.el.append(h("p", { class: "note bad" }, cantCut(it)), h("p", { class: "note" }, word("Download all of it instead", () => { opts.clips = []; render(it); })));
  }
  if (hasOptions(it)) it.el.append(...videoOpts(it));
}

function videoOpts(it) {
  const { opts } = it, info = it.info || {}, out = [];
  const row = h("div", { class: "opts" }, choice("Video or audio", [["video", "Video"], ["audio", "Audio only"]], opts.audio ? "audio" : "video", (v) => { opts.audio = v === "audio"; render(it); $('[aria-checked="true"]', it.el)?.focus(); }));
  if (opts.audio) row.append(choice("Audio format", AUDIO.map((a) => [a, a.toUpperCase()]), opts.format, (v) => (opts.format = v)));
  else {
    const hs = [...new Set(isMedia(info) ? info.heights || [] : [2160, 1440, 1080, 720, 480, 360])].sort((a, b) => b - a);
    const q = h("select", { class: "field", "aria-label": "Quality", onchange: (e) => { opts.quality = e.target.value; space(); } }, new Option("Best quality", "best"), hs.map((x) => new Option(x >= 2160 ? `${x}p (4K)` : x >= 1440 ? `${x}p (2K)` : `${x}p`, String(x))));
    q.value = opts.quality;
    if (q.selectedIndex < 0) {
      // the usual quality is not offered: the next one below it, as the engine does
      const below = hs.find((x) => x <= +opts.quality);
      q.value = opts.quality = below ? String(below) : "best";
    }
    row.append(q);
  }
  const langs = info.audio_languages || [];
  if (langs.length > 1) {
    const l = h("select", { class: "field", "aria-label": "Sound in", title: "Sound in", onchange: (e) => (opts.language = e.target.value) },
      !langs.some((x) => x.original) && new Option("Usual sound", ""), langs.map((x) => new Option(langName(x.code) + (x.original ? " (original)" : ""), x.original ? "" : x.code)));
    l.value = opts.language;
    row.append(l);
  }
  if (info.is_playlist) row.append(h("input", { class: "field items", "aria-label": "Which videos of the playlist", placeholder: `All ${info.playlist_count || ""} videos, or 1-5,8`.replace("  ", " "), value: opts.items, oninput: (e) => (opts.items = e.target.value.replace(/\s/g, "")) }));
  else if (!info.is_live && !opts.clips.length) row.append(word("Only a part of it", () => addClip(it)));
  out.push(row);
  if (opts.clips.length && !cantCut(it)) {
    const box = h("div", { class: "clips" });
    opts.clips.forEach((cl, i) => {
      const bad = h("span", { class: "bad", role: "status" }), check = () => (bad.textContent = clipError(cl, info));
      const field = (k, label, hint) => h("input", { class: "field", "aria-label": `Clip ${i + 1} ${label}`, placeholder: hint, value: cl[k], oninput: (e) => { cl[k] = e.target.value; check(); space(); } });
      box.append(h("div", { class: "clip" }, h("b", {}, `Clip ${i + 1}`), field("start", "start", "0:00"), h("span", { class: "dim" }, "to"), field("end", "end", info.duration ? fmtTime(info.duration) : "the end"),
        word("Remove", () => { opts.clips.splice(i, 1); render(it); }, "dim", { "aria-label": `Remove clip ${i + 1}` }), bad));
      check();
    });
    const cutNote = h("span", { class: "dim small" });
    const tell = () => (cutNote.textContent = opts.precise ? "Starts and ends on the exact frame. A little slower." : "Faster. Can start a few seconds early.");
    box.append(h("div", { class: "opts" }, choice("How to cut", [["fast", "Fast cut"], ["exact", "Exact cut"]], opts.precise ? "exact" : "fast", (v) => { opts.precise = v === "exact"; tell(); }), word("Add clip", () => addClip(it)), cutNote));
    tell();
    out.push(box);
  }
  return out;
}
function addClip(it) {
  it.opts.clips.push({ start: "", end: "" });
  render(it);
  $$(".clip", it.el).at(-1)?.querySelector("input").focus();
}
function clipError(c, info) {
  const a = parseTime(c.start), b = parseTime(c.end);
  if (Number.isNaN(a) || Number.isNaN(b)) return "Write times like 1:30 or 1:02:30";
  if (b != null && b <= (a ?? 0)) return "The end must be after the start";
  if (info?.duration && ((b ?? 0) > info.duration + 1 || (a ?? 0) >= info.duration)) return "That is past the end of the video";
  return "";
}
const names = new Intl.DisplayNames(["en"], { type: "language" });
function langName(code) { try { return names.of(code) || code; } catch { return code; } }

// ---------- room on the disk ----------
let free = null;
async function lookFree() { const f = folder; const n = await call("disk_free", { folder: f }).catch(() => null); if (f === folder) { free = n; space(); } }
/** Bytes a link will take, as far as the site tells. */
function needOf(it) {
  const i = it.info, o = it.opts;
  if (!i || i.is_live || i.is_playlist || clipsOf(it).length) return 0;
  if (!isMedia(i)) return i.filesize || 0;
  if (o.audio) return i.audio_size || 0;
  const all = i.sizes || [], s = all.find((x) => o.quality === "best" || x.height <= +o.quality) || all.at(-1);
  return s ? (settings?.container === "mp4" ? s.mp4 : s.any) : 0;
}
function space() {
  const el = $("#space"), need = [...items.values()].filter((it) => ok(it.url)).reduce((a, it) => a + needOf(it), 0), short = free != null && need > free;
  el.hidden = free == null;
  el.className = short ? "small bad" : "small dim";
  el.textContent = short ? `Not enough space there: this needs about ${fmtBytes(need)} and ${fmtBytes(free)} is free. Choose another folder or free up some space.` : `${fmtBytes(free)} free there${need ? `, this needs about ${fmtBytes(need)}` : ""}`;
}
function removeLine(url) {
  $("#links").value = lines().filter((l) => l !== url).join("\n");
  sync();
  $("#links").focus();
}

const extras = (it) => (it.asked ? { referrer: it.asked.referrer, cookies: it.asked.cookies } : {});
function requestFor(it) {
  const req = { urls: [it.url], start: startNow, folder, ...extras(it) }, { info, opts } = it;
  if (opts.audio) { req.audio_format = opts.format; req.kind = "audio"; }
  else { req.quality = opts.quality; req.kind = "video"; }
  if (opts.language) req.audio_language = opts.language;
  const clips = clipsOf(it);
  if (clips.length) { req.clips = clips; req.precise_cut = opts.precise; }
  if (info?.is_playlist) req.playlist_items = opts.items || "1-" + (info.playlist_count || 9999);
  return req;
}
async function go() {
  if (going || $("#go").disabled) return;
  const all = () => [...items.values()].filter((it) => ok(it.url));
  // Clip or Audio only before the link was checked: wait for it, the choice depends on what the link is
  const early = all().filter((it) => it.loading && wants(it));
  if (early.length) {
    going = true;
    sync();
    await Promise.all(early.map((it) => it.check));
    going = false;
    sync();
    const blank = early.find((it) => items.get(it.url) === it && it.opts.clips.length && !cantCut(it) && !clipsOf(it).length && !it.opts.clips.some((c) => c.start || c.end));
    if (blank) {
      toast("Write where the clip starts and ends, then press Download.");
      $(".clip input", blank.el)?.focus();
      return;
    }
  }
  const ready = all();
  if (!ready.length) return;
  const stuck = ready.find((it) => it.opts.clips.length && cantCut(it));
  if (stuck) { toast(cantCut(stuck)); stuck.el.scrollIntoView({ block: "nearest" }); return; }
  const withOptions = ready.filter(hasOptions);
  for (const it of withOptions) for (const c of it.opts.clips) {
    const a = parseTime(c.start), b = parseTime(c.end);
    if (Number.isNaN(a) || Number.isNaN(b) || (b != null && b <= (a ?? 0))) { toast("Fix the clip times first. Write them like 1:30, with the end after the start."); it.el.scrollIntoView({ block: "nearest" }); return; }
  }
  $("#go").disabled = true;
  const reqs = withOptions.map((it) => [requestFor(it), it.url]);
  const rest = ready.filter((it) => !hasOptions(it));
  const own = (it) => !!(it.asked?.cookies || it.asked?.referrer); // these belong to one link only
  for (const it of rest.filter(own)) reqs.push([{ urls: [it.url], start: startNow, folder, ...extras(it) }, it.url]);
  const plain = rest.filter((it) => !own(it)).map((it) => it.url);
  if (plain.length) reqs.push([{ urls: plain, start: startNow, folder }, ...plain]);
  for (const [req, ...urls] of reqs) {
    try { await call("add", { req }); }
    catch (e) {
      toast("Not added. " + e);
      sync(); // what was added before this one is already gone from the box
      return;
    }
    $("#links").value = lines().filter((l) => !urls.includes(l)).join("\n");
  }
  closeWindow();
}

function showFolder() {
  const base = settings?.download_folder || "Downloads";
  $("#folder").textContent = folder || (settings?.auto_folders ? `${base}, sorted by type` : base);
  $("#folder").title = folder || (settings?.auto_folders ? "Videos, Music, Torrents, Software, Archives, Documents, Images and Other get their own folder" : base);
  $("#auto").hidden = !folder;
  lookFree();
}
function prefill(p) {
  if (!p) return;
  const have = lines(), add = (p.urls || []).filter((u) => !have.includes(u));
  if (add.length) $("#links").value = [...have, ...add].join("\n");
  for (const u of p.urls || []) {
    const it = items.get(u);
    if (!it) { asked.set(u, p); continue; }
    // the same link again with another action: apply it to what is there
    applyAsked(it, p);
    if (it.error && !it.loading && p.cookies) it.check = probe(it); // now with the sign-in
    render(it);
  }
  sync();
}
async function init() {
  settings = await initTheme();
  showFolder();
  let t = null;
  const box = $("#links");
  box.addEventListener("input", (e) => { clearTimeout(t); t = setTimeout(sync, /^insertFrom(Paste|Drop)/.test(e.inputType) ? 50 : 450); });
  $("#pick").onclick = async () => { const f = await act("pick_folder", { start: folder || settings?.download_folder }); if (f) { folder = f; showFolder(); } };
  $("#auto").onclick = () => { folder = null; showFolder(); $("#pick").focus(); };
  $("#start").append(choice("When to start", [["now", "Start now"], ["paused", "Add paused"]], "now", (v) => (startNow = v === "now")));
  $("#cancel").onclick = closeWindow;
  $("#go").onclick = go;
  addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeWindow();
    if (e.ctrlKey && e.key === "Enter") { clearTimeout(t); sync(); go(); }
  });
  on("add-prefill", prefill);
  ((await call("take_pending_add")) || []).forEach(prefill);
  box.focus();
}
init();
