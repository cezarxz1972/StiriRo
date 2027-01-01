-- Shared Turso / SQLite FTS5 schema for StiriRo 2008-2017 Archive.
-- Must stay 100% synchronized with web/lib/turso.js.

CREATE TABLE IF NOT EXISTS articles_archive (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  url TEXT NOT NULL UNIQUE,
  source_id TEXT NOT NULL,
  source_name TEXT NOT NULL,
  title TEXT NOT NULL,
  title_folded TEXT NOT NULL,
  snippet TEXT NOT NULL DEFAULT '',
  body_folded TEXT NOT NULL DEFAULT '',
  author TEXT NOT NULL DEFAULT '',
  published_at TEXT NOT NULL,
  year INTEGER NOT NULL,
  origin TEXT NOT NULL,
  wayback_url TEXT NOT NULL DEFAULT '',
  indexed_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE INDEX IF NOT EXISTS idx_articles_archive_year_published
  ON articles_archive(year, published_at DESC);

CREATE INDEX IF NOT EXISTS idx_articles_archive_source_year
  ON articles_archive(source_id, year);

CREATE VIRTUAL TABLE IF NOT EXISTS articles_archive_fts USING fts5(
  title_folded,
  body_folded,
  content='articles_archive',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS articles_archive_ai AFTER INSERT ON articles_archive BEGIN
  INSERT INTO articles_archive_fts(rowid, title_folded, body_folded)
  VALUES (new.id, new.title_folded, new.body_folded);
END;

CREATE TRIGGER IF NOT EXISTS articles_archive_ad AFTER DELETE ON articles_archive BEGIN
  INSERT INTO articles_archive_fts(articles_archive_fts, rowid, title_folded, body_folded)
  VALUES ('delete', old.id, old.title_folded, old.body_folded);
END;

CREATE TRIGGER IF NOT EXISTS articles_archive_au AFTER UPDATE ON articles_archive BEGIN
  INSERT INTO articles_archive_fts(articles_archive_fts, rowid, title_folded, body_folded)
  VALUES ('delete', old.id, old.title_folded, old.body_folded);
  INSERT INTO articles_archive_fts(rowid, title_folded, body_folded)
  VALUES (new.id, new.title_folded, new.body_folded);
END;

CREATE TABLE IF NOT EXISTS archive_checkpoints (
  job_key TEXT PRIMARY KEY,
  cursor TEXT NOT NULL,
  rows_indexed INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);
