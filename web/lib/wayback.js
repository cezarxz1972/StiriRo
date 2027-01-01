// Stage-2 Wayback Machine on-demand historical article recovery.
// Always uses a polite custom UA (default curl / Chrome UAs trigger 429 or tarpits)
// and passes &timestamp=YYYYMMDD when published date is known so closest returns the
// intact historical capture rather than a rotted later capture.

export const WAYBACK_USER_AGENT = 'StiriRo/1.0 (+https://github.com/cezarxz1972/StiriRo)';

/** Formats a YYYY-MM-DD, ISO string, or epoch ms into YYYYMMDD for Wayback API. */
export function formatWaybackTimestamp(published) {
  if (published == null || published === '') return null;
  if (typeof published === 'number' && Number.isFinite(published)) {
    const d = new Date(published);
    if (Number.isNaN(d.getTime())) return null;
    return d.toISOString().slice(0, 10).replace(/-/g, '');
  }
  const s = String(published).trim();
  const iso = s.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (iso) return `${iso[1]}${iso[2]}${iso[3]}`;
  const compact = s.match(/^(\d{8})/);
  if (compact) return compact[1];
  const ms = Date.parse(s);
  if (!Number.isFinite(ms)) return null;
  return new Date(ms).toISOString().slice(0, 10).replace(/-/g, '');
}

async function fetchWithUA(url, { timeout = 8000, accept = '*/*' } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    return await fetch(url, {
      headers: {
        'User-Agent': WAYBACK_USER_AGENT,
        Accept: accept,
        'Accept-Language': 'ro-RO,ro;q=0.9,en;q=0.5',
      },
      redirect: 'follow',
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Looks up the closest Wayback Machine snapshot for `url` around `published`.
 * @returns {Promise<{ timestamp: string, snapshotUrl: string, rawUrl: string, status: string | null } | null>}
 */
export async function findWaybackSnapshot(url, { published = null, timeout = 8000 } = {}) {
  const ts = formatWaybackTimestamp(published);
  const endpoint = `https://archive.org/wayback/available?url=${encodeURIComponent(url)}${ts ? `&timestamp=${ts}` : ''}`;

  try {
    const res = await fetchWithUA(endpoint, { timeout, accept: 'application/json' });
    if (!res.ok) return null;
    const data = await res.json();
    const closest = data?.archived_snapshots?.closest;
    if (!closest?.available || !closest?.url || !closest?.timestamp) return null;

    const status = closest.status ? String(closest.status) : null;
    if (status && !status.startsWith('2') && !status.startsWith('3')) return null;

    const timestamp = String(closest.timestamp).replace(/[^0-9]/g, '');
    if (!timestamp) return null;

    const snapshotUrl = String(closest.url).replace(/^http:\/\//i, 'https://');
    const rawUrl = snapshotUrl.includes(`/web/${timestamp}/`)
      ? snapshotUrl.replace(`/web/${timestamp}/`, `/web/${timestamp}id_/`)
      : `https://web.archive.org/web/${timestamp}id_/${url}`;
    return { timestamp, snapshotUrl, rawUrl, status };
  } catch {
    return null;
  }
}

/**
 * Fetches raw archived HTML from Wayback Machine (`web/<ts>id_/<url>`).
 * @returns {Promise<{ html: string, archiveUrl: string, rawArchiveUrl: string, timestamp: string, archiveSource: 'wayback' } | null>}
 */
export async function fetchWaybackArticle(url, published = null, { timeout = 16000 } = {}) {
  const started = Date.now();
  const snap = await findWaybackSnapshot(url, { published, timeout: Math.min(8000, timeout) });
  if (!snap) return null;

  const remaining = Math.max(6000, timeout - (Date.now() - started));
  try {
    const res = await fetchWithUA(snap.rawUrl, {
      timeout: remaining,
      accept: 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8',
    });
    if (!res.ok) return null;
    const html = await res.text();
    if (!html || html.length < 200) return null;
    return {
      html,
      archiveUrl: snap.snapshotUrl,
      rawArchiveUrl: snap.rawUrl,
      timestamp: snap.timestamp,
      archiveSource: 'wayback',
    };
  } catch {
    return null;
  }
}
