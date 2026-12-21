#!/usr/bin/env node
// Mock of the Master Downloader local API (docs/API.md) for testing the browser extension
// without the app. Node standard library only.
//
//   node scripts/mock-api.mjs [--port 47913] [--token <hex>] [--quiet]
//
// Implements GET /health, POST /probe, POST /add, POST /open, GET /jobs,
// GET /jobs/{id}, POST /jobs/{id}/pause|resume|retry, DELETE /jobs/{id},
// GET /sites. Jobs "download" in memory with simulated progress.
// Auth follows the spec: extension origins need no token; any other Origin is
// rejected (403); requests without Origin need X-MasterDL-Token.
import http from 'node:http';
import { randomBytes, randomUUID } from 'node:crypto';

const args = process.argv.slice(2);
const arg = (name, fallback) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 && args[i + 1] ? args[i + 1] : fallback;
};
const PORT = Number(arg('port', process.env.MASTERDL_PORT || 47913));
const TOKEN = arg('token', process.env.MASTERDL_TOKEN || randomBytes(32).toString('hex'));
const QUIET = args.includes('--quiet');

const EXTENSION_ORIGIN = /^(chrome-extension|moz-extension|safari-web-extension):\/\//;
const MEDIA_HOSTS = [
  'youtube.com', 'youtu.be', 'instagram.com', 'x.com', 'twitter.com', 'pinterest.com', 'pin.it',
  'facebook.com', 'fb.watch', 'tiktok.com', 'vimeo.com', 'reddit.com', 'twitch.tv', 'dailymotion.com',
];

/** @type {Map<string, any>} */
const jobs = new Map();

function log(...parts) {
  if (!QUIET) console.log(new Date().toISOString().slice(11, 19), ...parts);
}

function hostIsMedia(url) {
  try {
    const h = new URL(url).hostname.replace(/^www\./, '');
    return MEDIA_HOSTS.some((m) => h === m || h.endsWith(`.${m}`));
  } catch {
    return false;
  }
}

function guessKind(req) {
  if (req.kind && req.kind !== 'auto') return req.kind;
  if (/^magnet:/i.test(req.url) || /\.torrent(\?|$)/i.test(req.url)) return 'torrent';
  return hostIsMedia(req.url) ? 'video' : 'file';
}

function nameFromUrl(url) {
  try {
    const u = new URL(url);
    return decodeURIComponent(u.pathname.split('/').filter(Boolean).pop() || u.hostname);
  } catch {
    return 'download';
  }
}

function createJob(req) {
  const kind = guessKind(req);
  const total = Math.round((20 + Math.random() * 480) * 1e6);
  const job = {
    id: randomUUID(),
    url: req.url,
    kind,
    status: req.start === false ? 'paused' : 'queued',
    title: kind === 'video' || kind === 'audio' ? `Mock media from ${new URL(req.url).hostname}` : null,
    filename: req.filename || (kind === 'audio' ? `audio.${req.audio_format || 'm4a'}` : nameFromUrl(req.url)),
    folder: req.folder || '/Users/me/Downloads',
    outputPath: null,
    totalBytes: total,
    downloadedBytes: 0,
    speed: 0,
    eta: null,
    error: null,
    thumbnail: null,
    site: hostIsMedia(req.url) ? new URL(req.url).hostname.replace(/^www\./, '') : null,
    progress: 0,
    peers: kind === 'torrent' ? 0 : null,
    seeds: kind === 'torrent' ? 0 : null,
    networks: {},
    createdAt: new Date().toISOString(),
    // simulation state (not part of the API)
    _rate: (4 + Math.random() * 20) * 1e6,
    _last: Date.now(),
    _queuedUntil: Date.now() + 1200,
    _fail: /fail/i.test(req.url),
    _request: req,
  };
  jobs.set(job.id, job);
  return job;
}

function tick(job) {
  const now = Date.now();
  const dt = (now - job._last) / 1000;
  job._last = now;
  if (job.status === 'queued' && now >= job._queuedUntil) job.status = 'downloading';
  if (job.status !== 'downloading') {
    job.speed = 0;
    job.eta = null;
    return;
  }
  const speed = job._rate * (0.75 + Math.random() * 0.5);
  job.downloadedBytes = Math.min(job.totalBytes, job.downloadedBytes + speed * dt);
  job.speed = speed;
  job.progress = job.downloadedBytes / job.totalBytes;
  job.eta = (job.totalBytes - job.downloadedBytes) / speed;
  job.networks = { en0: { bytes: Math.round(job.downloadedBytes * 0.6), speed: speed * 0.6, streams: 4 },
    en1: { bytes: Math.round(job.downloadedBytes * 0.4), speed: speed * 0.4, streams: 2 } };
  if (job._fail && job.progress > 0.3) {
    job.status = 'failed';
    job.error = 'Mock failure (URL contains "fail")';
    job.speed = 0;
    job.eta = null;
  } else if (job.downloadedBytes >= job.totalBytes) {
    job.status = 'completed';
    job.progress = 1;
    job.speed = 0;
    job.eta = null;
    job.outputPath = `${job.folder}/${job.filename}`;
  }
}

function publicJob(job) {
  tick(job);
  const out = {};
  for (const [k, v] of Object.entries(job)) if (!k.startsWith('_')) out[k] = v;
  return out;
}

function send(res, status, body, origin) {
  const headers = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' };
  if (origin && EXTENSION_ORIGIN.test(origin)) {
    headers['Access-Control-Allow-Origin'] = origin;
    headers.Vary = 'Origin';
  }
  res.writeHead(status, headers);
  res.end(body === null ? '' : JSON.stringify(body));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.setEncoding('utf8');
    req.on('data', (chunk) => {
      data += chunk;
      if (data.length > 1e6) reject(new Error('Body too large'));
    });
    req.on('end', () => {
      if (!data) return resolve({});
      try {
        resolve(JSON.parse(data));
      } catch {
        reject(new Error('Invalid JSON body'));
      }
    });
    req.on('error', reject);
  });
}

function redact(body) {
  const copy = { ...body };
  if (copy.cookies) copy.cookies = `<${String(copy.cookies).split(';').length} cookies>`;
  if (copy.headers) copy.headers = Object.keys(copy.headers);
  return copy;
}

const server = http.createServer(async (req, res) => {
  const origin = req.headers.origin;
  const url = new URL(req.url, `http://127.0.0.1:${PORT}`);
  const path = url.pathname.replace(/\/+$/, '') || '/';

  // Auth / CORS per spec
  if (origin && !EXTENSION_ORIGIN.test(origin)) {
    log(req.method, path, '-> 403 (origin', origin + ')');
    return send(res, 403, { error: 'Forbidden origin' });
  }
  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      'Access-Control-Allow-Origin': origin || '*',
      'Access-Control-Allow-Headers': 'Content-Type, X-MasterDL-Token',
      'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
      'Access-Control-Max-Age': '600',
    });
    return res.end();
  }
  if (!origin && req.headers['x-masterdl-token'] !== TOKEN) {
    log(req.method, path, '-> 401 (missing/bad token)');
    return send(res, 401, { error: 'Missing or invalid X-MasterDL-Token' });
  }

  try {
    let m;
    if (req.method === 'GET' && path === '/health') {
      return send(res, 200, { ok: true, app: 'Master Downloader', version: '1.0.0-mock', networks: 2, tools: { ytdlp: true, ffmpeg: true } }, origin);
    }
    if (req.method === 'GET' && path === '/sites') {
      return send(res, 200, { media_hosts: MEDIA_HOSTS }, origin);
    }
    if (req.method === 'POST' && path === '/probe') {
      const body = await readBody(req);
      if (!body.url) return send(res, 400, { error: 'url is required' }, origin);
      log('PROBE', body.url);
      const media = hostIsMedia(body.url);
      return send(res, 200, {
        kind: media ? 'media' : 'file', url: body.url, title: media ? 'Mock video' : null,
        filename: nameFromUrl(body.url), size: media ? null : 123456789, thumbnail: null,
        duration: media ? 212 : null, site: media ? new URL(body.url).hostname : null,
        qualities: media ? [1080, 720, 480] : [], entries: [], torrentFiles: [], chapters: [],
      }, origin);
    }
    if (req.method === 'POST' && path === '/add') {
      const body = await readBody(req);
      log('ADD', JSON.stringify(redact(body)));
      if (!body.url || typeof body.url !== 'string') return send(res, 400, { error: 'url is required' }, origin);
      if (!/^(https?:\/\/|magnet:\?)/i.test(body.url)) return send(res, 400, { error: 'Unsupported URL' }, origin);
      if (!body.allow_duplicate) {
        const dup = [...jobs.values()].find((j) => j.url === body.url && j._request.kind === body.kind &&
          !['failed', 'canceled'].includes(j.status));
        if (dup) return send(res, 409, { error: 'Already in Master Downloader', job: publicJob(dup) }, origin);
      }
      return send(res, 200, { job: publicJob(createJob(body)) }, origin);
    }
    if (req.method === 'POST' && path === '/open') {
      const body = await readBody(req);
      log('OPEN', JSON.stringify(redact(body)));
      if (!body.url) return send(res, 400, { error: 'url is required' }, origin);
      if (body.action && !['clip', 'options', 'add'].includes(body.action)) {
        return send(res, 400, { error: `Unknown action ${body.action}` }, origin);
      }
      return send(res, 200, { ok: true }, origin);
    }
    if (req.method === 'GET' && path === '/jobs') {
      const status = url.searchParams.get('status');
      const limit = Math.max(1, Math.min(500, Number(url.searchParams.get('limit')) || 50));
      const list = [...jobs.values()].reverse().map(publicJob)
        .filter((j) => !status || j.status === status).slice(0, limit);
      return send(res, 200, { jobs: list }, origin);
    }
    if ((m = path.match(/^\/jobs\/([^/]+)$/))) {
      const job = jobs.get(m[1]);
      if (!job) return send(res, 404, { error: 'No such job' }, origin);
      if (req.method === 'GET') return send(res, 200, { job: publicJob(job) }, origin);
      if (req.method === 'DELETE') {
        jobs.delete(job.id);
        log('DELETE', job.id, url.searchParams.get('delete_files') === '1' ? '(with files)' : '');
        return send(res, 200, { ok: true }, origin);
      }
    }
    if (req.method === 'POST' && (m = path.match(/^\/jobs\/([^/]+)\/(pause|resume|retry)$/))) {
      const job = jobs.get(m[1]);
      if (!job) return send(res, 404, { error: 'No such job' }, origin);
      tick(job);
      if (m[2] === 'pause' && ['queued', 'downloading'].includes(job.status)) job.status = 'paused';
      if (m[2] === 'resume' && job.status === 'paused') job.status = 'downloading';
      if (m[2] === 'retry' && ['failed', 'canceled'].includes(job.status)) {
        Object.assign(job, { status: 'queued', error: null, downloadedBytes: 0, progress: 0, _fail: false, _queuedUntil: Date.now() + 800 });
      }
      job._last = Date.now();
      log(m[2].toUpperCase(), job.id, '->', job.status);
      return send(res, 200, { job: publicJob(job) }, origin);
    }
    return send(res, 404, { error: `No route for ${req.method} ${path}` }, origin);
  } catch (err) {
    return send(res, 400, { error: err.message }, origin);
  }
});

server.on('error', (err) => {
  console.error(err.code === 'EADDRINUSE' ? `Port ${PORT} is already in use (is Master Downloader running?)` : err.message);
  process.exit(1);
});

server.listen(PORT, '127.0.0.1', () => {
  console.log(`Master Downloader mock API on http://127.0.0.1:${PORT}`);
  console.log(`Token for non-extension clients: ${TOKEN}`);
  console.log('URLs containing "fail" fail at 30%. Ctrl+C to stop.');
});
