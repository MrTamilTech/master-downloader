// Page grabber logic (pure: no chrome.* APIs, no DOM globals) shared by the popup and the node tests.
import { BUILTIN_MEDIA_HOSTS, hostInList, hostOf } from './urls.js';

export const TYPES = [
  { id: 'video', label: 'Videos' },
  { id: 'audio', label: 'Audio' },
  { id: 'image', label: 'Images' },
  { id: 'archive', label: 'Archives' },
  { id: 'document', label: 'Documents' },
  { id: 'software', label: 'Software' },
  { id: 'all', label: 'All' },
];

const EXTENSIONS = {
  video: 'mp4 mkv webm mov avi m4v flv wmv ts m3u8 mpd mpg mpeg 3gp ogv',
  audio: 'mp3 m4a flac wav aac ogg opus oga alac aiff wma',
  image: 'jpg jpeg png gif webp avif heic svg tif tiff bmp ico raw psd',
  archive: 'zip rar 7z tar gz tgz bz2 xz zst',
  document: 'pdf doc docx xls xlsx ppt pptx txt epub csv md pages key numbers rtf odt mobi',
  software: 'dmg pkg app exe msi iso img apk ipa deb rpm appimage jar',
};
const TYPE_OF_EXT = new Map();
for (const [type, list] of Object.entries(EXTENSIONS)) for (const e of list.split(' ')) TYPE_OF_EXT.set(e, type);

/** Lower-case file extension of a URL's path ("" if none). */
export function extOf(url) {
  try {
    const name = new URL(url).pathname.split('/').pop() || '';
    const i = name.lastIndexOf('.');
    return i > 0 && i < name.length - 1 ? name.slice(i + 1).toLowerCase() : '';
  } catch {
    return '';
  }
}

export function fileName(url) {
  try {
    const u = new URL(url);
    if (u.protocol === 'magnet:') return u.searchParams.get('dn') || 'magnet link';
    return decodeURIComponent(u.pathname.split('/').filter(Boolean).pop() || u.hostname);
  } catch {
    return url;
  }
}

/** video | audio | image | archive | document | software | other */
export function classify(url, mediaHosts = BUILTIN_MEDIA_HOSTS) {
  const t = TYPE_OF_EXT.get(extOf(url));
  if (t) return t;
  if (/^https?:/i.test(url) && hostInList(hostOf(url), mediaHosts)) return 'video'; // YouTube etc. page links
  return 'other';
}

/** Strips the #fragment so the same file isn't listed twice. */
export function dedupeKey(url) {
  const i = url.indexOf('#');
  return i < 0 ? url : url.slice(0, i);
}

export function dedupe(items) {
  const seen = new Set();
  const out = [];
  for (const it of items) {
    const k = dedupeKey(it.url);
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(it);
  }
  return out;
}

/** Raw candidates from the page -> deduped, classified items. */
export function buildItems(candidates, mediaHosts = BUILTIN_MEDIA_HOSTS) {
  const items = [];
  for (const c of candidates || []) {
    if (!c || typeof c.url !== 'string') continue;
    items.push({
      url: c.url,
      via: c.via || 'a',
      text: (c.text || '').replace(/\s+/g, ' ').trim().slice(0, 120),
      type: classify(c.url, mediaHosts),
      ext: extOf(c.url),
      name: fileName(c.url),
    });
  }
  return dedupe(items);
}

/** Compiles the regex box. Empty -> {re: null}; invalid -> {error}. */
export function compileRegex(src) {
  const s = (src || '').trim();
  if (!s) return { re: null };
  try {
    return { re: new RegExp(s, 'i') };
  } catch (e) {
    return { re: null, error: e.message };
  }
}

/**
 * Text box: space/comma separated terms. ".pdf" matches the extension, anything else must appear in the
 * URL or link text (all terms must match; several extensions are alternatives).
 */
export function parseQuery(q) {
  const exts = [];
  const words = [];
  for (const t of (q || '').toLowerCase().split(/[\s,]+/).filter(Boolean)) {
    if (t.startsWith('.') && t.length > 1) exts.push(t.slice(1));
    else words.push(t);
  }
  return { exts, words };
}

export function filterItems(items, { type = 'all', query = '', regex = '' } = {}) {
  const { exts, words } = parseQuery(query);
  const { re } = compileRegex(regex);
  return items.filter((it) => {
    if (type !== 'all' && it.type !== type) return false;
    if (exts.length && !exts.includes(it.ext)) return false;
    if (words.length) {
      const hay = `${it.url} ${it.text}`.toLowerCase();
      if (!words.every((w) => hay.includes(w))) return false;
    }
    if (re && !re.test(it.url) && !re.test(it.text) && !re.test(it.name)) return false;
    return true;
  });
}

/** Per-type counts for the filter chips. */
export function countByType(items) {
  const c = { all: items.length };
  for (const t of TYPES) if (t.id !== 'all') c[t.id] = 0;
  for (const it of items) if (it.type in c) c[it.type]++;
  return c;
}

/**
 * Runs INSIDE the page (chrome.scripting.executeScript({func})): it is serialized, so it must stay
 * self-contained. `doc` only needs baseURI, getElementsByTagName(tag) and element.getAttribute(name).
 * Returns [{url, via, text}] with absolute http(s)/magnet URLs.
 */
export function collectCandidates(doc = document) {
  const out = [];
  const base = doc.baseURI;
  const add = (raw, via, text) => {
    if (!raw) return;
    let u;
    try {
      u = new URL(String(raw).trim(), base);
    } catch {
      return;
    }
    if (!['http:', 'https:', 'magnet:'].includes(u.protocol)) return;
    out.push({ url: u.href, via, text: text || '' });
  };
  const biggest = (srcset) => {
    let best = null;
    for (const part of String(srcset || '').split(/,\s+/)) {
      const bits = part.trim().split(/\s+/);
      if (!bits[0]) continue;
      const d = bits[1] || '';
      const n = parseFloat(d) || 1;
      const weight = d.endsWith('x') ? n * 1000 : n;
      if (!best || weight > best.weight) best = { url: bits[0], weight };
    }
    return best;
  };
  const each = (tag, fn) => {
    const list = doc.getElementsByTagName(tag);
    for (let i = 0; i < list.length; i++) fn(list[i]);
  };

  each('a', (el) => {
    const href = el.getAttribute('href');
    if (!href || href.startsWith('#')) return;
    const text = el.getAttribute('download') || el.getAttribute('title') || el.textContent || '';
    add(href, 'a', text);
  });
  each('img', (el) => {
    const alt = el.getAttribute('alt') || '';
    add(el.getAttribute('src') || el.getAttribute('data-src') || el.getAttribute('data-original'), 'img', alt);
    const big = biggest(el.getAttribute('srcset') || el.getAttribute('data-srcset'));
    if (big) add(big.url, 'srcset', alt);
  });
  each('source', (el) => {
    add(el.getAttribute('src'), 'source', '');
    const big = biggest(el.getAttribute('srcset'));
    if (big) add(big.url, 'srcset', '');
  });
  each('video', (el) => add(el.getAttribute('src'), 'video', el.getAttribute('title') || ''));
  each('audio', (el) => add(el.getAttribute('src'), 'audio', el.getAttribute('title') || ''));
  each('*', (el) => {
    const style = el.getAttribute('style');
    if (!style || style.indexOf('url(') < 0) return;
    const re = /url\(\s*(['"]?)(.*?)\1\s*\)/gi;
    let m;
    while ((m = re.exec(style))) add(m[2], 'style', '');
  });
  return out;
}
