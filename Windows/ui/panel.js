// Tray panel: what is running, what just finished, links you copied. Rust places the window above the tray icon and
// closes it when it loses focus. While it is closed the page is empty and gets no events.
"use strict";
const MAX = 5;
let jobs = new Map(), links = [], open = false, key = "", run = new Map();

function fit() { if (open) call("panel_fit", { height: $("#root").offsetHeight }); }
const hide = () => call("panel_hide");

function draw() {
  if (!open) return;
  const all = [...jobs.values()], rank = { active: 0, queued: 1, paused: 2 };
  const now = all.filter((j) => RUNNING.includes(j.status)).sort((a, b) => rank[a.status] - rank[b.status] || (a.status === "queued" ? (a.queue_order ?? a.created_at) - (b.queue_order ?? b.created_at) : a.created_at - b.created_at));
  const act_ = now.filter((j) => j.status === "active"), speed = act_.reduce((a, j) => a + (j.speed || 0), 0);
  const done = all.filter((j) => j.status === "completed" && j.output_paths?.length && Date.now() - (j.finished_at || 0) < 86400000).sort((a, b) => b.finished_at - a.finished_at).slice(0, 3);
  const waiting = now.length - act_.length;
  $("#speed").textContent = act_.length ? fmtSpeed(speed) || "0 KB/s" : "Nothing running";
  $("#count").textContent = [act_.length && `${act_.length} running`, waiting && `${waiting} waiting`].filter(Boolean).join(", ");
  const b = $("#all"), pause = now.some((j) => j.status !== "paused");
  b.hidden = !now.length;
  b.replaceChildren(icon(pause ? "pause" : "play"), h("span", {}, pause ? "Pause all" : "Resume all"));
  b.onclick = () => act(pause ? "pause_all" : "resume_all");

  const next = JSON.stringify([now.map((j) => [j.id, j.status]), done.map((j) => [j.id, j.title]), links]);
  if (next !== key) {
    key = next;
    const had = document.activeElement?.dataset?.k;
    run = new Map();
    const trash = (j) => btn("red tint", "trash", "", (e) => removeMenu([jobs.get(j.id) || j], e.currentTarget, removeIds), { "aria-label": "Remove", title: "Remove", "aria-haspopup": "menu" });
    const out = now.slice(0, MAX).map((j) => {
      const paused = j.status === "paused", id = j.id;
      const c = jobCard(j, { onMain: () => call("show_main_window", { id }), actions: [
        paused ? btn("green glow", "play", "Resume", () => act("resume", { id })) : btn("amber glow", "pause", "Pause", () => act("pause", { id })),
        trash(j)] });
      run.set(id, c);
      return c.el;
    });
    if (now.length > MAX) out.push(h("div", { class: "more" }, word(`${now.length - MAX} more`, () => call("show_main_window"), "dim")));
    if (done.length) out.push(h("div", { class: "sec" }, h("h2", {}, "Just finished"), h("span", { class: "dim" }, "Click to open")), ...done.map((j) => {
      const c = jobCard(j, { onMain: () => openFile(j), actions: [btn("green tint", "open", "Open", () => openFile(j)), btn("blue tint", "folder", "Show in folder", () => act("reveal_path", { path: j.output_paths[0] })), trash(j)] });
      c.update(j);
      return c.el;
    }));
    if (links.length) out.push(h("div", { class: "sec" }, h("h2", {}, "Copied links"), word("Forget them", async () => { await call("clear_copied_links"); links = []; draw(); }, "dim")), ...links.slice(0, 3).map((u) => h("div", { class: "item" },
      h("button", { type: "button", class: "cut", title: u, "data-k": "opt" + u, onclick: () => call("open_add_window", { urls: [u], action: "" }) }, u.replace(/^https?:\/\/(www\.)?/, "")),
      btn("blue glow", "down", "Get", () => get([u]), { title: "Download this link", "data-k": "get" + u }))));
    if (!out.length) out.push(h("p", { class: "none dim" }, "Paste a link below, or copy one in any app."));
    $("#body").replaceChildren(...out);
    if (had) $$("[data-k]").find((x) => x.dataset.k === had)?.focus();
    fit();
  }
  for (const [id, c] of run) if (jobs.has(id)) c.update(jobs.get(id));
}
function removeIds(ids, deleteFiles) { for (const id of ids) act("remove", { id, deleteFiles }); }
async function openFile(j) { try { await call("open_path", { path: j.output_paths[0] }); } catch { toast("The file can't be opened. It may have been moved or deleted."); } }
async function get(urls) {
  try { await call("add", { req: { urls } }); links = links.filter((l) => !urls.includes(l)); draw(); return true; }
  catch (e) { toast("Not added. " + e); return false; }
}
async function load() {
  open = true;
  key = "";
  const [list, copied] = await Promise.all([call("jobs"), call("copied_links")]);
  jobs = new Map((list || []).map((j) => [j.id, j]));
  links = copied || [];
  draw();
  fit();
  $("#paste").focus();
}
on("panel-open", load);
on("wake", () => { if (open) load(); });
on("panel-hide", () => { open = false; jobs.clear(); run.clear(); $("#body").replaceChildren(); $("#paste").value = ""; });
on("copied", async () => { if (open) { links = (await call("copied_links")) || []; draw(); } });
on("md-event", (e) => {
  if (!open || !e) return;
  if (e.type === "jobs") e.jobs.forEach((j) => jobs.set(j.id, j));
  else if (e.type === "removed") e.ids.forEach((id) => jobs.delete(id));
  else return;
  draw();
});
$("#open").onclick = () => call("show_main_window");
$("#paste").addEventListener("keydown", async (e) => {
  if (e.key !== "Enter") return;
  const urls = linksIn(e.target.value);
  if (!urls.length) { if (e.target.value.trim()) toast("That is not a full link. It should start with https:// or magnet:", null, 3500); return; }
  if (await get(urls)) e.target.value = "";
});
addEventListener("keydown", (e) => { if (e.key === "Escape") hide(); });
(async () => { await initTheme(); await load(); })();
