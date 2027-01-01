// Zero-dependency Turso Hrana v2 HTTP API client for the 2008–2017 cloud FTS5 archive.
// Shared schema with scripts/archive-indexer/schema.sql:
//   articles_archive(id, url, source_id, source_name, title, title_folded, snippet,
//                    body_folded, author, published_at, year, origin, wayback_url, indexed_at)
//   articles_archive_fts(title_folded, body_folded, content='articles_archive', content_rowid='id')

import { archiveSourceName, archiveSourceOf } from './sources.js';
import { canonical, collapseWhitespace } from './text.js';

export function normalizeTursoUrl(raw) {
  const s = String(raw ?? '').trim().replace(/\/+$/, '');
  if (!s) return '';
  if (s.startsWith('libsql://')) return 'https://' + s.slice('libsql://'.length);
  if (s.startsWith('wss://')) return 'https://' + s.slice('wss://'.length);
  if (s.startsWith('ws://')) return 'http://' + s.slice('ws://'.length);
  return s;
}

export function isTursoConfigured() {
  return Boolean(normalizeTursoUrl(process.env.TURSO_DATABASE_URL));
}

/** Lowercases, folds Romanian diacritics (incl. legacy cedilla ș/ț), collapses non-alphanumerics to single spaces. */
export function foldForArchive(text) {
  return String(text ?? '')
    .toLowerCase()
    .replace(/[șş]/g, 's')
    .replace(/[țţ]/g, 't')
    .replace(/[ăâ]/g, 'a')
    .replace(/î/g, 'i')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

/**
 * Builds a syntax-safe SQLite FTS5 MATCH query from user input.
 * - Preserves quoted phrases ("OUG 34/2009" -> "oug 34 2009")
 * - Treats slash/hyphen compound tokens like 34/2009 or 1/2011 as adjacent phrases ("34 2009")
 * - Quotes every token so FTS5 operators (AND, OR, NOT, NEAR, -, :, *, ^) never cause syntax errors
 */
export function buildFts5Query(rawQuery) {
  const input = String(rawQuery ?? '').trim();
  if (!input) return '';

  const parts = [];
  const consumed = input.replace(/"([^"]+)"/g, (_, phrase) => {
    const folded = foldForArchive(phrase);
    if (folded) parts.push(`"${folded}"`);
    return ' ';
  });

  for (const rawTok of consumed.split(/\s+/)) {
    const cleaned = rawTok.replace(/["'()^:*]/g, ' ').trim();
    if (!cleaned) continue;
    const folded = foldForArchive(cleaned);
    if (!folded) continue;
    // Both single words ("basescu") and compound slash/hyphen tokens ("34 2009") are safely quoted.
    parts.push(`"${folded}"`);
  }

  // Deduplicate identical FTS5 clauses while preserving order.
  const seen = new Set();
  const unique = [];
  for (const p of parts) {
    if (!seen.has(p)) {
      seen.add(p);
      unique.push(p);
    }
  }
  return unique.join(' ');
}

function encodeArg(value) {
  if (value === null || value === undefined) return { type: 'null' };
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) return { type: 'null' };
    if (Number.isInteger(value)) return { type: 'integer', value: String(value) };
    return { type: 'float', value };
  }
  if (typeof value === 'boolean') return { type: 'integer', value: value ? '1' : '0' };
  return { type: 'text', value: String(value) };
}

function decodeCell(cell) {
  if (!cell || cell.type === 'null') return null;
  if (cell.type === 'integer' || cell.type === 'float') return Number(cell.value);
  return cell.value ?? null;
}

function decodeResult(result) {
  if (!result) return [];
  const cols = (result.cols ?? []).map((c) => c.name);
  return (result.rows ?? []).map((row) => {
    const obj = {};
    for (let i = 0; i < cols.length; i++) obj[cols[i]] = decodeCell(row[i]);
    return obj;
  });
}

/**
 * Executes one or more SQL statements against Turso Hrana v2 `/v2/pipeline`.
 * @param {Array<{ sql: string, args?: any[] }>} statements
 */
export async function executeTursoPipeline(statements, { timeout = 5000 } = {}) {
  const baseUrl = normalizeTursoUrl(process.env.TURSO_DATABASE_URL);
  const token = String(process.env.TURSO_AUTH_TOKEN ?? '').trim();
  if (!baseUrl) return { configured: false, results: [] };

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const headers = { 'Content-Type': 'application/json' };
    if (token) headers.Authorization = `Bearer ${token}`;

    const requests = [
      ...statements.map((s) => ({
        type: 'execute',
        stmt: { sql: s.sql, args: (s.args ?? []).map(encodeArg) },
      })),
      { type: 'close' },
    ];

    const res = await fetch(`${baseUrl}/v2/pipeline`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ requests }),
      signal: controller.signal,
    });

    if (!res.ok) {
      const text = await res.text().catch(() => '');
      throw new Error(`Turso HTTP ${res.status}: ${text.slice(0, 200)}`);
    }

    const payload = await res.json();
    const results = [];
    for (let i = 0; i < statements.length; i++) {
      const entry = payload?.results?.[i];
      if (!entry || entry.type === 'error') {
        throw new Error(entry?.error?.message || 'Turso statement failed');
      }
      results.push(decodeResult(entry.response?.result));
    }
    return { configured: true, results };
  } finally {
    clearTimeout(timer);
  }
}

function isoDay(value) {
  const m = String(value ?? '').match(/(\d{4}-\d{2}-\d{2})/);
  return m ? m[1] : null;
}

/**
 * Full-text search against Turso `articles_archive_fts` joined with `articles_archive`.
 */
export async function searchTursoArchive({
  query,
  from = '2008-01-01',
  to = '2017-12-31',
  limit = 50,
  offset = 0,
  sourceId = null,
  timeout = 5000,
} = {}) {
  if (!isTursoConfigured()) {
    return { configured: false, items: [], hasMore: false };
  }

  const ftsQuery = buildFts5Query(query);
  if (!ftsQuery) {
    return { configured: true, items: [], hasMore: false };
  }

  const safeLimit = Math.min(100, Math.max(1, parseInt(limit, 10) || 50));
  const safeOffset = Math.max(0, parseInt(offset, 10) || 0);
  const fromBound = isoDay(from) || '2008-01-01';
  const toBound = `${isoDay(to) || '2017-12-31'}T23:59:59Z`;

  const whereSource = sourceId ? 'AND a.source_id = ?' : '';
  const sql = `
    SELECT a.id, a.url, a.source_id, a.source_name, a.title, a.snippet,
           a.author, a.published_at, a.year, a.origin, a.wayback_url
    FROM articles_archive_fts f
    JOIN articles_archive a ON a.id = f.rowid
    WHERE articles_archive_fts MATCH ?
      AND a.published_at >= ?
      AND a.published_at <= ?
      ${whereSource}
    ORDER BY bm25(articles_archive_fts, 4.0, 1.0) ASC, a.published_at DESC
    LIMIT ? OFFSET ?
  `;
  const args = sourceId
    ? [ftsQuery, fromBound, toBound, sourceId, safeLimit + 1, safeOffset]
    : [ftsQuery, fromBound, toBound, safeLimit + 1, safeOffset];

  const { results } = await executeTursoPipeline([{ sql, args }], { timeout });
  const rows = results[0] ?? [];
  const hasMore = rows.length > safeLimit;
  const sliced = rows.slice(0, safeLimit);

  const items = sliced.map((row) => {
    const published = isoDay(row.published_at);
    const ms = Date.parse(row.published_at);
    const publishedAt = Number.isFinite(ms) ? ms : null;
    const source = row.source_id || archiveSourceOf(row.url) || 'archive';
    const sourceName = row.source_name || archiveSourceName(source) || source;
    const snippet = collapseWhitespace(row.snippet || '');
    return {
      id: canonical(row.url),
      url: row.url,
      source,
      sourceName,
      title: collapseWhitespace(row.title || ''),
      summary: snippet,
      snippet,
      author: row.author || null,
      imageURL: null,
      publishedAt,
      published,
      year: row.year || (published ? parseInt(published.slice(0, 4), 10) : null),
      provider: 'turso',
      origin: row.origin || 'turso',
      waybackUrl: row.wayback_url || null,
    };
  });

  return { configured: true, items, hasMore };
}

const UPSERT_SQL = `
  INSERT INTO articles_archive (
    url, source_id, source_name, title, title_folded,
    snippet, body_folded, author, published_at, year, origin, wayback_url
  ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(url) DO UPDATE SET
    title = CASE WHEN length(excluded.title) > length(articles_archive.title) THEN excluded.title ELSE articles_archive.title END,
    title_folded = CASE WHEN length(excluded.title_folded) > length(articles_archive.title_folded) THEN excluded.title_folded ELSE articles_archive.title_folded END,
    snippet = CASE WHEN length(excluded.snippet) > length(articles_archive.snippet) THEN excluded.snippet ELSE articles_archive.snippet END,
    body_folded = CASE WHEN length(excluded.body_folded) > length(articles_archive.body_folded) THEN excluded.body_folded ELSE articles_archive.body_folded END,
    author = CASE WHEN excluded.author != '' THEN excluded.author ELSE articles_archive.author END,
    wayback_url = CASE WHEN excluded.wayback_url != '' THEN excluded.wayback_url ELSE articles_archive.wayback_url END
`;

/**
 * Write-through caches discovered articles (e.g. from Serper or WP REST) into Turso.
 * Non-fatal: returns `{ configured, upserted, error? }` and never throws.
 */
export async function upsertTursoArticles(articles, { timeout = 4500 } = {}) {
  if (!isTursoConfigured()) return { configured: false, upserted: 0 };
  if (!Array.isArray(articles) || !articles.length) return { configured: true, upserted: 0 };

  const valid = [];
  for (const a of articles) {
    if (!a?.url || !a?.title) continue;
    const published = isoDay(a.published) || (a.publishedAt ? new Date(a.publishedAt).toISOString().slice(0, 10) : null);
    if (!published) continue;
    const year = parseInt(published.slice(0, 4), 10);
    if (!Number.isFinite(year)) continue;
    const sourceId = a.source || archiveSourceOf(a.url) || 'unknown';
    const sourceName = a.sourceName || archiveSourceName(sourceId) || sourceId;
    const title = collapseWhitespace(a.title);
    const snippet = collapseWhitespace(a.snippet || a.summary || '');
    const bodyFolded = a.bodyFolded || foldForArchive(snippet);
    const publishedAtIso = a.publishedAt && Number.isFinite(a.publishedAt)
      ? new Date(a.publishedAt).toISOString().replace(/\.\d{3}Z$/, 'Z')
      : `${published}T12:00:00Z`;

    valid.push({
      sql: UPSERT_SQL,
      args: [
        canonical(a.url),
        sourceId,
        sourceName,
        title,
        foldForArchive(title),
        snippet.slice(0, 1000),
        bodyFolded.slice(0, 30000),
        a.author ? String(a.author).slice(0, 120) : '',
        publishedAtIso,
        year,
        a.origin || a.provider || 'online',
        a.waybackUrl || '',
      ],
    });
  }

  if (!valid.length) return { configured: true, upserted: 0 };

  let upserted = 0;
  try {
    for (let i = 0; i < valid.length; i += 50) {
      const batch = valid.slice(i, i + 50);
      await executeTursoPipeline(batch, { timeout });
      upserted += batch.length;
    }
    return { configured: true, upserted };
  } catch (error) {
    return { configured: true, upserted, error: String(error?.message ?? error) };
  }
}
