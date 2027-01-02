// Zero-native-dep Turso Hrana v2 HTTP pipeline client + local SQLite fallback
// (`node:sqlite` on Node 22.5+ or `sqlite3` CLI fallback on Node 20).

import { execFileSync } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { buildFtsQuery } from './text.mjs';

const UPSERT_SQL = `
INSERT INTO articles_archive (
  url, source_id, source_name, title, title_folded,
  snippet, body_folded, author, published_at, year, origin, wayback_url
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(url) DO UPDATE SET
  source_id = excluded.source_id,
  source_name = excluded.source_name,
  title = CASE WHEN length(excluded.title) > 0 THEN excluded.title ELSE articles_archive.title END,
  title_folded = CASE WHEN length(excluded.title_folded) > 0 THEN excluded.title_folded ELSE articles_archive.title_folded END,
  snippet = CASE WHEN length(excluded.snippet) > length(articles_archive.snippet) THEN excluded.snippet ELSE articles_archive.snippet END,
  body_folded = CASE WHEN length(excluded.body_folded) > length(articles_archive.body_folded) THEN excluded.body_folded ELSE articles_archive.body_folded END,
  author = CASE WHEN length(excluded.author) > 0 THEN excluded.author ELSE articles_archive.author END,
  published_at = excluded.published_at,
  year = excluded.year,
  origin = excluded.origin,
  wayback_url = CASE WHEN length(excluded.wayback_url) > 0 THEN excluded.wayback_url ELSE articles_archive.wayback_url END,
  indexed_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
`.trim();

/**
 * Split a SQL script into individual statements, respecting `--` comments,
 * single-quoted strings, and `CREATE TRIGGER ... BEGIN ... END;` blocks.
 */
export function splitSqlStatements(sql) {
  const cleaned = String(sql)
    .split('\n')
    .map((line) => {
      const idx = line.indexOf('--');
      if (idx === -1) return line;
      // Avoid stripping inside single-quoted literals
      const before = line.slice(0, idx);
      const quotes = (before.match(/'/g) || []).length;
      return quotes % 2 === 0 ? before : line;
    })
    .join('\n');

  const stmts = [];
  let buf = '';
  let inSingle = false;
  let inTrigger = false;

  for (let i = 0; i < cleaned.length; i++) {
    const ch = cleaned[i];
    buf += ch;

    if (ch === "'") {
      if (inSingle && cleaned[i + 1] === "'") {
        buf += cleaned[++i];
      } else {
        inSingle = !inSingle;
      }
      continue;
    }
    if (inSingle) continue;

    if (!inTrigger && /\bCREATE\s+TRIGGER\b/i.test(buf) && /\bBEGIN\b/i.test(buf)) {
      inTrigger = true;
    }

    if (ch === ';') {
      if (inTrigger) {
        if (/\bEND\s*;$/i.test(buf.trim())) {
          stmts.push(buf.trim());
          buf = '';
          inTrigger = false;
        }
      } else {
        const trimmed = buf.trim();
        if (trimmed && trimmed !== ';') stmts.push(trimmed);
        buf = '';
      }
    }
  }
  const tail = buf.trim();
  if (tail && tail !== ';') stmts.push(tail);
  return stmts;
}

function normalizeTursoUrl(rawUrl) {
  let u = String(rawUrl || '').trim().replace(/\/+$/, '');
  if (u.startsWith('libsql://')) u = 'https://' + u.slice('libsql://'.length);
  else if (u.startsWith('wss://')) u = 'https://' + u.slice('wss://'.length);
  else if (u.startsWith('ws://')) u = 'http://' + u.slice('ws://'.length);
  return u;
}

function toHranaArg(value) {
  if (value === null || value === undefined) return { type: 'null' };
  if (typeof value === 'number') {
    if (Number.isInteger(value)) return { type: 'integer', value: String(value) };
    return { type: 'float', value };
  }
  if (typeof value === 'boolean') return { type: 'integer', value: value ? '1' : '0' };
  return { type: 'text', value: String(value) };
}

function fromHranaValue(cell) {
  if (!cell || cell.type === 'null') return null;
  if (cell.type === 'integer') return Number(cell.value);
  if (cell.type === 'float') return Number(cell.value);
  return cell.value ?? null;
}

function parseHranaResult(result) {
  const cols = (result.cols || []).map((c) => c.name);
  const rows = (result.rows || []).map((row) => {
    const obj = {};
    for (let i = 0; i < cols.length; i++) {
      obj[cols[i]] = fromHranaValue(row[i]);
    }
    return obj;
  });
  return {
    rows,
    affectedRowCount: result.affected_row_count ?? 0,
    rowsWritten: Number(result.rows_written ?? 0),
  };
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function articleToArgs(a) {
  return [
    a.url,
    a.source_id,
    a.source_name,
    a.title,
    a.title_folded,
    a.snippet || '',
    a.body_folded || '',
    a.author || '',
    a.published_at,
    Number(a.year),
    a.origin,
    a.wayback_url || '',
  ];
}

const SIZE_SQL = 'SELECT c.page_count * s.page_size AS bytes FROM pragma_page_count() AS c, pragma_page_size() AS s';

/** Removes the rows of the January 1 2027 trial, whose titles and dates were read wrongly. */
const TRIAL_SQL = "DELETE FROM articles_archive WHERE origin = 'commoncrawl' AND indexed_at < '2027-01-02T00:00:00Z'";

/**
 * Counts read from the small indexes alone. Counting by `source_name` as well read every story's text,
 * which at 160,000 stories took Turso longer than the 30 s a request may last.
 */
const BY_SOURCE_SQL = `SELECT s.source_id, s.cnt,
  (SELECT a.source_name FROM articles_archive a WHERE a.source_id = s.source_id LIMIT 1) AS source_name
  FROM (SELECT source_id, COUNT(*) AS cnt FROM articles_archive GROUP BY source_id) s ORDER BY s.cnt DESC`;

/** Splits a list, because one statement takes a limited number of values. */
function chunked(list, size) {
  const out = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
}

function existingSql(n) {
  return `SELECT url FROM articles_archive WHERE url IN (${Array(n).fill('?').join(',')})`;
}

class TursoHttpStore {
  constructor(url, token) {
    this.baseUrl = normalizeTursoUrl(url);
    this.endpoint = `${this.baseUrl}/v2/pipeline`;
    this.token = token;
    this.mode = 'turso';
    this.rowsWritten = 0; // as counted by Turso, so the free plan's monthly limit can be kept
  }

  async pipeline(statements, maxRetries = 4) {
    const requests = statements.map((s) => ({
      type: 'execute',
      stmt: {
        sql: s.sql,
        args: (s.args || []).map(toHranaArg),
      },
    }));
    requests.push({ type: 'close' });

    let lastErr;
    for (let attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        const res = await fetch(this.endpoint, {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${this.token}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({ requests }),
          signal: AbortSignal.timeout(30000),
        });

        if (res.status === 429 || res.status >= 500) {
          const text = await res.text().catch(() => '');
          throw new Error(`Turso HTTP ${res.status}: ${text.slice(0, 200)}`);
        }
        if (!res.ok) {
          const text = await res.text().catch(() => '');
          throw new Error(`Turso HTTP ${res.status} (non-retryable): ${text.slice(0, 300)}`);
        }

        const data = await res.json();
        const out = [];
        for (const item of data.results || []) {
          if (item.type === 'error') {
            throw new Error(`Turso SQL error: ${item.error?.message || JSON.stringify(item.error)}`);
          }
          if (item.response?.type === 'execute') {
            const parsed = parseHranaResult(item.response.result);
            this.rowsWritten += parsed.rowsWritten;
            out.push(parsed);
          }
        }
        return out;
      } catch (err) {
        lastErr = err;
        const nonRetryable = String(err.message || '').includes('non-retryable') ||
          String(err.message || '').startsWith('Turso SQL error:');
        if (nonRetryable || attempt === maxRetries) throw err;
        const delay = Math.min(1000 * 2 ** attempt + Math.random() * 400, 15000);
        await sleep(delay);
      }
    }
    throw lastErr;
  }

  async initSchema(schemaSql) {
    const stmts = splitSqlStatements(schemaSql).map((sql) => ({ sql, args: [] }));
    await this.pipeline(stmts);
  }

  async upsertArticles(articles, { batchSize = 60 } = {}) {
    if (!articles || articles.length === 0) return 0;
    let written = 0;
    for (let i = 0; i < articles.length; i += batchSize) {
      const chunk = articles.slice(i, i + batchSize);
      const stmts = chunk.map((a) => ({ sql: UPSERT_SQL, args: articleToArgs(a) }));
      await this.pipeline(stmts);
      written += chunk.length;
    }
    return written;
  }

  async getCheckpoint(jobKey) {
    const [res] = await this.pipeline([
      {
        sql: 'SELECT job_key, cursor, rows_indexed, updated_at FROM archive_checkpoints WHERE job_key = ?',
        args: [jobKey],
      },
    ]);
    return res?.rows?.[0] || null;
  }

  async saveCheckpoint(jobKey, cursor, rowsIndexed) {
    await this.pipeline([
      {
        sql: `INSERT INTO archive_checkpoints (job_key, cursor, rows_indexed, updated_at)
              VALUES (?, ?, ?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
              ON CONFLICT(job_key) DO UPDATE SET
                cursor = excluded.cursor,
                rows_indexed = excluded.rows_indexed,
                updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')`,
        args: [jobKey, String(cursor), Number(rowsIndexed || 0)],
      },
    ]);
  }

  async searchFts(query, { fromYear = 2008, toYear = 2017, sourceId = null, limit = 20 } = {}) {
    const ftsQuery = buildFtsQuery(query);
    if (!ftsQuery) return [];
    const args = [ftsQuery, Number(fromYear), Number(toYear)];
    let sourceClause = '';
    if (sourceId) {
      sourceClause = 'AND a.source_id = ?';
      args.push(sourceId);
    }
    args.push(Number(limit));

    const [res] = await this.pipeline([
      {
        sql: `SELECT a.id, a.url, a.source_id, a.source_name, a.title, a.snippet,
                     a.author, a.published_at, a.year, a.origin, a.wayback_url,
                     bm25(articles_archive_fts, 10.0, 1.0) AS score
              FROM articles_archive_fts
              JOIN articles_archive a ON a.id = articles_archive_fts.rowid
              WHERE articles_archive_fts MATCH ?
                AND a.year >= ? AND a.year <= ?
                ${sourceClause}
              ORDER BY score ASC, a.published_at DESC
              LIMIT ?`,
        args,
      },
    ]);
    return res?.rows || [];
  }

  async getStats() {
    const [totalRes, bySourceRes, byYearRes] = await this.pipeline([
      { sql: 'SELECT COUNT(*) AS total FROM articles_archive', args: [] },
      { sql: BY_SOURCE_SQL, args: [] },
      { sql: 'SELECT year, COUNT(*) AS cnt FROM articles_archive GROUP BY year ORDER BY year ASC', args: [] },
    ]);
    return {
      total: totalRes?.rows?.[0]?.total ?? 0,
      bySource: bySourceRes?.rows || [],
      byYear: byYearRes?.rows || [],
    };
  }

  async existingUrls(urls) {
    const parts = chunked(urls, 200);
    const found = new Set();
    for (const group of chunked(parts, 10)) {
      const res = await this.pipeline(group.map((part) => ({ sql: existingSql(part.length), args: part })));
      for (const r of res) for (const row of r.rows) found.add(row.url);
    }
    return found;
  }

  async sizeBytes() {
    try {
      const [res] = await this.pipeline([{ sql: SIZE_SQL, args: [] }]);
      if (res?.rows?.[0]?.bytes) return Number(res.rows[0].bytes);
    } catch {
      // Not every server answers this question; the estimate below errs on the large side.
    }
    const [res] = await this.pipeline([{ sql: 'SELECT COUNT(*) AS total FROM articles_archive', args: [] }]);
    return Number(res?.rows?.[0]?.total || 0) * 11000;
  }

  async removeTrialRows() {
    await this.pipeline([{ sql: TRIAL_SQL, args: [] }]);
  }

  async close() {}
}

class NodeSqliteStore {
  constructor(dbPath, DatabaseSync) {
    mkdirSync(dirname(dbPath), { recursive: true });
    this.dbPath = dbPath;
    this.db = new DatabaseSync(dbPath);
    this.db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;');
    this.mode = 'local-node-sqlite';
  }

  async initSchema(schemaSql) {
    this.db.exec(schemaSql);
  }

  async upsertArticles(articles) {
    if (!articles || articles.length === 0) return 0;
    const stmt = this.db.prepare(UPSERT_SQL);
    this.db.exec('BEGIN');
    try {
      for (const a of articles) {
        stmt.run(...articleToArgs(a));
      }
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
    return articles.length;
  }

  async getCheckpoint(jobKey) {
    const row = this.db
      .prepare('SELECT job_key, cursor, rows_indexed, updated_at FROM archive_checkpoints WHERE job_key = ?')
      .get(jobKey);
    return row || null;
  }

  async saveCheckpoint(jobKey, cursor, rowsIndexed) {
    this.db
      .prepare(
        `INSERT INTO archive_checkpoints (job_key, cursor, rows_indexed, updated_at)
         VALUES (?, ?, ?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
         ON CONFLICT(job_key) DO UPDATE SET
           cursor = excluded.cursor,
           rows_indexed = excluded.rows_indexed,
           updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')`
      )
      .run(jobKey, String(cursor), Number(rowsIndexed || 0));
  }

  async searchFts(query, { fromYear = 2008, toYear = 2017, sourceId = null, limit = 20 } = {}) {
    const ftsQuery = buildFtsQuery(query);
    if (!ftsQuery) return [];
    const args = [ftsQuery, Number(fromYear), Number(toYear)];
    let sourceClause = '';
    if (sourceId) {
      sourceClause = 'AND a.source_id = ?';
      args.push(sourceId);
    }
    args.push(Number(limit));

    return this.db
      .prepare(
        `SELECT a.id, a.url, a.source_id, a.source_name, a.title, a.snippet,
                a.author, a.published_at, a.year, a.origin, a.wayback_url,
                bm25(articles_archive_fts, 10.0, 1.0) AS score
         FROM articles_archive_fts
         JOIN articles_archive a ON a.id = articles_archive_fts.rowid
         WHERE articles_archive_fts MATCH ?
           AND a.year >= ? AND a.year <= ?
           ${sourceClause}
         ORDER BY score ASC, a.published_at DESC
         LIMIT ?`
      )
      .all(...args);
  }

  async getStats() {
    const total = this.db.prepare('SELECT COUNT(*) AS total FROM articles_archive').get()?.total ?? 0;
    const bySource = this.db
      .prepare(BY_SOURCE_SQL)
      .all();
    const byYear = this.db
      .prepare('SELECT year, COUNT(*) AS cnt FROM articles_archive GROUP BY year ORDER BY year ASC')
      .all();
    return { total, bySource, byYear };
  }

  async existingUrls(urls) {
    const stmt = this.db.prepare('SELECT url FROM articles_archive WHERE url = ?');
    return new Set(urls.filter((u) => stmt.get(u)));
  }

  async sizeBytes() {
    return Number(this.db.prepare(SIZE_SQL).get().bytes);
  }

  async removeTrialRows() {
    this.db.exec(TRIAL_SQL);
  }

  async close() {
    this.db.close();
  }
}

function sqlLiteral(v) {
  if (v === null || v === undefined) return 'NULL';
  if (typeof v === 'number') return Number.isFinite(v) ? String(v) : '0';
  return `'${String(v).replace(/'/g, "''")}'`;
}

class CliSqliteStore {
  constructor(dbPath) {
    mkdirSync(dirname(dbPath), { recursive: true });
    this.dbPath = dbPath;
    this.mode = 'local-sqlite3-cli';
  }

  exec(sql, jsonMode = false) {
    const args = jsonMode ? ['-json', this.dbPath] : [this.dbPath];
    const out = execFileSync('sqlite3', args, {
      input: sql,
      encoding: 'utf8',
      maxBuffer: 32 * 1024 * 1024,
    });
    if (!jsonMode) return out;
    const trimmed = out.trim();
    return trimmed ? JSON.parse(trimmed) : [];
  }

  async initSchema(schemaSql) {
    this.exec(schemaSql, false);
  }

  async upsertArticles(articles) {
    if (!articles || articles.length === 0) return 0;
    const lines = ['BEGIN;'];
    for (const a of articles) {
      const vals = articleToArgs(a).map(sqlLiteral).join(', ');
      lines.push(
        `INSERT INTO articles_archive (url, source_id, source_name, title, title_folded, snippet, body_folded, author, published_at, year, origin, wayback_url) VALUES (${vals}) ` +
        `ON CONFLICT(url) DO UPDATE SET ` +
        `title = CASE WHEN length(excluded.title) > 0 THEN excluded.title ELSE articles_archive.title END, ` +
        `title_folded = CASE WHEN length(excluded.title_folded) > 0 THEN excluded.title_folded ELSE articles_archive.title_folded END, ` +
        `snippet = CASE WHEN length(excluded.snippet) > length(articles_archive.snippet) THEN excluded.snippet ELSE articles_archive.snippet END, ` +
        `body_folded = CASE WHEN length(excluded.body_folded) > length(articles_archive.body_folded) THEN excluded.body_folded ELSE articles_archive.body_folded END, ` +
        `author = CASE WHEN length(excluded.author) > 0 THEN excluded.author ELSE articles_archive.author END, ` +
        `published_at = excluded.published_at, year = excluded.year, origin = excluded.origin, ` +
        `wayback_url = CASE WHEN length(excluded.wayback_url) > 0 THEN excluded.wayback_url ELSE articles_archive.wayback_url END, ` +
        `indexed_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now');`
      );
    }
    lines.push('COMMIT;');
    this.exec(lines.join('\n'), false);
    return articles.length;
  }

  async getCheckpoint(jobKey) {
    const rows = this.exec(
      `SELECT job_key, cursor, rows_indexed, updated_at FROM archive_checkpoints WHERE job_key = ${sqlLiteral(jobKey)};`,
      true
    );
    return rows[0] || null;
  }

  async saveCheckpoint(jobKey, cursor, rowsIndexed) {
    this.exec(
      `INSERT INTO archive_checkpoints (job_key, cursor, rows_indexed, updated_at)
       VALUES (${sqlLiteral(jobKey)}, ${sqlLiteral(String(cursor))}, ${Number(rowsIndexed || 0)}, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
       ON CONFLICT(job_key) DO UPDATE SET
         cursor = excluded.cursor,
         rows_indexed = excluded.rows_indexed,
         updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now');`,
      false
    );
  }

  async searchFts(query, { fromYear = 2008, toYear = 2017, sourceId = null, limit = 20 } = {}) {
    const ftsQuery = buildFtsQuery(query);
    if (!ftsQuery) return [];
    const sourceClause = sourceId ? `AND a.source_id = ${sqlLiteral(sourceId)}` : '';
    return this.exec(
      `SELECT a.id, a.url, a.source_id, a.source_name, a.title, a.snippet,
              a.author, a.published_at, a.year, a.origin, a.wayback_url,
              bm25(articles_archive_fts, 10.0, 1.0) AS score
       FROM articles_archive_fts
       JOIN articles_archive a ON a.id = articles_archive_fts.rowid
       WHERE articles_archive_fts MATCH ${sqlLiteral(ftsQuery)}
         AND a.year >= ${Number(fromYear)} AND a.year <= ${Number(toYear)}
         ${sourceClause}
       ORDER BY score ASC, a.published_at DESC
       LIMIT ${Number(limit)};`,
      true
    );
  }

  async getStats() {
    const total = this.exec('SELECT COUNT(*) AS total FROM articles_archive;', true)[0]?.total ?? 0;
    const bySource = this.exec(
      `${BY_SOURCE_SQL};`,
      true
    );
    const byYear = this.exec(
      'SELECT year, COUNT(*) AS cnt FROM articles_archive GROUP BY year ORDER BY year ASC;',
      true
    );
    return { total, bySource, byYear };
  }

  async existingUrls(urls) {
    const found = new Set();
    for (const part of chunked(urls, 200)) {
      const rows = this.exec(`SELECT url FROM articles_archive WHERE url IN (${part.map(sqlLiteral).join(',')});`, true);
      for (const row of rows) found.add(row.url);
    }
    return found;
  }

  async sizeBytes() {
    return Number(this.exec(`${SIZE_SQL};`, true)[0]?.bytes || 0);
  }

  async removeTrialRows() {
    this.exec(`${TRIAL_SQL};`);
  }

  async close() {}
}

/**
 * Create a store backed by either local SQLite (--local-sqlite) or Turso HTTP Hrana v2.
 */
export async function createStore({ tursoUrl, tursoToken, localSqlitePath } = {}) {
  if (localSqlitePath) {
    try {
      const mod = await import('node:sqlite');
      if (mod?.DatabaseSync) {
        return new NodeSqliteStore(localSqlitePath, mod.DatabaseSync);
      }
    } catch {
      // Fall through to sqlite3 CLI on Node 20
    }
    return new CliSqliteStore(localSqlitePath);
  }

  const url = tursoUrl || process.env.TURSO_DATABASE_URL;
  const token = tursoToken || process.env.TURSO_AUTH_TOKEN;
  if (!url || !token) {
    throw new Error(
      'Missing Turso credentials. Set TURSO_DATABASE_URL and TURSO_AUTH_TOKEN, or pass --local-sqlite <path>.'
    );
  }
  return new TursoHttpStore(url, token);
}
