// Master Downloader panel for Premiere Pro (UXP). Talks to the local API of Master Downloader.app.
const BASE = "http://127.0.0.1:47913";
const BIN_NAME = "Master Downloader";
const $ = (id) => document.getElementById(id);

function loadToken() { try { return localStorage.getItem("masterdl.token") || ""; } catch (e) { return ""; } }
function storeToken(t) { try { localStorage.setItem("masterdl.token", t); } catch (e) {} }

function say(text, isError) {
  const el = $("status");
  el.textContent = text;
  el.className = isError ? "err" : "";
}

function refreshTokenState() {
  const has = !!loadToken();
  $("tokenState").textContent = has ? "" : "No token saved yet.";
  $("setup").className = has ? "hidden" : "";
  $("connected").className = has ? "" : "hidden";
}

// The marker and the words on top of it.
function showProgress(pct, text) {
  $("track").className = "";
  $("bar").style.width = pct + "%";
  $("pct").textContent = text;
  $("pctOver").textContent = text;
}

// "90", "1:20", "1:02:03.5" -> seconds, null when empty, NaN when invalid.
function parseTime(text) {
  text = (text || "").trim();
  if (!text) return null;
  let secs = 0;
  const parts = text.split(":");
  for (let i = 0; i < parts.length; i++) {
    const v = parseFloat(parts[i]);
    if (isNaN(v) || v < 0) return NaN;
    secs = secs * 60 + v;
  }
  return secs;
}

async function api(method, path, body) {
  const token = loadToken();
  if (!token) throw new Error("Connect this panel first. The steps are below.");
  let res;
  try {
    res = await fetch(BASE + path, {
      method,
      headers: { "X-MasterDL-Token": token, "Content-Type": "application/json" },
      body: body ? JSON.stringify(body) : undefined,
    });
  } catch (e) {
    throw new Error("Master Downloader isn't running. Open it and try again.");
  }
  let json = {};
  try { json = await res.json(); } catch (e) {}
  if (res.status === 401 || res.status === 403) {
    $("setup").className = "";
    throw new Error("Master Downloader didn't accept the token. Copy it again and save it below.");
  }
  if (!res.ok) throw new Error(json.error || "Master Downloader answered with error " + res.status + ".");
  return json;
}

async function download(request) {
  let job = (await api("POST", "/add", request)).job;
  showProgress(0, "Starting");
  for (;;) {
    const res = await api("GET", "/jobs/" + job.id + "/wait?timeout=2");
    job = res.job;
    if (job.status === "completed") {
      if (!job.outputPath) throw new Error("The download finished but has no file.");
      return job.outputPath;
    }
    if (job.status === "failed" || job.status === "canceled") throw new Error(job.error || (job.status === "canceled" ? "The download was canceled in Master Downloader." : "The download failed. Open Master Downloader to see why."));
    const pct = Math.round((job.progress || 0) * 100);
    showProgress(pct, (job.status === "processing" ? "Finishing " : "Downloading ") + pct + "%");
  }
}

// Find (or create) the "Master Downloader" bin at the root of the project.
async function findOrCreateBin(ppro, project) {
  const root = await project.getRootItem();
  try {
    const items = await root.getItems();
    for (const item of items) {
      if (item.name === BIN_NAME) {
        const folder = ppro.FolderItem.cast(item);
        if (folder) return folder;
      }
    }
    project.lockedAccess(() => {
      project.executeTransaction((ca) => { ca.addAction(root.createBinAction(BIN_NAME, true)); }, "Create bin");
    });
    const after = await root.getItems();
    for (const item of after) {
      if (item.name === BIN_NAME) { const f = ppro.FolderItem.cast(item); if (f) return f; }
    }
  } catch (e) { /* fall back to the project root */ }
  return root;
}

async function importIntoPremiere(path, insert) {
  const ppro = require("premierepro");
  const project = await ppro.Project.getActiveProject();
  if (!project) throw new Error("Open a Premiere Pro project first.");
  const bin = await findOrCreateBin(ppro, project);
  const ok = await project.importFiles([path], true, bin, false);
  if (!ok) throw new Error("Premiere could not import the file.");
  if (insert) {
    const sequence = await project.getActiveSequence();
    if (!sequence) return "Imported, but there is no active sequence to insert into.";
    const items = await bin.getItems();
    const name = path.split("/").pop();
    const clip = items.find((i) => i.name === name);
    if (clip) {
      const clipItem = ppro.ClipProjectItem.cast(clip);
      const editor = ppro.SequenceEditor.getEditor(sequence);
      const time = (await sequence.getPlayerPosition());
      project.lockedAccess(() => {
        project.executeTransaction((ca) => {
          ca.addAction(editor.createInsertProjectItemAction(clipItem, time, 0, 0, false));
        }, "Insert Master Downloader clip");
      });
      return "Imported and inserted into the active sequence.";
    }
  }
  return "Imported into the " + BIN_NAME + " bin.";
}

let busy = false;
async function onGo() {
  if (busy) return;
  const url = $("url").value.trim();
  if (!url) return say("Paste a link first.", true);
  const mode = $("mode").value;
  const start = parseTime($("inpoint").value), end = parseTime($("outpoint").value);
  if (isNaN(start) || isNaN(end)) return say("Write In and Out as seconds or minutes, like 80 or 1:20.", true);
  if (mode === "clip" && start === null && end === null) return say("Enter an In time, an Out time or both.", true);

  const request = { url, source: "api", allow_duplicate: true };
  if (mode === "audio") { request.kind = "audio"; request.audio_format = "wav"; }
  else {
    request.kind = "video"; request.container = "mp4";
    if ($("quality").value) request.quality = $("quality").value;
    if (mode === "clip") { if (start !== null) request.clip_start = start; if (end !== null) request.clip_end = end; }
  }

  busy = true; $("go").disabled = true;
  say("Adding to Master Downloader");
  try {
    const path = await download(request);
    say("Importing");
    say(await importIntoPremiere(path, $("insert").checked));
  } catch (e) {
    say(e.message || String(e), true);
  } finally {
    busy = false; $("go").disabled = false; $("track").className = "hidden";
  }
}

async function onPickToken() {
  try {
    const fs = require("uxp").storage.localFileSystem;
    const file = await fs.getFileForOpening({ types: ["json"] });
    if (!file) return;
    const cfg = JSON.parse(await file.read());
    if (!cfg.token) throw new Error("No token in that file.");
    storeToken(cfg.token);
    say("Token saved from " + file.name + ".");
  } catch (e) {
    say("Couldn't read that file. Choose api.json. (" + (e.message || e) + ")", true);
  }
  refreshTokenState();
}

document.addEventListener("DOMContentLoaded", () => {
  $("go").addEventListener("click", onGo);
  $("saveToken").addEventListener("click", () => {
    const t = $("token").value.trim();
    if (!t) return say("Paste the token first.", true);
    storeToken(t); $("token").value = ""; say("Token saved."); refreshTokenState();
  });
  $("pickToken").addEventListener("click", onPickToken);
  $("changeToken").addEventListener("click", () => { $("setup").className = ""; $("connected").className = "hidden"; });
  $("tokenPath").addEventListener("focus", () => { try { $("tokenPath").select(); } catch (e) {} });
  $("mode").addEventListener("change", () => {
    const m = $("mode").value;
    $("clipRow").style.display = m === "clip" ? "flex" : "none";
    $("quality").disabled = m === "audio";
  });
  $("clipRow").style.display = "none";
  refreshTokenState();
});
