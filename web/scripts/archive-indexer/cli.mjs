#!/usr/bin/env node
// CLI entrypoint for the StiriRo 2008-2017 Archive Indexer (Turso FTS5 + local SQLite).
// Zero native or external dependencies (Node 20+ ESM).

import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createStore } from './turso.mjs';
import { harvestWp, WP_SOURCES } from './wp-harvest.mjs';
import { harvestCc, CC_DOMAINS, CC_CRAWLS } from './cc-harvest.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const SCHEMA_PATH = join(__dirname, 'schema.sql');

const HELP = `
StiriRo 2008-2017 Archive Indexer (Turso SQLite FTS5)

Usage:
  node web/scripts/archive-indexer/cli.mjs <command> [options]

Commands:
  init-schema   Create tables, indexes, FTS5 virtual table, triggers, and checkpoints
  wp            Harvest 2008-2017 Romanian WP REST archives month-by-month
  cc            Harvest 2008-2017 Romanian news from Common Crawl (data.commoncrawl.org)
  search-test   Run an FTS5 search query and print matching articles + index stats

Storage options (default: TURSO_DATABASE_URL + TURSO_AUTH_TOKEN env vars):
  --local-sqlite <path>   Use a local SQLite file instead of Turso HTTP API

Common harvest options:
  --from-year <YYYY>      Start year (default: 2008)
  --to-year <YYYY>        End year (default: 2017)
  --dry-run               Fetch & parse without writing to the database
  --no-resume             Ignore saved archive_checkpoints and start from beginning
  --delay-ms <ms>         Polite delay between requests

WP options:
  --sources <a,b>         Filter WP sources (${WP_SOURCES.map((s) => s.id).join(', ')})
  --max-pages <N>         Max pages (100 posts/page) per month (0 = unlimited up to 100)
  --max-months <N>        Max months per source (0 = unlimited)
  --per-page <N>          Posts per WP API page (default: 100)

Common Crawl options:
  --domain <a,b>          Filter CC domains/IDs (${CC_DOMAINS.map((d) => d.id).slice(0, 8).join(', ')}, ...)
  --crawl <id,id>         Filter crawl IDs (e.g. CC-MAIN-2014-10, default: all 2008-2017)
  --max-articles <N>      Max extracted articles per domain+crawl (0 = unlimited)
  --max-blocks <N>        Max CDX gzip blocks per domain+crawl (0 = unlimited)

Search-test options:
  --q <query>             Search query (supports "exact phrase" and diacritics)
  --source <id>           Optional source_id filter
  --limit <N>             Max results (default: 10)
`.trim();

function parseArgs(argv) {
  const cmd = argv[0] && !argv[0].startsWith('-') ? argv[0] : null;
  const opts = {};
  const positional = [];

  for (let i = cmd ? 1 : 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      opts.help = true;
      continue;
    }
    if (arg.startsWith('--')) {
      const eq = arg.indexOf('=');
      if (eq !== -1) {
        opts[arg.slice(2, eq)] = arg.slice(eq + 1);
      } else {
        const key = arg.slice(2);
        const next = argv[i + 1];
        if (next === undefined || next.startsWith('--')) {
          opts[key] = true;
        } else {
          opts[key] = next;
          i++;
        }
      }
    } else {
      positional.push(arg);
    }
  }
  return { cmd, opts, positional };
}

function splitCsv(val) {
  if (!val || typeof val !== 'string') return null;
  const items = val.split(',').map((s) => s.trim().toLowerCase()).filter(Boolean);
  return items.length > 0 ? items : null;
}

function splitCsvPreserveCase(val) {
  if (!val || typeof val !== 'string') return null;
  const items = val.split(',').map((s) => s.trim()).filter(Boolean);
  return items.length > 0 ? items : null;
}

async function main() {
  const { cmd, opts, positional } = parseArgs(process.argv.slice(2));

  if (!cmd || opts.help || cmd === 'help') {
    console.log(HELP);
    process.exit(0);
  }

  const store = await createStore({
    localSqlitePath: typeof opts['local-sqlite'] === 'string' ? opts['local-sqlite'] : undefined,
  });

  try {
    console.log(`[store] Connected via ${store.mode}` + (opts['local-sqlite'] ? ` (${opts['local-sqlite']})` : ''));

    if (cmd === 'init-schema') {
      const schemaSql = readFileSync(SCHEMA_PATH, 'utf8');
      await store.initSchema(schemaSql);
      console.log('[init-schema] Schema initialized successfully.');
      const stats = await store.getStats();
      console.log(`[init-schema] Current rows in articles_archive: ${stats.total}`);
      return;
    }

    if (cmd === 'wp') {
      const summary = await harvestWp(store, {
        fromYear: Number(opts['from-year'] || 2008),
        toYear: Number(opts['to-year'] || 2017),
        sources: splitCsv(opts.sources || opts.source),
        maxPagesPerMonth: Number(opts['max-pages'] || 0),
        maxMonths: Number(opts['max-months'] || 0),
        perPage: Number(opts['per-page'] || 100),
        delayMs: opts['delay-ms'] !== undefined ? Number(opts['delay-ms']) : 250,
        dryRun: Boolean(opts['dry-run']),
        resume: !opts['no-resume'],
      });
      console.log('\n[wp] Summary:', JSON.stringify(summary, null, 2));
      return;
    }

    if (cmd === 'cc') {
      const summary = await harvestCc(store, {
        fromYear: Number(opts['from-year'] || 2008),
        toYear: Number(opts['to-year'] || 2017),
        domains: splitCsv(opts.domain || opts.domains || opts.sources || opts.source),
        crawls: splitCsvPreserveCase(opts.crawl || opts.crawls),
        maxArticles: Number(opts['max-articles'] || 0),
        maxBlocks: Number(opts['max-blocks'] || 0),
        delayMs: opts['delay-ms'] !== undefined ? Number(opts['delay-ms']) : 150,
        dryRun: Boolean(opts['dry-run']),
        resume: !opts['no-resume'],
      });
      console.log('\n[cc] Summary:', JSON.stringify(summary, null, 2));
      return;
    }

    if (cmd === 'search-test') {
      const stats = await store.getStats();
      console.log(`[stats] Total archived articles: ${stats.total}`);
      if (stats.bySource.length > 0) {
        console.log('[stats] By source:', stats.bySource.map((r) => `${r.source_id}=${r.cnt}`).join(', '));
      }
      if (stats.byYear.length > 0) {
        console.log('[stats] By year:', stats.byYear.map((r) => `${r.year}=${r.cnt}`).join(', '));
      }

      const query = opts.q || positional.join(' ');
      if (!query) {
        console.log('[search-test] Pass --q "<query>" to run an FTS5 search.');
        return;
      }

      const t0 = Date.now();
      const rows = await store.searchFts(query, {
        fromYear: Number(opts['from-year'] || 2008),
        toYear: Number(opts['to-year'] || 2017),
        sourceId: opts.source || null,
        limit: Number(opts.limit || 10),
      });
      const elapsed = Date.now() - t0;
      console.log(`\n[search-test] Query=${JSON.stringify(query)} -> ${rows.length} hit(s) in ${elapsed}ms:`);
      for (const r of rows) {
        console.log(`  - [${r.published_at.slice(0, 10)}] (${r.source_name}/${r.origin}) ${r.title}`);
        console.log(`    ${r.url}`);
      }
      return;
    }

    if (cmd === 'list-sources') {
      console.log('WP sources:', WP_SOURCES.map((s) => `${s.id} (${s.minYear}+)`).join(', '));
      console.log('CC domains:', CC_DOMAINS.map((d) => `${d.id} (${d.domain})`).join(', '));
      console.log('CC crawls:', CC_CRAWLS.map((c) => c.id).join(', '));
      return;
    }

    console.error(`Unknown command: ${cmd}\n`);
    console.error(HELP);
    process.exit(1);
  } finally {
    await store.close();
  }
}

main().catch((err) => {
  console.error('[fatal]', err?.stack || err?.message || err);
  process.exit(1);
});
