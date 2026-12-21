#!/usr/bin/env node
// Tiny mock of the Master Downloader local API (docs/API.md) for testing the `masterdl` CLI / MCP server
// without the app. Jobs "download" in DURATION_MS; URLs containing "fail" fail.
//
//   node scripts/mock-api-cli.mjs [port]            (env: PORT, TOKEN, DURATION_MS, MASTERDL_HOME)
//   MASTERDL_API=http://127.0.0.1:47999 MASTERDL_TOKEN=testtoken .build/debug/masterdl-cli list
//
// If MASTERDL_HOME is set, an api.json is written there so the CLI can also be tested via MASTERDL_HOME.

import http from "node:http";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const PORT = Number(process.argv[2] || process.env.PORT || 47999);
const TOKEN = process.env.TOKEN || "testtoken";
const DURATION_MS = Number(process.env.DURATION_MS || 3000);
const DOWNLOADS = "/tmp/masterdl-mock-downloads";

const jobs = new Map(); // id -> job (insertion order = oldest first)

function send(res, status, body) {
  const data = JSON.stringify(body);
  res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(data) });
  res.end(data);
}

function readBody(req) {
  return new Promise((resolve) => {
    let s = "";
    req.on("data", (c) => (s += c));
    req.on("end", () => {
      try { resolve(s ? JSON.parse(s) : {}); } catch { resolve(null); }
    });
  });
}

function linkInfo(url) {
  if (url.startsWith("magnet:") || url.endsWith(".torrent")) {
    return { kind: "torrent", url, title: "Ubuntu 24.04 ISO pack", size: 6_000_000_000,
      torrentFiles: [ { index: 0, path: "ubuntu/README.txt", size: 1200 },
                      { index: 1, path: "ubuntu/ubuntu-24.04-desktop-amd64.iso", size: 5_900_000_000 },
                      { index: 2, path: "ubuntu/ubuntu-24.04-server-amd64.iso", size: 99_998_800 } ] };
  }
  if (url.includes("list=")) {
    return { kind: "playlist", url, title: "Mock Playlist", site: "Youtube",
      entries: [1, 2, 3].map((i) => ({ index: i, title: `Track ${i}`, url: `https://youtu.be/track${i}`, duration: 60 * i })) };
  }
  if (/youtu|vimeo/.test(url)) {
    return { kind: "media", url, title: "Big Buck Bunny", filename: "Big Buck Bunny.mp4", site: "Youtube",
      thumbnail: "https://i.ytimg.com/vi/x/hq.jpg", duration: 596, qualities: [2160, 1080, 720, 480],
      chapters: [ { title: "Intro", start: 0, end: 30 }, { title: "The meadow", start: 30, end: 300 }, { title: "Revenge", start: 300, end: 596 } ] };
  }
  const name = decodeURIComponent(url.split("/").pop() || "file.bin");
  return { kind: "file", url, title: name, filename: name, size: 123_456_789 };
}

function makeJob(req, extra = {}) {
  const info = linkInfo(req.url);
  let kind = req.kind && req.kind !== "auto" ? req.kind : (info.kind === "media" || info.kind === "playlist" ? "video" : info.kind);
  if (req.audio_format) kind = "audio";
  const ext = kind === "audio" ? (req.audio_format || "m4a") : kind === "video" ? (req.container && req.container !== "any" ? req.container : "mp4") : "";
  let filename = req.filename || (info.filename || info.title) ;
  if (ext && !req.filename) filename = filename.replace(/\.[a-z0-9]+$/i, "") + (req.clip_start != null || req.clip_end != null ? ` [${req.clip_start ?? 0}-${req.clip_end ?? "end"}]` : "") + "." + ext;
  const job = {
    id: crypto.randomUUID(), url: req.url, kind, status: req.start === false ? "paused" : "downloading",
    title: extra.title || info.title, filename, folder: req.folder || DOWNLOADS, outputPath: null,
    totalBytes: info.size || 50_000_000, downloadedBytes: 0, speed: 0, eta: null, error: null,
    thumbnail: info.thumbnail || null, site: info.site || null, progress: 0,
    peers: kind === "torrent" ? 3 : null, seeds: kind === "torrent" ? 10 : null,
    networks: { en0: { bytes: 0, speed: 0, streams: 4 } },
    createdAt: new Date().toISOString(), source: req.source || "api",
    clip_start: req.clip_start ?? null, clip_end: req.clip_end ?? null, quality: req.quality || "best",
    _base: 0, _startedAt: Date.now(), _fail: /fail/.test(req.url),
  };
  if (job.status === "paused") job._startedAt = null;
  jobs.set(job.id, job);
  return job;
}

function tick(job) {
  if (job.status !== "downloading" || job._startedAt == null) return job;
  const p = Math.min(1, job._base + (Date.now() - job._startedAt) / DURATION_MS);
  if (job._fail && p >= 0.5) {
    Object.assign(job, { status: "failed", error: "HTTP 403 Forbidden (mock)", speed: 0, eta: null, progress: 0.5 });
    return job;
  }
  job.progress = p;
  job.downloadedBytes = Math.round(job.totalBytes * p);
  job.speed = job.totalBytes / (DURATION_MS / 1000);
  job.eta = (1 - p) * DURATION_MS / 1000;
  if (p >= 1) {
    if (job.kind === "torrent") job.status = "seeding";
    else { job.status = "completed"; job.speed = 0; job.eta = null; }
    job.outputPath = path.join(job.folder, job.filename);
  }
  return job;
}

function pub(job) {
  const o = {};
  for (const [k, v] of Object.entries(tick(job))) if (!k.startsWith("_")) o[k] = v;
  return o;
}

const DONE = new Set(["completed", "failed", "canceled"]);

const server = http.createServer(async (req, res) => {
  const u = new URL(req.url, "http://127.0.0.1");
  const p = u.pathname;
  console.error(`[mock] ${req.method} ${u.pathname}${u.search}`);
  if (req.headers["x-masterdl-token"] !== TOKEN) return send(res, 401, { error: "missing or bad token" });

  if (req.method === "GET" && p === "/health")
    return send(res, 200, { ok: true, app: "Master Downloader", version: "1.0.0-mock", networks: 2, tools: { ytdlp: true, ffmpeg: true } });

  if (req.method === "GET" && p === "/networks")
    return send(res, 200, { networks: [
      { name: "en0", displayName: "Wi-Fi", type: "wifi", addresses: ["192.168.1.23", "fe80::1"], enabled: true },
      { name: "en5", displayName: "iPhone USB", type: "cellular", addresses: ["172.20.10.2"], enabled: true },
      { name: "en7", displayName: "Thunderbolt Ethernet", type: "ethernet", addresses: [], enabled: false } ] });

  if (req.method === "POST" && p === "/probe") {
    const b = await readBody(req);
    if (!b || !b.url) return send(res, 400, { error: "url is required" });
    if (/notfound/.test(b.url)) return send(res, 422, { error: "Unsupported URL: no media found" });
    return send(res, 200, linkInfo(b.url));
  }

  if (req.method === "POST" && p === "/add") {
    const b = await readBody(req);
    if (!b || !b.url) return send(res, 400, { error: "url is required" });
    if (!b.allow_duplicate) {
      const dup = [...jobs.values()].find((j) => j.url === b.url && j.status !== "canceled");
      if (dup) return send(res, 409, { error: "This link is already in Master Downloader", job: pub(dup) });
    }
    const info = linkInfo(b.url);
    if (info.kind === "playlist") {
      const items = b.playlist_items || info.entries.map((e) => e.index);
      let first = null;
      for (const i of items) {
        const e = info.entries.find((x) => x.index === i);
        const j = makeJob({ ...b, url: e ? e.url : b.url }, { title: e ? e.title : undefined });
        first ||= j;
      }
      return send(res, 200, { job: pub(first), count: items.length });
    }
    return send(res, 200, { job: pub(makeJob(b)) });
  }

  if (req.method === "GET" && p === "/jobs") {
    let list = [...jobs.values()].reverse().map(pub);
    const st = u.searchParams.get("status");
    if (st) list = list.filter((j) => j.status === st);
    const limit = Number(u.searchParams.get("limit") || 50);
    return send(res, 200, { jobs: list.slice(0, limit) });
  }

  const m = p.match(/^\/jobs\/([^/]+)(?:\/(wait|pause|resume|retry|files))?$/);
  if (m) {
    const job = jobs.get(decodeURIComponent(m[1]));
    if (!job) return send(res, 404, { error: "No such job" });
    const action = m[2];
    if (!action && req.method === "GET") return send(res, 200, { job: pub(job) });
    if (!action && req.method === "DELETE") {
      jobs.delete(job.id);
      return send(res, 200, { ok: true, deleted_files: u.searchParams.get("delete_files") === "1" });
    }
    if (action === "wait" && req.method === "GET") {
      const timeout = Math.min(3600, Number(u.searchParams.get("timeout") || 600)) * 1000;
      const start = Date.now();
      const poll = () => {
        tick(job);
        if (DONE.has(job.status)) return send(res, 200, { job: pub(job), timed_out: false });
        if (Date.now() - start >= timeout) return send(res, 200, { job: pub(job), timed_out: true });
        setTimeout(poll, 100);
      };
      return poll();
    }
    if (req.method === "POST" && action === "pause") {
      tick(job);
      if (job.status === "downloading") { job._base = job.progress; job._startedAt = null; job.status = "paused"; job.speed = 0; }
      return send(res, 200, { job: pub(job) });
    }
    if (req.method === "POST" && action === "resume") {
      if (job.status === "paused") { job.status = "downloading"; job._startedAt = Date.now(); }
      return send(res, 200, { job: pub(job) });
    }
    if (req.method === "POST" && action === "retry") {
      if (job.status === "failed" || job.status === "canceled") {
        Object.assign(job, { status: "downloading", error: null, _base: 0, _startedAt: Date.now(), _fail: false });
      }
      return send(res, 200, { job: pub(job) });
    }
    if (req.method === "POST" && action === "files") {
      const b = await readBody(req);
      if (job.kind !== "torrent") return send(res, 400, { error: "Not a torrent" });
      if (!b || !Array.isArray(b.priorities)) return send(res, 400, { error: "priorities array required" });
      job.filePriorities = b.priorities;
      return send(res, 200, { job: pub(job) });
    }
  }
  return send(res, 404, { error: `No route for ${req.method} ${p}` });
});

server.listen(PORT, "127.0.0.1", () => {
  console.error(`[mock] Master Downloader mock API on http://127.0.0.1:${PORT} token=${TOKEN} duration=${DURATION_MS}ms`);
  if (process.env.MASTERDL_HOME) {
    fs.mkdirSync(process.env.MASTERDL_HOME, { recursive: true });
    fs.writeFileSync(path.join(process.env.MASTERDL_HOME, "api.json"), JSON.stringify({ port: PORT, token: TOKEN, version: "1.0.0" }));
  }
});
