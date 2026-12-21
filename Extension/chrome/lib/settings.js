// Settings stored in chrome.storage.local.
import { hostInList, hostOf } from './urls.js';

export const DEFAULT_PORT = 47913;

export const DEFAULTS = Object.freeze({
  port: DEFAULT_PORT,
  minSizeMB: 1,
  interceptEnabled: true,
  pillEnabled: true,
  blockedSites: [],
});

export function normalizeSettings(s) {
  const port = Number.parseInt(s.port, 10);
  const min = Number(s.minSizeMB);
  return {
    port: port >= 1 && port <= 65535 ? port : DEFAULT_PORT,
    minSizeMB: Number.isFinite(min) && min >= 0 ? min : DEFAULTS.minSizeMB,
    interceptEnabled: s.interceptEnabled !== false,
    pillEnabled: s.pillEnabled !== false,
    blockedSites: Array.isArray(s.blockedSites) ? s.blockedSites.filter((x) => typeof x === 'string') : [],
  };
}

export async function getSettings() {
  const raw = await chrome.storage.local.get({ ...DEFAULTS, blockedSites: [] });
  return normalizeSettings(raw);
}

export function setSettings(patch) {
  return chrome.storage.local.set(patch);
}

/** True when Master Downloader should never act automatically on this URL's site. */
export function isBlockedUrl(url, blockedSites) {
  return hostInList(hostOf(url), blockedSites);
}
