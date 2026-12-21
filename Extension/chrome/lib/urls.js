// URL helpers shared by the service worker, popup and options page.

/** Fallback when the app's GET /sites can't be reached. */
export const BUILTIN_MEDIA_HOSTS = [
  'youtube.com', 'youtu.be', 'youtube-nocookie.com',
  'instagram.com',
  'x.com', 'twitter.com',
  'pinterest.com', 'pin.it',
  'facebook.com', 'fb.watch',
  'tiktok.com',
  'vimeo.com',
];

export function isHttpUrl(u) {
  return typeof u === 'string' && /^https?:\/\//i.test(u);
}

export function isMagnet(u) {
  return typeof u === 'string' && /^magnet:\?/i.test(u);
}

export function hostOf(url) {
  try {
    return new URL(url).hostname.toLowerCase().replace(/\.$/, '');
  } catch {
    return '';
  }
}

/** "https://www.Example.com/path" / "*.example.com" / "example.com" -> "example.com" */
export function normalizeHostEntry(entry) {
  if (typeof entry !== 'string') return '';
  let s = entry.trim().toLowerCase();
  if (!s || s.startsWith('#')) return '';
  s = s.replace(/^[a-z][a-z0-9+.-]*:\/\//, '').replace(/^\*\./, '');
  s = s.split(/[/?#]/)[0].split('@').pop().replace(/:\d+$/, '').replace(/\.$/, '');
  return s.replace(/^www\./, '');
}

/** True when hostname equals an entry or is a subdomain of it. */
export function hostInList(hostname, list) {
  if (!hostname || !Array.isArray(list)) return false;
  const h = hostname.toLowerCase().replace(/\.$/, '').replace(/^www\./, '');
  for (const raw of list) {
    const e = normalizeHostEntry(raw);
    if (!e) continue;
    if (h === e || h.endsWith('.' + e)) return true;
    // Pinterest runs on many country domains (pinterest.co.uk, pinterest.de, ...).
    if (e === 'pinterest.com' && /(^|\.)pinterest\.[a-z.]+$/.test(h)) return true;
  }
  return false;
}

export function isMediaUrl(url, mediaHosts) {
  return isHttpUrl(url) && hostInList(hostOf(url), mediaHosts);
}

/**
 * Canonical page URL for known media sites: drops playlist/timestamp/tracking
 * parameters so the app gets exactly one video.
 */
export function canonicalize(raw) {
  let u;
  try {
    u = new URL(raw);
  } catch {
    return raw;
  }
  if (!/^https?:$/.test(u.protocol)) return raw;
  const h = u.hostname.toLowerCase().replace(/^(www|m|mobile|music)\./, '');
  u.hash = '';

  if (h === 'youtu.be') {
    const id = u.pathname.split('/')[1];
    return id ? `https://www.youtube.com/watch?v=${encodeURIComponent(id)}` : u.toString();
  }
  if (h === 'youtube.com' || h.endsWith('.youtube.com') || h === 'youtube-nocookie.com') {
    if (u.pathname === '/watch') {
      const v = u.searchParams.get('v');
      if (v) return `https://www.youtube.com/watch?v=${encodeURIComponent(v)}`;
    }
    const m = u.pathname.match(/^\/(shorts|embed|live|v)\/([^/?#]+)/);
    if (m) {
      return m[1] === 'shorts'
        ? `https://www.youtube.com/shorts/${m[2]}`
        : `https://www.youtube.com/watch?v=${m[2]}`;
    }
    u.searchParams.delete('t');
    u.searchParams.delete('pp');
    u.searchParams.delete('si');
    return u.toString();
  }
  if (h === 'x.com' || h === 'twitter.com') {
    const m = u.pathname.match(/^\/([^/]+)\/status\/(\d+)/);
    if (m) return `https://x.com/${m[1]}/status/${m[2]}`;
    u.search = '';
    return u.toString();
  }
  if (h === 'facebook.com' || h.endsWith('.facebook.com')) {
    const keep = {};
    for (const k of ['v', 'story_fbid', 'id']) {
      const val = u.searchParams.get(k);
      if (val) keep[k] = val;
    }
    u.search = '';
    for (const [k, val] of Object.entries(keep)) u.searchParams.set(k, val);
    return u.toString();
  }
  if (/(^|\.)(instagram\.com|tiktok\.com|vimeo\.com|pin\.it|fb\.watch)$/.test(h) ||
      /(^|\.)pinterest\.[a-z.]+$/.test(h)) {
    u.search = '';
    return u.toString();
  }
  return u.toString();
}

/** All http(s) and magnet links in free text (selection), de-duplicated, in order. */
export function extractLinks(text) {
  if (!text) return [];
  const out = [];
  const seen = new Set();
  const re = /\b(?:https?:\/\/|magnet:\?)[^\s<>"'`]+/gi;
  for (const match of text.matchAll(re)) {
    let s = match[0];
    // Trim trailing punctuation; keep a closing bracket only if it is balanced.
    for (;;) {
      const last = s.slice(-1);
      if (/[.,;:!?'"»]/.test(last)) { s = s.slice(0, -1); continue; }
      const pairs = { ')': '(', ']': '[', '}': '{' };
      if (pairs[last]) {
        const opens = s.split(pairs[last]).length - 1;
        const closes = s.split(last).length - 1;
        if (closes > opens) { s = s.slice(0, -1); continue; }
      }
      break;
    }
    if ((isHttpUrl(s) && s.length > 10) || (isMagnet(s) && s.length > 10)) {
      if (!seen.has(s)) {
        seen.add(s);
        out.push(s);
      }
    }
  }
  return out;
}
