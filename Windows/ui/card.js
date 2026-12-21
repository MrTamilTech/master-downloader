// Corner card: a copied link, or a short message. Rust shows it bottom right without taking focus from your app.
"use strict";
const STAY = { link: 8000, flash: 2600 }, AFTER_HOVER = 2500;
let payload = null, timer = null, over = false, busy = false, settings = null;
const root = $("#root");

function stay(ms) {
  clearTimeout(timer);
  if (!payload || payload.hold || over) return; // hold: test hook
  timer = setTimeout(() => { if (!over && !busy) hide(); }, ms);
  const bar = $(".time");
  bar?.getAnimations().forEach((a) => a.cancel());
  bar?.animate([{ transform: "scaleX(1)" }, { transform: "scaleX(0)" }], { duration: ms, fill: "forwards" });
}
function hide() { payload = null; over = false; clearTimeout(timer); root.replaceChildren(); call("card_hide"); }

function show(p) {
  if (!p) return;
  payload = p; // `over` stays: the pointer may still be on the card
  root.replaceChildren(...(p.mode === "flash" ? flash(p) : link(p.url || "")));
  call("card_fit", { height: root.offsetHeight });
  stay(STAY[p.mode] || STAY.link);
}
const top_ = (label, bad) => h("div", { class: "top" }, h("span", { class: bad ? "bad" : "dim" }, label), word("Dismiss", hide, "dim"));
const bar = () => h("div", { class: "time", "aria-hidden": "true" });

const tile = (cls, ic) => h("div", { class: "th " + cls, "aria-hidden": "true" }, icon(ic));
const head = (t, ...rest) => h("div", { class: "head" }, t, h("div", { class: "mid" }, ...rest));
function flash(p) {
  const bad = p.ok === false;
  return [top_(p.label || (bad ? "Failed" : "Finished"), bad), head(tile(bad ? "red-t" : "k-torrent", bad ? "x" : "check"), h("h1", { class: "cut", title: p.title }, p.title || "")), bar()];
}
/** Something readable from the link itself; nothing is looked up until you ask. */
function nameOf(url) {
  if (url.startsWith("magnet:")) { try { return new URLSearchParams(url.slice(8)).get("dn") || "Torrent"; } catch { return "Torrent"; } }
  try { const last = new URL(url).pathname.split("/").filter(Boolean).pop() || ""; return /\.\w{2,5}$/.test(last) ? decodeURIComponent(last) : siteOf(url); } catch { return siteOf(url) || url; }
}
function link(url) {
  const video = /youtu|vimeo|instagram|tiktok|\/\/(\w+\.)?x\.com|twitter|facebook|fb\.watch|pinterest|pin\.it|twitch|reddit|dailymotion|bilibili|soundcloud/i.test(url);
  const q = settings?.quality, at = video && /^\d+$/.test(q || "") ? ` ${q}p` : "";
  return [top_("Link copied"), head(tile(video ? "k-video" : /^magnet:|\.torrent/i.test(url) ? "k-torrent" : "k-other", video ? "play" : /^magnet:|\.torrent/i.test(url) ? "share" : "down"), h("h1", { class: "cut" }, nameOf(url)), h("p", { class: "dim cut", title: url }, url)),
    h("div", { class: "btns" }, h("button", { type: "button", class: "bt blue glow", onclick: (e) => add("download", e.currentTarget) }, icon("down"), "Download" + at),
      video && btn("", "cut", "Clip", () => { hide(); call("card_action", { action: "clip", url }); }),
      video && btn("", "music", "Audio only", (e) => add("audio", e.currentTarget)),
      btn("", "more", "", () => { hide(); call("open_add_window", { urls: [url], action: "" }); }, { title: "More: quality, folder and more", "aria-label": "More: quality, folder and more" })), bar()];
}
async function add(action, button) {
  const { url, hold } = payload;
  busy = true;
  $$("button", root).forEach((b) => (b.disabled = true));
  button.replaceChildren("Adding");
  let next;
  try { next = { ok: true, label: action === "audio" ? "Audio added" : "Added", title: (await call("card_action", { action, url })) || siteOf(url) }; }
  catch (e) { next = { ok: false, label: "Not added", title: String(e) }; }
  busy = false;
  show({ mode: "flash", hold, ...next });
}
document.documentElement.addEventListener("mouseenter", () => { over = true; clearTimeout(timer); $(".time")?.getAnimations().forEach((a) => a.cancel()); });
document.documentElement.addEventListener("mouseleave", () => { over = false; stay(AFTER_HOVER); });

on("card", show);
on("md-event", (e) => { if (e?.type === "settings") settings = e.settings; });
(async () => {
  settings = await initTheme();
  show(await call("card_pending"));
})();
