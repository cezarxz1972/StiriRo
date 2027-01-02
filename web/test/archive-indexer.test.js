// The 2008-2017 indexer: what it reads from old pages, and how it goes on, stops and waits.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { readOldPage } from '../scripts/archive-indexer/old-pages.mjs';
import { harvestCc, isLikelyArticleUrl, setPace, storyUrl } from '../scripts/archive-indexer/cc-harvest.mjs';
import { createStore } from '../scripts/archive-indexer/turso.mjs';

const TEXT = '<p>Guvernul a anuntat marti ca salariile din sectorul public cresc de la 1 ianuarie 2016, dupa discutii cu sindicatele.</p><p>Ministrul a spus ca banii sunt prevazuti in buget si ca legea ajunge la Parlament saptamana viitoare.</p>';
const page = (title, body, head = '') => `<html><head><title>${title}</title>${head}</head><body><h1><a href="/">Site</a></h1>${body}</body></html>`;
const H = 'Salariile bugetarilor cresc din ianuarie';
const url = (site) => `http://www.${site}.ro/stiri/salariile-bugetarilor-cresc-din-ianuarie-123456.html`;
const read = (html, site = 'evz', ts = '20140821100000') => readOldPage(html, url(site), ts);

test('the date beside the headline wins over the calendar, the sidebar and the days named in the story', () => {
  const r = read(page(H, `<div>Joi, 21 august 2014</div><h1>${H}</h1><p class="info">2 nov 2008</p>${TEXT}<span class="date">20 August 2014</span>`));
  assert.equal(r.publishedAt, '2008-11-02T12:00:00Z');
  assert.equal(r.year, 2008);
  assert.match(r.bodyFolded, /^guvernul a anuntat marti/);
});

test('a page without its own date is left out, never dated by the day of the copy', () => {
  let why = '';
  assert.equal(readOldPage(page(H, `<div>Joi, 21 august 2014</div><h1>${H}</h1>${TEXT}`), url('evz'), '20140821100000', (w) => { why = w; }), null);
  assert.equal(why, 'date');
});

test('dates as each outlet printed them', () => {
  const after = (s) => read(page(H, `<h1>${H}</h1>${s}${TEXT}`))?.publishedAt;
  assert.equal(after('<div class="header">PUBLICAT</div> Miercuri, 9 Iulie 2008 11:22 <div class="header">ACTUALIZAT</div> Joi, 10 Iulie 2008 01:58'), '2008-07-09T08:22:00Z', 'Realitatea');
  assert.equal(after('<span class="date">Publicat Mar&#355;i, 07 septembrie 2010</span>'), '2010-09-07T12:00:00Z', 'Cotidianul');
  assert.equal(after('<p><span>POSTAT:</span> 07 Mai 2011, Ora 15:40</p>'), '2011-05-07T12:40:00Z', 'Libertatea');
  assert.equal(after('<div>Ultimul update: Vineri 14 Decembrie 2012 07:01<br>Data publicarii: Marti 11 Decembrie 2012 19:12</div>'), '2012-12-11T17:12:00Z', 'ProTV 2017');
  assert.equal(after('<p class="articleInfo">Monday, 21 July 2008. </p>'), '2008-07-21T12:00:00Z', 'EVZ');
  assert.equal(after('<span itemprop="datePublished" content="2014-02-25T20:40:10-+0200">marti</span>'), '2014-02-25T18:40:00Z', 'EVZ 2016');
  assert.equal(after('<a href="/arhiva">13 Mar 2012</a>'), '2012-03-13T12:00:00Z', 'Wall-Street.ro');
  assert.equal(after('<div class="right">acum 1 an 9 zile</div>'), '2013-08-12T12:00:00Z', 'ProTV 2011-2013');
  assert.equal(read(page(H, `<p class="art-date">MARTI, 06 SEPTEMBRIE 2011</p><h1>${H}</h1>${TEXT}`), 'a1').publishedAt, '2011-09-06T12:00:00Z', 'A1');
  const digi = read(page(H, `<div data-owner="Dan Stancu" data-date="Thu, 17 Oct 2013, 17:34"><h1>${H}</h1>${TEXT}</div>`, '<meta name="date" content="2014-08-21 10:00:00">'), 'digi24');
  assert.equal(digi.publishedAt, '2013-10-17T14:34:00Z', 'Digi24: its meta "date" is the day of the copy');
});

test('a date after the day of the copy is not a publication date', () => {
  assert.equal(read(page(H, `<h1>${H}</h1><p>12 mai 2016</p>${TEXT}`)), null);
});

test('the headline is the story\'s, not the site\'s name or its slogan', () => {
  const old = page('Ştirile Pro TV', `<h1><span>Ştirile Pro TV</span></h1><h1>${H}</h1><span>Data publicarii: 20 Martie 2010</span>${TEXT}`, '<meta property="og:title" content="Ştirile Pro TV">');
  assert.equal(read(old, 'stirileprotv').title, H);
  assert.equal(read(page(`EVZ.ro -- ${H}`, `<div>${TEXT}</div><div>Publicat: 3 mai 2010</div>`)).title, H);
  assert.equal(read(page(`${H} | Realitatea .NET`, `<h1>${H}</h1><p>3 mai 2010</p>${TEXT}`)).title, H);
});

test('comments and lists of other stories stay out of the text', () => {
  const r = read(page(H, `<h1>${H}</h1><p>3 mai 2010</p>${TEXT}<h3>Comentarii</h3><div class="commentBox">Un cititor suparat scrie aici despre cu totul altceva, foarte pe larg si fara rost.</div>`));
  assert.doesNotMatch(r.bodyFolded, /cititor/);
});

test('addresses that are not stories are not asked for', () => {
  for (const u of ['http://adevarul.ro/news/politica/titlu-1_58cee15d5ab6550cb87d067c/comment/16.html', 'http://www.wall-street.ro/catalog/anunt/4884/ARDES-COSMETICI-SRL.html', 'http://jurnalul.ro/webcam/suior-1-427.html', 'http://adevarul.ro/toate-stirile/pagina-136490.html', 'http://adevarul.ro/continut/stiri/ocpi-dolj']) assert.equal(isLikelyArticleUrl(u), false, u);
  assert.equal(isLikelyArticleUrl(url('evz')), true);
  assert.equal(storyUrl('http://www.libertatea.ro/elle/titlu-123?utm_source=x&utm_medium=FB#a'), 'http://www.libertatea.ro/elle/titlu-123');
});

// --- a whole run against a stand-in Common Crawl ---

const CRAWL = 'CC-MAIN-2014-35';
let refuse = 0;
let broken = false;

function memoryStore() {
  const rows = new Map();
  const marks = new Map();
  return {
    rows, marks, bytes: 1e6, rowsWritten: 0, trial: 0,
    async getCheckpoint(k) { return marks.get(k) || null; },
    async saveCheckpoint(k, cursor, n) { marks.set(k, { cursor, rows_indexed: n }); },
    async existingUrls(urls) { return new Set(urls.filter((u) => rows.has(u))); },
    async upsertArticles(list) { list.forEach((a) => rows.set(a.url, a)); this.rowsWritten += list.length * 8; return list.length; },
    async sizeBytes() { return this.bytes; },
    async removeTrialRows() { this.trial++; },
  };
}

beforeEach(() => {
  refuse = 0;
  broken = false;
  const record = (n) => gzipSync(`WARC/1.0\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n${page(H, `<h1>${H}</h1><p>${n} mai 2010</p>${TEXT}`)}`);
  const line = (n) => `ro,evz)/stiri/salariile-bugetarilor-cresc-${n} 20140821100000 ${JSON.stringify({ url: `http://www.evz.ro/stiri/salariile-bugetarilor-cresc-din-ianuarie-${n}.html`, mime: 'text/html', status: '200', length: '10', offset: String(n), filename: 'warc.gz' })}`;
  const blocks = { 0: gzipSync([1, 2, 3].map(line).join('\n')), 500: gzipSync([4, 5].map(line).join('\n')) };
  const idx = ['ro,evz)/a 2014\tcdx.gz\t0\t500\t1', 'ro,evz)/b 2014\tcdx.gz\t500\t500\t2', 'ro,zzz)/ 2014\tcdx.gz\t1000\t5\t3', ''].join('\n');
  globalThis.fetch = async (u, { method, headers } = {}) => {
    if (refuse > 0) { refuse--; return new Response('no', { status: 403 }); }
    const from = Number(/bytes=(\d+)/.exec(headers?.Range || '')?.[1] || 0);
    if (String(u).endsWith('cluster.idx')) return new Response(method === 'HEAD' ? null : idx, { status: 200, headers: { 'content-length': String(idx.length) } });
    if (String(u).endsWith('cdx.gz')) return new Response(blocks[from] || '', { status: 206 });
    return broken ? new Response('', { status: 400 }) : new Response(record(from), { status: 206 });
  };
});

const run = (store, more = {}) => {
  setPace(0, [1, 1]);
  return harvestCc(store, { domains: ['evz'], crawls: [CRAWL], delayMs: 0, log: () => {}, ...more });
};
const mark = (store) => store.marks.get(`cc2:${CRAWL}:evz`)?.cursor;

test('a run indexes every block once, and the next one has nothing left to do', async () => {
  const store = memoryStore();
  const first = await run(store);
  assert.equal(first.articlesIndexed, 5);
  assert.equal(mark(store), 'DONE');
  assert.equal(store.rows.get('http://www.evz.ro/stiri/salariile-bugetarilor-cresc-din-ianuarie-4.html').published_at, '2010-05-04T12:00:00Z');
  assert.equal((await run(store)).articlesIndexed, 0);
  assert.equal(store.trial, 1, 'the trial rows are removed once');
});

test('a capped run leaves the rest of its block for the next run', async () => {
  const store = memoryStore();
  await run(store, { maxArticles: 2 });
  assert.equal(mark(store), '0');
  await run(store);
  assert.equal(store.rows.size, 5);
});

test('a story already indexed under https is not read or written again', async () => {
  const store = memoryStore();
  store.rows.set('https://evz.ro/stiri/salariile-bugetarilor-cresc-din-ianuarie-1.html', {});
  const r = await run(store);
  assert.equal(r.alreadyIndexed, 1);
  assert.equal(r.articlesIndexed, 4);
});

test('it stops before the free plan runs out of space or writes', async () => {
  const full = memoryStore();
  full.bytes = 4.6e9;
  assert.match((await run(full)).stopped, /storage/);
  assert.equal(full.rows.size, 0);
  const busy = memoryStore();
  assert.match((await run(busy, { maxRowsWritten: 20 })).stopped, /rows written/);
  assert.equal(busy.rows.size, 3);
  assert.equal(mark(busy), '1');
});

test('a refusal is waited out; refusals without end stop the run and lose nothing', async () => {
  const store = memoryStore();
  refuse = 1;
  assert.equal((await run(store)).articlesIndexed, 5);
  const other = memoryStore();
  refuse = Infinity;
  assert.match((await run(other)).stopped, /refuses/);
  assert.notEqual(mark(other), 'DONE');
});

test('the counts are read from the indexes, not from the stories', async () => {
  const store = await createStore({ localSqlitePath: ':memory:' });
  await store.initSchema(readFileSync(new URL('../scripts/archive-indexer/schema.sql', import.meta.url), 'utf8'));
  const story = (id, source, year) => ({
    url: `http://${source}.ro/${id}`, source_id: source, source_name: source.toUpperCase(), title: 't', title_folded: 't',
    published_at: `${year}-05-04T12:00:00Z`, year, origin: 'commoncrawl',
  });
  await store.upsertArticles([story(1, 'zf', 2009), story(2, 'evz', 2010), story(3, 'evz', 2010)]);
  const stats = await store.getStats();
  assert.equal(stats.total, 3);
  assert.deepEqual(stats.bySource.map((r) => [r.source_id, r.source_name, r.cnt]), [['evz', 'EVZ', 2], ['zf', 'ZF', 1]]);
  assert.deepEqual(stats.byYear.map((r) => [r.year, r.cnt]), [[2009, 1], [2010, 2]]);
});
