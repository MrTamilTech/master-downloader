// Tiny client for the Master Downloader local API (docs/API.md).
// Requests come from the extension origin, so no token is needed.
import { getSettings } from './settings.js';

export const OFFLINE_MESSAGE = "Master Downloader isn't running";

export class ApiError extends Error {
  constructor(message, { status = 0, offline = false, data = null } = {}) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.offline = offline;
    this.data = data;
  }
}

/**
 * Calls the API and resolves with the parsed JSON body.
 * Rejects with ApiError: `offline` = app unreachable, otherwise `status` + server message.
 */
export async function apiFetch(path, { method = 'GET', body, timeout = 5000, port } = {}) {
  const p = port ?? (await getSettings()).port;
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeout);
  try {
    let res;
    try {
      res = await fetch(`http://127.0.0.1:${p}${path}`, {
        method,
        headers: body !== undefined ? { 'Content-Type': 'application/json' } : undefined,
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: ctrl.signal,
        cache: 'no-store',
        credentials: 'omit',
      });
    } catch {
      throw new ApiError(OFFLINE_MESSAGE, { offline: true });
    }
    let data = null;
    try {
      const text = await res.text();
      data = text ? JSON.parse(text) : null;
    } catch {
      data = null;
    }
    if (!res.ok) {
      const msg = (data && typeof data.error === 'string' && data.error) || `Master Downloader answered with error ${res.status}`;
      throw new ApiError(msg, { status: res.status, data });
    }
    return data ?? {};
  } finally {
    clearTimeout(timer);
  }
}

export const health = (opts = {}) => apiFetch('/health', { timeout: 1200, ...opts });
export const addJob = (req) => apiFetch('/add', { method: 'POST', body: req, timeout: 10000 });
export const openInApp = (req) => apiFetch('/open', { method: 'POST', body: req, timeout: 10000 });
export const listJobs = (limit = 8) => apiFetch(`/jobs?limit=${limit}`, { timeout: 2000 });
export const getSites = () => apiFetch('/sites', { timeout: 1500 });

/** Human message for any error thrown by the helpers above. */
export function errorMessage(err) {
  if (err instanceof ApiError) return err.offline ? OFFLINE_MESSAGE : err.message;
  return (err && err.message) || 'Something went wrong';
}
