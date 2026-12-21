import { health, listJobs, addJob, getSites, errorMessage } from '../lib/api.js';
import { BUILTIN_MEDIA_HOSTS } from '../lib/urls.js';
import { TYPES, buildItems, collectCandidates, compileRegex, countByType, filterItems } from '../lib/grab.js';
import { getSettings, setSettings } from '../lib/settings.js';
import { OPTION_KEY, fitPlatform, openShortcutsPage, renderShortcuts, shortcutHint, wireCopyBoxes } from '../lib/help.js';

const $ = (id) => document.getElementById(id);
const hasChrome = typeof chrome !== 'undefined' && !!chrome.runtime?.id;

const ui = {
  status: $('status'),
  offline: $('offline'),
  tabIcon: $('tabIcon'),
  tabTitle: $('tabTitle'),
  btnDownload: $('btnDownload'),
  btnClip: $('btnClip'),
  btnMp3: $('btnMp3'),
  actionMsg: $('actionMsg'),
  intercept: $('intercept'),
  interceptHint: $('interceptHint'),
  jobs: $('jobs'),
  jobsEmpty: $('jobsEmpty'),
  jobsNote: $('jobsNote'),
  mainView: $('mainView'),
  btnGrab: $('btnGrab'),
  grabView: $('grabView'),
  grabBack: $('grabBack'),
  grabCount: $('grabCount'),
  grabTypes: $('grabTypes'),
  grabQuery: $('grabQuery'),
  grabRegex: $('grabRegex'),
  grabRegexErr: $('grabRegexErr'),
  grabAll: $('grabAll'),
  grabNone: $('grabNone'),
  grabList: $('grabList'),
  grabEmpty: $('grabEmpty'),
  grabSend: $('grabSend'),
  grabMsg: $('grabMsg'),
};

let online = null;
let version = '';
let lastHealth = 0;
let lastAttempt = 0;
let inFlight = false;
let active = false;
let tab = null;
let tabUsable = false;

// ------------------------------------------------------------------ helpers

function fmtBytes(n) {
  if (!Number.isFinite(n) || n < 0) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  while (n >= 1000 && i < units.length - 1) {
    n /= 1000;
    i++;
  }
  return `${n >= 100 || i === 0 ? Math.round(n) : n.toFixed(1)} ${units[i]}`;
}

function fmtEta(s) {
  if (!Number.isFinite(s) || s <= 0) return '';
  s = Math.round(s);
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.floor(s / 60)} min ${s % 60} s`;
  return `${Math.floor(s / 3600)} h ${Math.floor((s % 3600) / 60)} min`;
}

function jobProgress(job) {
  if (Number.isFinite(job.progress)) return Math.max(0, Math.min(1, job.progress));
  if (job.totalBytes > 0 && job.downloadedBytes >= 0) return Math.min(1, job.downloadedBytes / job.totalBytes);
  return job.status === 'completed' ? 1 : 0;
}

function jobTitle(job) {
  if (job.title) return job.title;
  if (job.filename) return job.filename;
  try {
    const u = new URL(job.url);
    return decodeURIComponent(u.pathname.split('/').filter(Boolean).pop() || u.hostname);
  } catch {
    return job.url || 'Download';
  }
}

const LIVE = ['downloading', 'processing', 'probing', 'queued', 'paused', 'choosing', 'scheduled'];
const KINDS = { video: 'Video', audio: 'Audio', torrent: 'Torrent', file: 'File' };

/** What to show for one job: `right` sits in the marker row, `about` in the line below it. */
function describe(job) {
  const total = job.totalBytes > 0 ? job.totalBytes : 0;
  const done = job.downloadedBytes > 0 ? job.downloadedBytes : 0;
  const sizes = total ? `${fmtBytes(done)} of ${fmtBytes(total)}` : fmtBytes(done || NaN);
  // The app sends progress 0 when the size is unknown.
  const percent = total > 0 || job.progress > 0 ? `${Math.floor(jobProgress(job) * 100 + 1e-6)}%` : '';
  const peers = job.kind === 'torrent' && Number.isFinite(job.peers) ? `${job.peers} ${job.peers === 1 ? 'peer' : 'peers'}` : '';
  const list = (...parts) => parts.filter(Boolean).join(', ');
  switch (job.status) {
    case 'downloading': {
      const speed = job.speed > 0 ? `${fmtBytes(job.speed)}/s` : '';
      return { right: [percent, fmtEta(job.eta)].filter(Boolean).join('   '), about: list(sizes, speed, peers) || 'Starting' };
    }
    case 'completed':
      return { right: total ? fmtBytes(total) : sizes || 'Done', about: list(KINDS[job.kind], job.site) };
    case 'failed':
      return { right: 'Failed', about: job.error || 'Open Master Downloader to try again' };
    case 'paused':
      return { right: 'Paused', about: list(percent, sizes) };
    case 'seeding':
      return { right: 'Sharing', about: list(job.speed > 0 ? `${fmtBytes(job.speed)}/s up` : '', peers) || 'Torrent' };
    case 'processing':
      return { right: 'Finishing', about: sizes };
    case 'probing':
      return { right: 'Reading the link', about: '' };
    case 'choosing':
      return { right: 'Needs you', about: 'Choose what to download in Master Downloader' };
    case 'scheduled':
      return { right: 'Scheduled', about: sizes };
    case 'canceled':
      return { right: 'Canceled', about: '' };
    default:
      return { right: 'Waiting', about: '' };
  }
}

/** Each network's share of the file, biggest first; together they are the progress. */
function strokes(job) {
  const p = LIVE.includes(job.status) ? jobProgress(job) : 0;
  const shares = Object.values(job.networks || {}).map((n) => Number(n?.bytes) || 0).filter((n) => n > 0).sort((a, b) => b - a);
  const sum = shares.reduce((a, b) => a + b, 0);
  return sum > 0 ? shares.map((n) => (n / sum) * p) : [p];
}

// ------------------------------------------------------------------ rendering

function setOnline(state) {
  if (online === state && (state === false || ui.status.dataset.version === version)) return;
  online = state;
  ui.status.dataset.state = state ? 'online' : 'offline';
  ui.status.dataset.version = version;
  ui.status.textContent = state ? (version ? `Connected, version ${version}` : 'Connected') : 'Not running';
  ui.offline.hidden = !!state;
  updateButtons();
  if (!state) {
    ui.jobs.replaceChildren();
    ui.jobsNote.textContent = '';
    ui.jobsEmpty.hidden = false;
    ui.jobsEmpty.textContent = 'Downloads appear here when Master Downloader is open';
  }
}

function updateButtons() {
  const enabled = !!online && tabUsable;
  for (const b of [ui.btnDownload, ui.btnClip, ui.btnMp3]) b.disabled = !enabled;
  ui.btnGrab.disabled = !tabUsable;
  if (!ui.grabView.hidden) updateGrabSend();
}

function node(tag, cls, ...children) {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  n.append(...children);
  return n;
}

/** Same words twice: ink on paper, and dark ink on the marker, clipped to the stroke. */
function buildJob(id) {
  const ink = () => node('div', 'ink', node('b'), node('i'));
  const over = ink();
  over.classList.add('over');
  over.setAttribute('aria-hidden', 'true');
  const li = node('li', 'job', node('div', 'line', ink(), node('div', 'strokes'), over), node('div', 'about'));
  li.dataset.id = id;
  return li;
}

function setText(el, text) {
  if (el.textContent !== text) el.textContent = text;
}

function renderJobs(jobs) {
  const seen = new Set();
  let prev = null;
  for (const job of jobs.slice(0, 8)) {
    const id = String(job.id ?? job.url);
    seen.add(id);
    let li = ui.jobs.querySelector(`li[data-id="${CSS.escape(id)}"]`);
    if (!li) li = buildJob(id);
    const status = job.status || 'queued';
    li.dataset.s = status;
    li.classList.toggle('live', LIVE.includes(status));

    const title = jobTitle(job);
    const { right, about } = describe(job);
    for (const b of li.querySelectorAll('.ink b')) setText(b, title);
    for (const i of li.querySelectorAll('.ink i')) setText(i, right);
    li.firstElementChild.title = title;

    const parts = strokes(job);
    li.style.setProperty('--p', `${(parts.reduce((a, b) => a + b, 0) * 100).toFixed(1)}%`);
    li.querySelector('.strokes').replaceChildren(...parts.map((p, i) => {
      const s = node('span');
      s.style.width = `${(p * 100).toFixed(2)}%`;
      s.style.background = i === 0 ? 'var(--mark)' : `var(--mark-${((i - 1) % 4) + 2})`;
      return s;
    }));

    const aboutEl = li.lastElementChild;
    setText(aboutEl, about);
    aboutEl.title = about;

    // keep server order (newest first)
    const want = prev ? prev.nextSibling : ui.jobs.firstChild;
    if (want !== li) ui.jobs.insertBefore(li, want);
    prev = li;
  }
  for (const li of [...ui.jobs.children]) {
    if (!seen.has(li.dataset.id)) li.remove();
  }
  const running = jobs.filter((j) => j.status === 'downloading');
  const speed = running.reduce((a, j) => a + (j.speed > 0 ? j.speed : 0), 0);
  setText(ui.jobsNote, running.length ? `${running.length} running${speed ? `, ${fmtBytes(speed)}/s` : ''}` : '');
  ui.jobsEmpty.hidden = jobs.length > 0;
  ui.jobsEmpty.textContent = 'No downloads yet';
}

// ------------------------------------------------------------------ polling

async function refresh() {
  if (inFlight || !hasChrome) return;
  // Every second only while something is moving; otherwise every 2 s.
  if (!active && Date.now() - lastAttempt < 1900) return;
  inFlight = true;
  lastAttempt = Date.now();
  try {
    if (!online || Date.now() - lastHealth > 15000) {
      const h = await health();
      version = typeof h.version === 'string' ? h.version : '';
      lastHealth = Date.now();
    }
    let jobs = [];
    try {
      const data = await listJobs(8);
      jobs = Array.isArray(data.jobs) ? data.jobs : [];
    } catch (err) {
      if (err.offline) throw err;
      jobs = [];
    }
    setOnline(true);
    renderJobs(jobs);
    active = jobs.some((j) => ['downloading', 'processing', 'probing'].includes(j.status));
  } catch {
    active = false;
    setOnline(false);
  } finally {
    inFlight = false;
  }
}

// ------------------------------------------------------------------ actions

let msgTimer = 0;

function showMessage(ok, text) {
  ui.actionMsg.className = `msg ${ok ? 'ok' : 'bad'}`;
  ui.actionMsg.textContent = text;
  clearTimeout(msgTimer);
  msgTimer = setTimeout(() => { ui.actionMsg.textContent = ''; }, 4000);
}

async function runTabAction(action, btn) {
  if (!tab) return;
  btn.classList.add('busy');
  try {
    const res = await chrome.runtime.sendMessage({ type: 'masterdl:tabAction', action, tabId: tab.id });
    showMessage(!!res?.ok, res?.message || (res?.ok ? 'Sent to Master Downloader' : "Master Downloader isn't running"));
    if (res?.ok) {
      lastHealth = 0;
      lastAttempt = 0;
      refresh();
    }
  } catch (err) {
    showMessage(false, errorMessage(err));
  } finally {
    btn.classList.remove('busy');
  }
}

// ------------------------------------------------------------------ page grabber

const grab = {
  items: [],
  selected: new Set(),
  type: 'all',
  sending: false,
};
const GRAB_ROWS = 400;

function grabVisible() {
  const { error } = compileRegex(ui.grabRegex.value);
  ui.grabRegexErr.hidden = !error;
  if (error) ui.grabRegexErr.textContent = `This regex doesn't work: ${error}`;
  return filterItems(grab.items, { type: grab.type, query: ui.grabQuery.value, regex: ui.grabRegex.value });
}

function renderGrabChips() {
  const counts = countByType(grab.items);
  ui.grabTypes.replaceChildren(...TYPES.map((t) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.dataset.type = t.id;
    b.setAttribute('aria-pressed', String(grab.type === t.id));
    b.disabled = t.id !== 'all' && counts[t.id] === 0;
    b.append(t.label);
    const n = document.createElement('small');
    n.textContent = counts[t.id];
    b.append(n);
    return b;
  }));
}

function updateGrabSend() {
  const sel = grab.selected.size;
  ui.grabSend.disabled = !online || sel === 0 || grab.sending;
  ui.grabSend.textContent = sel ? `Download ${sel} link${sel === 1 ? '' : 's'}` : 'Download selected';
}

function renderGrab() {
  const visible = grabVisible();
  const frag = document.createDocumentFragment();
  for (const it of visible.slice(0, GRAB_ROWS)) {
    const li = document.createElement('li');
    const label = document.createElement('label');
    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = grab.selected.has(it.url);
    cb.dataset.url = it.url;
    const main = document.createElement('div');
    main.className = 'gi-main';
    const name = document.createElement('div');
    name.className = 'gi-name';
    name.textContent = it.text && it.type !== 'image' ? it.text : it.name;
    name.title = it.url;
    const url = document.createElement('div');
    url.className = 'gi-url';
    url.textContent = it.url;
    main.append(name, url);
    const type = document.createElement('span');
    type.className = 'gi-type';
    type.textContent = it.ext || (it.type === 'other' ? '' : it.type);
    label.append(cb, main, type);
    li.append(label);
    frag.append(li);
  }
  ui.grabList.replaceChildren(frag);
  ui.grabEmpty.hidden = visible.length > 0;
  ui.grabEmpty.textContent = grab.items.length ? 'No links match these filters' : 'No links found on this page';
  ui.grabCount.textContent = `${grab.selected.size} selected, ${visible.length} of ${grab.items.length} shown` +
    (visible.length > GRAB_ROWS ? ` (first ${GRAB_ROWS} listed)` : '');
  updateGrabSend();
}

async function collectPageLinks() {
  const results = await chrome.scripting.executeScript({
    target: { tabId: tab.id, allFrames: true },
    func: collectCandidates,
  });
  const candidates = results.flatMap((r) => (Array.isArray(r.result) ? r.result : []));
  let hosts = BUILTIN_MEDIA_HOSTS;
  try {
    const d = await getSites();
    if (Array.isArray(d.media_hosts) && d.media_hosts.length) hosts = d.media_hosts;
  } catch { /* offline: built-in list */ }
  return buildItems(candidates, hosts);
}

function showGrabMessage(ok, text) {
  ui.grabMsg.className = `msg ${ok ? 'ok' : 'bad'}`;
  ui.grabMsg.textContent = text;
}

async function openGrab() {
  ui.mainView.hidden = true;
  ui.grabView.hidden = false;
  grab.items = [];
  grab.selected.clear();
  grab.type = 'all';
  ui.grabQuery.value = '';
  ui.grabRegex.value = '';
  ui.grabMsg.textContent = '';
  ui.grabEmpty.hidden = false;
  ui.grabEmpty.textContent = 'Looking for links';
  ui.grabList.replaceChildren();
  ui.grabCount.textContent = '';
  updateGrabSend();
  try {
    grab.items = await collectPageLinks();
  } catch (err) {
    ui.grabEmpty.textContent = `Couldn't read this page. Reload it and try again. (${errorMessage(err)})`;
    return;
  }
  renderGrabChips();
  renderGrab();
}

async function sendGrabbed() {
  const urls = [...grab.selected];
  if (!urls.length || grab.sending) return;
  grab.sending = true;
  updateGrabSend();
  let ok = 0, dup = 0, failed = 0, lastError = '';
  let next = 0;
  const worker = async () => {
    while (next < urls.length) {
      const url = urls[next++];
      try {
        await addJob({ url, kind: 'auto', source: 'browser', referrer: tab?.url });
        ok++;
      } catch (err) {
        if (err.status === 409) dup++;
        else { failed++; lastError = errorMessage(err); }
      }
      showGrabMessage(true, `Sending ${ok + dup + failed} of ${urls.length}`);
    }
  };
  await Promise.all(Array.from({ length: Math.min(4, urls.length) }, worker));
  grab.sending = false;
  const parts = [`${ok} added`];
  if (dup) parts.push(`${dup} already in your downloads`);
  if (failed) parts.push(`${failed} failed (${lastError})`);
  showGrabMessage(failed === 0, parts.join(', '));
  if (ok) {
    for (const u of urls) grab.selected.delete(u);
    lastHealth = 0;
    lastAttempt = 0;
    refresh();
  }
  renderGrab();
}

function initGrab() {
  ui.btnGrab.addEventListener('click', openGrab);
  ui.grabBack.addEventListener('click', () => {
    ui.grabView.hidden = true;
    ui.mainView.hidden = false;
  });
  ui.grabTypes.addEventListener('click', (e) => {
    const b = e.target.closest('button[data-type]');
    if (!b || b.disabled) return;
    grab.type = b.dataset.type;
    for (const x of ui.grabTypes.children) x.setAttribute('aria-pressed', String(x === b));
    renderGrab();
  });
  ui.grabQuery.addEventListener('input', renderGrab);
  ui.grabRegex.addEventListener('input', renderGrab);
  ui.grabAll.addEventListener('click', () => {
    for (const it of grabVisible()) grab.selected.add(it.url);
    renderGrab();
  });
  ui.grabNone.addEventListener('click', () => {
    for (const it of grabVisible()) grab.selected.delete(it.url);
    renderGrab();
  });
  ui.grabList.addEventListener('change', (e) => {
    const cb = e.target;
    if (!cb.dataset.url) return;
    if (cb.checked) grab.selected.add(cb.dataset.url);
    else grab.selected.delete(cb.dataset.url);
    ui.grabCount.textContent = ui.grabCount.textContent.replace(/^\d+ selected/, `${grab.selected.size} selected`);
    updateGrabSend();
  });
  ui.grabSend.addEventListener('click', sendGrabbed);
}

// ------------------------------------------------------------------ init

async function init() {
  fitPlatform();
  if (!hasChrome) return; // opened outside the extension (e.g. file preview)

  const s = await getSettings();
  ui.intercept.checked = s.interceptEnabled;
  ui.interceptHint.textContent = `${s.minSizeMB > 0 ? `Files of ${s.minSizeMB} MB or more` : 'All files'} go to Master Downloader. Hold ${OPTION_KEY} as you click to keep one in Chrome.`;
  ui.intercept.addEventListener('change', () => setSettings({ interceptEnabled: ui.intercept.checked }));

  try {
    [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  } catch {
    tab = null;
  }
  tabUsable = !!tab && /^https?:\/\//.test(tab.url || '');
  if (tab) {
    ui.tabTitle.textContent = tab.title || tab.url || 'Current tab';
    ui.tabTitle.title = tab.url || '';
    if (/^https?:|^data:image\//.test(tab.favIconUrl || '')) {
      ui.tabIcon.src = tab.favIconUrl;
      ui.tabIcon.hidden = false;
      ui.tabIcon.addEventListener('error', () => { ui.tabIcon.hidden = true; }, { once: true });
    }
  }
  if (!tabUsable) ui.tabTitle.textContent = 'This page has nothing to download. Open a website first.';

  ui.btnDownload.addEventListener('click', () => runTabAction('download', ui.btnDownload));
  ui.btnClip.addEventListener('click', () => runTabAction('clip', ui.btnClip));
  ui.btnMp3.addEventListener('click', () => runTabAction('mp3', ui.btnMp3));
  for (const id of ['openOptions', 'checkPort']) $(id).addEventListener('click', () => chrome.runtime.openOptionsPage());
  $('openShortcuts').addEventListener('click', openShortcutsPage);
  wireCopyBoxes();
  renderShortcuts($('keys'));
  shortcutHint().then((t) => { $('keyHint').textContent = t; });

  initGrab();
  updateButtons();
  await refresh();
  setInterval(refresh, 1000);
}

init();
