import { health, errorMessage } from '../lib/api.js';
import { DEFAULT_PORT, getSettings, setSettings } from '../lib/settings.js';
import { normalizeHostEntry } from '../lib/urls.js';
import { fitPlatform, openShortcutsPage, renderShortcuts, wireCopyBoxes } from '../lib/help.js';

const $ = (id) => document.getElementById(id);
const hasChrome = typeof chrome !== 'undefined' && !!chrome.runtime?.id;

const ui = {
  port: $('port'),
  test: $('test'),
  testResult: $('testResult'),
  intercept: $('intercept'),
  minSize: $('minSize'),
  pill: $('pill'),
  blocked: $('blocked'),
  saved: $('saved'),
  fix: $('fix'),
};

let savedTimer = 0;

function flashSaved() {
  ui.saved.textContent = 'Saved';
  clearTimeout(savedTimer);
  savedTimer = setTimeout(() => { ui.saved.textContent = ''; }, 1400);
}

async function save(patch) {
  await setSettings(patch);
  flashSaved();
}

function debounce(fn, ms) {
  let t = 0;
  return (...args) => {
    clearTimeout(t);
    t = setTimeout(() => fn(...args), ms);
  };
}

function readPort() {
  const n = Number(ui.port.value);
  return Number.isInteger(n) && n >= 1 && n <= 65535 ? n : null;
}

function parseBlocked(text) {
  const out = [];
  for (const line of text.split(/[\n,]+/)) {
    const host = normalizeHostEntry(line);
    if (host && !out.includes(host)) out.push(host);
  }
  return out;
}

async function testConnection() {
  const port = readPort();
  if (!port) {
    showResult(false, 'Enter a port between 1 and 65535.');
    return;
  }
  ui.test.disabled = true;
  ui.testResult.className = '';
  ui.testResult.textContent = 'Checking';
  try {
    const h = await health({ port, timeout: 2000 });
    const tools = h.tools || {};
    const parts = [`Connected to ${h.app || 'Master Downloader'}${h.version ? ` ${h.version}` : ''}.`];
    if (Number.isFinite(h.networks)) parts.push(`${h.networks} network${h.networks === 1 ? '' : 's'}.`);
    const named = [['ytdlp', 'yt-dlp'], ['ffmpeg', 'ffmpeg']].filter(([key]) => key in tools);
    const ready = named.filter(([key]) => tools[key]).map(([, name]) => name);
    const missing = named.filter(([key]) => !tools[key]).map(([, name]) => name);
    if (ready.length) parts.push(`${ready.join(' and ')} ready.`);
    if (missing.length) parts.push(`${missing.join(' and ')} missing, so some videos won't download.`);
    showResult(true, parts.join(' '));
  } catch (err) {
    showResult(false, err.offline ? `Master Downloader isn't running on port ${port}.` : errorMessage(err));
  } finally {
    ui.test.disabled = false;
  }
}

function showResult(ok, text) {
  ui.testResult.className = ok ? '' : 'bad';
  ui.testResult.textContent = text;
  ui.fix.hidden = ok;
}

async function init() {
  fitPlatform();
  if (!hasChrome) return;
  const s = await getSettings();
  ui.port.value = s.port;
  ui.port.placeholder = String(DEFAULT_PORT);
  ui.intercept.checked = s.interceptEnabled;
  ui.minSize.value = s.minSizeMB;
  ui.pill.checked = s.pillEnabled;
  ui.blocked.value = s.blockedSites.join('\n');
  $('extVersion').textContent = chrome.runtime.getManifest().version;

  ui.port.addEventListener('input', debounce(() => {
    const port = readPort();
    if (port) save({ port });
  }, 400));
  ui.port.addEventListener('change', () => {
    if (!readPort()) ui.port.value = s.port;
  });
  ui.test.addEventListener('click', testConnection);

  ui.intercept.addEventListener('change', () => save({ interceptEnabled: ui.intercept.checked }));
  ui.pill.addEventListener('change', () => save({ pillEnabled: ui.pill.checked }));

  ui.minSize.addEventListener('input', debounce(() => {
    const v = Number(ui.minSize.value);
    if (ui.minSize.value !== '' && Number.isFinite(v) && v >= 0) save({ minSizeMB: v });
  }, 400));

  const saveBlocked = () => save({ blockedSites: parseBlocked(ui.blocked.value) });
  ui.blocked.addEventListener('input', debounce(saveBlocked, 500));
  ui.blocked.addEventListener('blur', async () => {
    const list = parseBlocked(ui.blocked.value);
    ui.blocked.value = list.join('\n');
    await save({ blockedSites: list });
  });

  $('shortcuts').addEventListener('click', openShortcutsPage);
  $('extensions').addEventListener('click', () => chrome.tabs.create({ url: 'chrome://extensions' }));
  wireCopyBoxes();
  renderShortcuts($('keys'));
  addEventListener('focus', () => renderShortcuts($('keys'))); // back from Chrome's shortcuts page
  testConnection();

  // Keep in sync if the popup toggles interception while this page is open.
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local') return;
    if (changes.interceptEnabled) ui.intercept.checked = changes.interceptEnabled.newValue !== false;
  });
}

init();
