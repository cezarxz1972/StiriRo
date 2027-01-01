// Server-side fetching (the outlets do not allow cross-origin requests from the browser).
import { protvPacer } from './pace.js';

export const USER_AGENT =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

/** GET with a hard timeout → { status, ok, body }. Throws only when there is no answer. */
export async function fetchRaw(url, { timeout = 8000, force = false } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const headers = {
      'User-Agent': USER_AGENT,
      'Accept-Language': 'ro-RO,ro;q=0.9,en;q=0.5',
      Accept: 'text/html,application/xhtml+xml,application/xml,application/rss+xml,application/json;q=0.9,*/*;q=0.8',
    };
    if (force) {
      headers['Cache-Control'] = 'no-cache, no-store, max-age=0';
      headers.Pragma = 'no-cache';
    }
    const res = await fetch(url, { headers, signal: controller.signal, redirect: 'follow', cache: 'no-store' });
    return { status: res.status, ok: res.ok, body: Buffer.from(await res.arrayBuffer()) };
  } finally {
    clearTimeout(timer);
  }
}

/** GET text; force-refresh bypasses intermediary caches. Throws on failure. */
export async function getText(url, options) {
  if (url.startsWith('https://stirileprotv.ro')) protvPacer.note();
  const res = await fetchRaw(url, options);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.body.toString('utf8');
}

/** Resolves to null instead of throwing. */
export const tryText = (url, options) => getText(url, options).catch(() => null);

/** Runs `fn` but gives up (null) after `ms`. */
export function withTimeout(promise, ms) {
  return Promise.race([promise, new Promise((resolve) => setTimeout(() => resolve(null), ms))]);
}
