// Master Downloader service worker (Manifest V3, ES module).
// Context menus, keyboard commands, download interception, and the bridge
// between content scripts / popup and the local Master Downloader API.
import { addJob, openInApp, health, getSites, errorMessage, OFFLINE_MESSAGE } from './lib/api.js';
import { getSettings, isBlockedUrl } from './lib/settings.js';
import {
  BUILTIN_MEDIA_HOSTS, canonicalize, extractLinks, isHttpUrl, isMagnet, isMediaUrl,
} from './lib/urls.js';

const MENU = {
  'masterdl-download': 'download',
  'masterdl-clip': 'clip',
  'masterdl-mp3': 'mp3',
};
const SITES_ALARM = 'masterdl-refresh-sites';
const SITES_MAX_AGE = 6 * 60 * 60 * 1000;
const MAX_BULK_LINKS = 200;

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

chrome.runtime.onInstalled.addListener(() => {
  createMenus();
  chrome.alarms.create(SITES_ALARM, { periodInMinutes: 60 });
  refreshSites();
  injectIntoOpenTabs();
});

chrome.runtime.onStartup.addListener(() => {
  chrome.alarms.create(SITES_ALARM, { periodInMinutes: 60 });
  refreshSites();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === SITES_ALARM) refreshSites();
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local' && changes.port) {
    appUp = { ok: false, at: 0 };
    refreshSites();
  }
});

function createMenus() {
  chrome.contextMenus.removeAll(() => {
    void chrome.runtime.lastError;
    // Chrome groups these under "Master Downloader".
    const items = [
      { id: 'masterdl-download', title: 'Download', contexts: ['link', 'page', 'video', 'audio', 'selection'] },
      { id: 'masterdl-clip', title: 'Clip a part…', contexts: ['link', 'page', 'video', 'audio'] },
      { id: 'masterdl-mp3', title: 'Download as MP3', contexts: ['link', 'page', 'video', 'audio', 'selection'] },
    ];
    for (const item of items) {
      chrome.contextMenus.create(item, () => void chrome.runtime.lastError);
    }
  });
}

/** Tabs that were open before install/update don't have the pill yet. */
async function injectIntoOpenTabs() {
  try {
    const tabs = await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] });
    for (const tab of tabs) {
      if (tab.discarded || tab.status === 'unloaded') continue;
      chrome.scripting.executeScript({
        target: { tabId: tab.id, allFrames: true },
        files: ['content/common.js', 'content/pill.js'],
      }).catch(() => {});
    }
  } catch {
    // ignore
  }
}

// ---------------------------------------------------------------------------
// App state helpers
// ---------------------------------------------------------------------------

let appUp = { ok: false, at: 0 };

async function isAppUp() {
  if (Date.now() - appUp.at < 3000) return appUp.ok;
  let ok = false;
  try {
    const h = await health({ timeout: 1000 });
    ok = !!(h && h.ok !== false);
  } catch {
    ok = false;
  }
  appUp = { ok, at: Date.now() };
  return ok;
}

let sitesFetchAt = 0;

async function refreshSites() {
  sitesFetchAt = Date.now();
  try {
    const data = await getSites();
    const hosts = Array.isArray(data.media_hosts) ? data.media_hosts.filter((h) => typeof h === 'string') : [];
    if (hosts.length) await chrome.storage.local.set({ sitesCache: { hosts, at: Date.now() } });
  } catch {
    // app not running: keep the cache / built-in list
  }
}

async function getMediaHosts() {
  const { sitesCache } = await chrome.storage.local.get('sitesCache');
  const fresh = sitesCache && Date.now() - sitesCache.at < SITES_MAX_AGE;
  if (!fresh && Date.now() - sitesFetchAt > 60000) refreshSites();
  const hosts = new Set(BUILTIN_MEDIA_HOSTS);
  for (const h of sitesCache?.hosts || []) hosts.add(h);
  return [...hosts];
}

async function cookieHeader(url, storeId) {
  if (!isHttpUrl(url)) return '';
  try {
    const details = { url };
    if (storeId) details.storeId = storeId;
    const cookies = await chrome.cookies.getAll(details);
    return cookies.map((c) => `${c.name}=${c.value}`).join('; ');
  } catch {
    return '';
  }
}

async function cookieStoreFor(tab) {
  if (!tab || !tab.incognito) return undefined;
  try {
    const stores = await chrome.cookies.getAllCookieStores();
    return stores.find((s) => s.tabIds.includes(tab.id))?.id;
  } catch {
    return undefined;
  }
}

// ---------------------------------------------------------------------------
// Feedback: badge + in-page toast
// ---------------------------------------------------------------------------

let badgeTimer = 0;

function flashBadge(ok) {
  clearTimeout(badgeTimer);
  chrome.action.setBadgeBackgroundColor({ color: ok ? '#ffd93b' : '#c22f2f' }).catch(() => {});
  chrome.action.setBadgeTextColor({ color: ok ? '#131416' : '#ffffff' }).catch(() => {});
  chrome.action.setBadgeText({ text: ok ? '✓' : '!' }).catch(() => {});
  badgeTimer = setTimeout(() => chrome.action.setBadgeText({ text: '' }).catch(() => {}), 2500);
}

function notify(tabId, res) {
  flashBadge(res.ok);
  if (tabId == null || tabId < 0) return;
  chrome.tabs.sendMessage(tabId, { type: 'masterdl:toast', ok: res.ok, text: res.message }, { frameId: 0 })
    .catch(() => {});
}

// ---------------------------------------------------------------------------
// Resolving what to send
// ---------------------------------------------------------------------------

/**
 * target: { url?, postUrl?, frameUrl?, tabUrl?, srcUrl? }
 * Known media sites get the (canonical) page URL; otherwise a plain http(s)
 * media src; otherwise the page itself (the app decides what to do with it).
 */
function resolveUrl(target, mediaHosts) {
  const { url, postUrl, frameUrl, tabUrl, srcUrl } = target;
  if (url) {
    if (isMagnet(url)) return url;
    if (!isHttpUrl(url)) return null;
    return isMediaUrl(url, mediaHosts) ? canonicalize(url) : url;
  }
  for (const u of [postUrl, frameUrl, tabUrl]) {
    if (u && isMediaUrl(u, mediaHosts)) return canonicalize(u);
  }
  if (isHttpUrl(srcUrl)) return srcUrl;
  if (isHttpUrl(tabUrl)) return tabUrl;
  if (isHttpUrl(frameUrl)) return frameUrl;
  return null;
}

/** Performs download / clip / mp3 for one target. Returns { ok, message }. */
async function perform(action, target) {
  const mediaHosts = await getMediaHosts();
  const url = resolveUrl(target, mediaHosts);
  if (!url) return { ok: false, message: 'There is nothing to download on this page' };

  const referrer = isHttpUrl(target.tabUrl) ? target.tabUrl : (isHttpUrl(target.frameUrl) ? target.frameUrl : undefined);
  const cookies = await cookieHeader(url, target.cookieStoreId);

  try {
    if (action === 'clip') {
      const req = { url, action: 'clip' };
      const t = Number(target.currentTime);
      if (Number.isFinite(t) && t > 0) req.start_at = Math.round(t * 100) / 100;
      if (target.title) req.title = String(target.title).slice(0, 300);
      if (referrer) req.referrer = referrer;
      if (cookies) req.cookies = cookies;
      await openInApp(req);
      return { ok: true, message: 'Opening the clip editor in Master Downloader' };
    }
    const req = { url, kind: 'auto', source: 'browser' };
    if (action === 'mp3') {
      req.kind = 'audio';
      req.audio_format = 'mp3';
    }
    if (referrer) req.referrer = referrer;
    if (cookies) req.cookies = cookies;
    const res = await addJob(req);
    const count = res && res.count > 1 ? ` (${res.count} items)` : '';
    return { ok: true, message: `Sent to Master Downloader${count}` };
  } catch (err) {
    if (err.status === 409) return { ok: true, message: 'Already in Master Downloader' };
    return { ok: false, message: errorMessage(err) };
  }
}

/** Adds every link (selection) as its own job. */
async function performBulk(action, urls, tab) {
  const mediaHosts = await getMediaHosts();
  const storeId = await cookieStoreFor(tab);
  let sent = 0;
  let failed = 0;
  let lastError = '';
  for (const raw of urls.slice(0, MAX_BULK_LINKS)) {
    const url = isMediaUrl(raw, mediaHosts) ? canonicalize(raw) : raw;
    const req = { url, kind: action === 'mp3' ? 'audio' : 'auto', source: 'browser' };
    if (action === 'mp3') req.audio_format = 'mp3';
    if (isHttpUrl(tab?.url)) req.referrer = tab.url;
    const cookies = await cookieHeader(url, storeId);
    if (cookies) req.cookies = cookies;
    try {
      await addJob(req);
      sent++;
    } catch (err) {
      if (err.status === 409) { sent++; continue; }
      failed++;
      lastError = errorMessage(err);
      if (err.offline) return { ok: false, message: OFFLINE_MESSAGE };
    }
  }
  if (!sent) return { ok: false, message: lastError || 'No links were added' };
  const noun = sent === 1 ? 'link' : 'links';
  return {
    ok: true,
    message: failed ? `Sent ${sent} ${noun} to Master Downloader (${failed} failed)` : `Sent ${sent} ${noun} to Master Downloader`,
  };
}

// ---------------------------------------------------------------------------
// Looking inside the tab
// ---------------------------------------------------------------------------

/** Injected (ISOLATED world). Uses helpers from content/common.js. */
function probeFrame(pause, srcHint) {
  const M = globalThis.__masterdlMedia;
  if (!M) return null;
  const base = { frameUrl: location.href, isTop: window === window.top };
  const v = M.bestVideo(srcHint);
  if (!v) return { ...base, hasVideo: false };
  const r = v.getBoundingClientRect();
  const out = {
    ...base,
    hasVideo: true,
    src: M.plainSrc(v),
    postUrl: M.postUrlFor(v),
    currentTime: Number(v.currentTime) || 0,
    playing: !v.paused && !v.ended,
    area: Math.max(0, r.width) * Math.max(0, r.height),
  };
  if (pause && out.playing) {
    try { v.pause(); } catch { /* ignore */ }
  }
  return out;
}

/** Injected: hrefs of links inside the current selection. */
function selectionHrefs() {
  const out = [];
  const sel = window.getSelection();
  if (!sel) return out;
  for (let i = 0; i < sel.rangeCount && out.length < 500; i++) {
    const range = sel.getRangeAt(i);
    const node = range.commonAncestorContainer;
    const el = node.nodeType === 1 ? node : node.parentElement;
    if (!el) continue;
    const own = el.closest('a[href]');
    if (own) out.push(own.href);
    for (const a of el.querySelectorAll('a[href]')) {
      if (range.intersectsNode(a)) out.push(a.href);
    }
  }
  return out;
}

async function probeTab(tabId, { pause = false, frameId, srcHint = '' } = {}) {
  const target = frameId != null ? { tabId, frameIds: [frameId] } : { tabId, allFrames: true };
  try {
    await chrome.scripting.executeScript({ target, files: ['content/common.js'] });
    const results = await chrome.scripting.executeScript({ target, func: probeFrame, args: [pause, srcHint] });
    return results.map((r) => r && r.result).filter(Boolean);
  } catch {
    return []; // chrome://, Web Store, PDF viewer, ...
  }
}

function pickBest(frames) {
  const withVideo = frames.filter((f) => f.hasVideo);
  withVideo.sort((a, b) => (Number(b.playing) - Number(a.playing)) || (b.area - a.area));
  return withVideo[0] || null;
}

/** Popup buttons and keyboard commands: act on the tab's main video, else the page. */
async function tabAction(tab, action) {
  if (!tab) return { ok: false, message: 'No active tab' };
  const frames = await probeTab(tab.id, { pause: action === 'clip' });
  const best = pickBest(frames);
  return perform(action, {
    tabUrl: tab.url,
    frameUrl: best?.frameUrl,
    postUrl: best?.postUrl,
    srcUrl: best?.src,
    currentTime: best?.currentTime,
    title: tab.title,
    cookieStoreId: await cookieStoreFor(tab),
  });
}

// ---------------------------------------------------------------------------
// Context menus
// ---------------------------------------------------------------------------

chrome.contextMenus.onClicked.addListener((info, tab) => {
  const action = MENU[info.menuItemId];
  if (!action) return;
  handleMenu(action, info, tab)
    .then((res) => notify(tab?.id, res))
    .catch((err) => notify(tab?.id, { ok: false, message: errorMessage(err) }));
});

async function handleMenu(action, info, tab) {
  const tabUrl = tab?.url || info.pageUrl;
  const frameUrl = info.frameUrl || info.pageUrl;
  const cookieStoreId = await cookieStoreFor(tab);

  if (info.linkUrl) {
    return perform(action, { url: info.linkUrl, tabUrl, frameUrl, title: tab?.title, cookieStoreId });
  }

  if ((info.mediaType === 'video' || info.mediaType === 'audio') && tab) {
    const [frame] = await probeTab(tab.id, {
      pause: action === 'clip',
      frameId: info.frameId ?? 0,
      srcHint: info.srcUrl || '',
    });
    return perform(action, {
      tabUrl,
      frameUrl,
      postUrl: frame?.postUrl,
      srcUrl: isHttpUrl(info.srcUrl) ? info.srcUrl : frame?.src,
      currentTime: frame?.currentTime,
      title: tab.title,
      cookieStoreId,
    });
  }

  if (info.selectionText && action !== 'clip') {
    const links = extractLinks(info.selectionText);
    if (tab) {
      try {
        const [res] = await chrome.scripting.executeScript({
          target: { tabId: tab.id, frameIds: [info.frameId ?? 0] },
          func: selectionHrefs,
        });
        for (const href of res?.result || []) {
          if ((isHttpUrl(href) || isMagnet(href)) && !links.includes(href)) links.push(href);
        }
      } catch {
        // restricted page: text links only
      }
    }
    if (!links.length) return { ok: false, message: 'There are no links in the selected text' };
    return performBulk(action, links, tab);
  }

  return tabAction(tab, action);
}

// ---------------------------------------------------------------------------
// Keyboard commands
// ---------------------------------------------------------------------------

chrome.commands.onCommand.addListener(async (command, tab) => {
  const action = command === 'clip-video' ? 'clip' : command === 'download-video' ? 'download' : null;
  if (!action) return;
  if (!tab) [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!tab) return;
  const res = await tabAction(tab, action).catch((err) => ({ ok: false, message: errorMessage(err) }));
  notify(tab.id, res);
});

// ---------------------------------------------------------------------------
// Messages from the content script and popup
// ---------------------------------------------------------------------------

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || typeof msg.type !== 'string') return false;

  if (msg.type === 'masterdl:alt') {
    markAltClick();
    return false;
  }

  if (msg.type === 'masterdl:pill' && sender.tab) {
    (async () => {
      const tab = sender.tab;
      const res = await perform(msg.action, {
        tabUrl: tab.url,
        frameUrl: msg.pageUrl,
        postUrl: msg.postUrl,
        srcUrl: msg.srcUrl,
        currentTime: msg.currentTime,
        title: msg.title || tab.title,
        cookieStoreId: await cookieStoreFor(tab),
      });
      flashBadge(res.ok);
      return res;
    })()
      .catch((err) => ({ ok: false, message: errorMessage(err) }))
      .then(sendResponse);
    return true;
  }

  if (msg.type === 'masterdl:tabAction') {
    (async () => {
      const tab = await chrome.tabs.get(msg.tabId);
      const res = await tabAction(tab, msg.action);
      flashBadge(res.ok);
      return res;
    })()
      .catch((err) => ({ ok: false, message: errorMessage(err) }))
      .then(sendResponse);
    return true;
  }

  return false;
});

// ---------------------------------------------------------------------------
// Download interception
// ---------------------------------------------------------------------------

const ALT_WINDOW_MS = 5000;
const HANDBACK_MS = 2 * 60 * 1000;
let altUntil = 0;
const handedBack = new Map(); // url -> expiry (downloads we gave back to Chrome)

function markAltClick() {
  altUntil = Date.now() + ALT_WINDOW_MS;
  chrome.storage.session.set({ altUntil }).catch(() => {});
}

async function consumeAlt() {
  let until = altUntil;
  if (!until) {
    try {
      until = (await chrome.storage.session.get({ altUntil: 0 })).altUntil || 0;
    } catch {
      until = 0;
    }
  }
  if (until > Date.now()) {
    altUntil = 0;
    chrome.storage.session.set({ altUntil: 0 }).catch(() => {});
    return true;
  }
  return false;
}

function rememberHandBack(...urls) {
  const exp = Date.now() + HANDBACK_MS;
  for (const u of urls) if (u) handedBack.set(u, exp);
}

function wasHandedBack(url) {
  const now = Date.now();
  for (const [u, exp] of handedBack) if (exp < now) handedBack.delete(u);
  return handedBack.has(url);
}

/** Decide whether Master Downloader should take this download. Fast-fails before any network call. */
async function shouldIntercept(item) {
  if (item.byExtensionId) return false; // ours (hand-backs) or another extension's
  // Alt/Option-click: let Chrome download it. Consumed by the next download either way.
  if (await consumeAlt()) return false;
  if (item.incognito) return false;
  if (item.state && item.state !== 'in_progress') return false;
  const url = item.finalUrl || item.url;
  if (!isHttpUrl(url) || !isHttpUrl(item.url)) return false; // blob:, data:, file:, ...
  if (wasHandedBack(url) || wasHandedBack(item.url)) return false;

  const s = await getSettings();
  if (!s.interceptEnabled) return false;
  if (isBlockedUrl(url, s.blockedSites) || (item.referrer && isBlockedUrl(item.referrer, s.blockedSites))) return false;

  const size = item.totalBytes > 0 ? item.totalBytes : item.fileSize > 0 ? item.fileSize : -1;
  if (size >= 0 && size < s.minSizeMB * 1024 * 1024) return false; // unknown size counts as big

  return isAppUp();
}

// onDeterminingFilename holds the download before Chrome picks a path (and
// before any Save As dialog), so cancelling here is invisible to the user.
chrome.downloads.onDeterminingFilename.addListener((item, suggest) => {
  let settled = false;
  const release = () => {
    if (settled) return;
    settled = true;
    try { suggest(); } catch { /* download already gone */ }
  };
  const guard = setTimeout(release, 8000);

  shouldIntercept(item)
    .then(async (take) => {
      if (!take || settled) return release();
      try {
        await chrome.downloads.cancel(item.id);
      } catch {
        return release(); // couldn't cancel: let Chrome finish it
      }
      settled = true;
      chrome.downloads.erase({ id: item.id }).catch(() => {});
      handOff(item);
    })
    .catch(release)
    .finally(() => clearTimeout(guard));
  return true; // suggest() is called asynchronously
});

function basename(path) {
  if (!path) return '';
  return path.split(/[\\/]/).pop() || '';
}

async function handOff(item) {
  const url = item.finalUrl || item.url;
  const req = { url, kind: 'auto', source: 'browser' };
  if (isHttpUrl(item.referrer)) req.referrer = item.referrer;
  const cookies = await cookieHeader(url);
  if (cookies) req.cookies = cookies;
  const name = basename(item.filename);
  if (name && name.includes('.')) req.filename = name;
  req.headers = { 'User-Agent': navigator.userAgent };
  if (isHttpUrl(item.referrer)) req.headers.Referer = item.referrer;

  let res;
  try {
    await addJob(req);
    res = { ok: true, message: `Sent to Master Downloader${name ? `: ${name}` : ''}` };
  } catch (err) {
    if (err.status === 409) {
      res = { ok: true, message: 'Already in Master Downloader' };
    } else {
      // Give it back to Chrome and remember it so we don't catch it again.
      rememberHandBack(url, item.url);
      chrome.downloads.download({ url: item.url }).catch(() => {});
      res = { ok: false, message: `${errorMessage(err).replace(/\.$/, '')}. Chrome is downloading it instead.` };
    }
  }
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  notify(tab?.id, res);
}
