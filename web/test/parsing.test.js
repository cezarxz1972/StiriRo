// Runs the web port against the same saved pages the Swift tests use (Tests/StiriCoreTests/Fixtures).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildSource, latestFromRSS, mergeWire, searchEndpoints } from '../lib/services.js';
import { rank } from '../lib/ranking.js';
import { listingItems } from '../lib/parse.js';
import { extractArticle, normalizeVideoURL } from '../lib/extract.js';
import { parseRomanianDate, PRECISION } from '../lib/dates.js';
import { normalizeAuthor, bestAuthor, canonical, slug } from '../lib/text.js';
import { sourceOf } from '../lib/sources.js';

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'Tests', 'StiriCoreTests', 'Fixtures');
const read = (f) => fs.readFileSync(path.join(dir, f), 'utf8');
const FILES = {
  digi24: ['feed_digi.xml', 'home_digi.html'], protv: ['feed_protv.xml', 'home_protv.html'],
  observator: ['feed_obs.xml', 'home_obs.html'], agerpres: [null, 'home_agerpres.html'],
  kanald: ['feed_kanald.xml', 'home_kanald.html'], hotnews: ['feed_hotnews.xml', 'home_hotnews.html'],
};
const NOW = Date.parse('2026-12-13T00:30:00Z');
const built = Object.fromEntries(Object.entries(FILES).map(([s, [f, h]]) => [s, buildSource(s, f && read(f), read(h), NOW)]));

test('every outlet yields articles with images and homepage order', () => {
  for (const [source, r] of Object.entries(built)) {
    assert.ok(r.articles.length >= 15, `${source}: ${r.articles.length} articles`);
    assert.ok(r.slugs.length >= 20, `${source}: ${r.slugs.length} slugs`);
    const withImages = r.articles.filter((a) => a.imageURL).length;
    assert.ok(withImages / r.articles.length > 0.6, `${source}: ${withImages} images`);
  }
});

test('ranking puts the cross-source Serbia story first, as in the Mac app', () => {
  const all = Object.values(built).flatMap((r) => r.articles);
  const slugs = Object.fromEntries(Object.values(built).map((r) => [r.source, r.slugs]));
  const stories = rank(all, slugs, Math.max(...all.map((a) => a.publishedAt)));
  assert.match(stories[0].lead.title, /Serbia/);
  assert.ok(stories[0].sourceCount >= 5);
  assert.ok(stories.slice(0, 10).every((s) => !s.lead.isNoise));
});

test('reader extracts body, author and video for each outlet', () => {
  const cases = [
    ['article_digi.html', 'https://www.digi24.ro/stiri/actualitate/x-4077061', { author: 'Alexandru Costea' }],
    ['article_protv_video.html', 'https://stirileprotv.ro/stiri/a/b.html', { video: 'stream' }],
    ['article_obs.html', 'https://observatornews.ro/extern/a-675395.html', { video: 'embed' }],
    ['article_kanald.html', 'https://www.kanald.ro/a-20552452', { video: 'stream' }],
    ['article_hotnews.html', 'https://hotnews.ro/a-2430487', { author: 'Ana Teșcan' }],
    ['article_agerpres.html', 'https://agerpres.ro/x/2026/12/12/a--1621851', { video: 'embed' }],
  ];
  for (const [file, url, expect] of cases) {
    const a = extractArticle(read(file), url);
    assert.notEqual(a.method, 'feedSummary', file);
    assert.ok(a.blocks.filter((b) => b.type === 'paragraph').length >= 3, file);
    assert.ok(!a.blocks.some((b) => /publicitate|abonea/i.test(b.text ?? '')), `${file} has ad text`);
    if (expect.author) assert.equal(a.author, expect.author);
    if (expect.video) assert.equal(a.video?.kind, expect.video, file);
    if (a.video) assert.ok(a.video.url.startsWith('https://'));
  }
});

test('Romanian dates keep their precision', () => {
  assert.equal(parseRomanianDate('pe 23.06.2020 la 23:15').precision, PRECISION.minute);
  assert.equal(new Date(parseRomanianDate('pe 23.06.2020 la 23:15').date).toISOString(), '2020-06-23T20:15:00.000Z');
  assert.equal(parseRomanianDate('Duminică, 14 mai 2023 ora 10:22').precision, PRECISION.minute);
  assert.equal(parseRomanianDate('2026-12-12T22:59:22+02:00').precision, PRECISION.second);
  assert.equal(new Date(parseRomanianDate('12 decembrie 2026').date).toISOString(), '2026-12-12T10:00:00.000Z');
});

test('authors: journalist beats desk, prefixes stripped', () => {
  assert.equal(normalizeAuthor('De Ion Popescu'), 'Ion Popescu');
  assert.equal(normalizeAuthor('Autor: Ana Ionescu | 12.12.2026'), 'Ana Ionescu');
  assert.equal(normalizeAuthor('Decebal Mihai'), 'Decebal Mihai');
  assert.equal(bestAuthor(['Redacția Digi24', 'Maria Pop']), 'Maria Pop');
});

test('URLs, video safety and source detection', () => {
  assert.equal(canonical('https://www.digi24.ro/stiri/a-1/?utm=x#y'), 'https://digi24.ro/stiri/a-1');
  assert.equal(slug('https://stirileprotv.ro/stiri/x/abc-def.html'), 'abc-def');
  assert.equal(normalizeVideoURL('javascript:alert(1)'), null);
  assert.equal(normalizeVideoURL('//cdn.x.ro/v.mp4?a=1&amp;amp;b=2'), 'https://cdn.x.ro/v.mp4?a=1&b=2');
  assert.equal(sourceOf('https://www.kanald.ro/x'), 'kanald');
  assert.equal(sourceOf('https://evil.example/x'), null);
  assert.equal(sourceOf('https://hotnews.ro.evil.example/x'), null);
});

test('latest wire keeps the most precise copy, newest first', () => {
  const base = { source: 'digi24', title: 't', summary: '', url: 'https://www.digi24.ro/stiri/a-1234567', isNoise: false };
  const items = mergeWire([
    { article: { ...base, id: 'a', publishedAt: 1000, author: null }, precision: PRECISION.minute },
    { article: { ...base, id: 'a', publishedAt: 1500, author: 'Ion Pop' }, precision: PRECISION.second },
    { article: { ...base, id: 'b', publishedAt: 2000 }, precision: PRECISION.second },
  ], 10_000);
  assert.deepEqual(items.map((i) => i.id), ['b', 'a']);
  assert.equal(items[1].publishedAt, 1500);
  assert.equal(items[1].author, 'Ion Pop');
});

test('search endpoints match the verified archive URLs', () => {
  assert.equal(searchEndpoints('digi24', 'Nicușor Dan', 2)[0].url, 'https://www.digi24.ro/cautare?q=Nicu%C8%99or%20Dan&p=2');
  assert.equal(searchEndpoints('observator', 'Nicușor Dan', 1)[0].url, 'https://observatornews.ro/articole-despre/nicusor+dan/');
  assert.match(searchEndpoints('hotnews', 'x', 1)[0].url, /wp-json\/wp\/v2\/posts\?search=x/);
});

test('an article written in one <p> with double <br> is split into paragraphs (Agerpres)', () => {
  const part = 'Procurorii au dispus trimiterea în judecată a doi directori ai uzinei pentru luare de mită. '.repeat(3).trim();
  const html = `<h1>Titlu</h1><div class="article"><div class="mx-auto pt-3"><p>${part}<br>\n<br>\nPotrivit DNA,<br>${part}<br><br>${part}</p></div></div>`;
  const a = extractArticle(html, 'https://agerpres.ro/justitie/2026/12/22/a--1624730');
  assert.equal(a.method, 'sourceRules');
  assert.equal(a.blocks.length, 3);
  assert.ok(a.blocks[1].text.startsWith('Potrivit DNA, Procurorii'));
});

test("Digi24's feed date is the last edit: the sitemap gives the publication time", () => {
  const now = Date.parse('2026-12-24T15:30:00+02:00');
  const url = 'https://www.digi24.ro/stiri/actualitate/social/imagini-cu-un-tanar-intr-un-tramvai-4093557';
  const feed = `<rss><channel><item><title>Imagini cu un tânăr într-un tramvai</title><link>${url}</link><pubDate>Thu, 24 Dec 2026 14:09:26 +0200</pubDate></item></channel></rss>`;
  const dates = `<urlset><url><loc>${url}</loc><news:news><news:publication_date>2026-12-24T13:07:42+02:00</news:publication_date></news:news></url></urlset>`;
  const [item] = mergeWire(latestFromRSS('digi24', feed, now, dates), now);
  assert.equal(item.publishedAt, Date.parse('2026-12-24T13:07:42+02:00'));
  assert.equal(item.updatedAt, Date.parse('2026-12-24T14:09:26+02:00'));
  // Without the sitemap an edit time never passes for a publication time.
  assert.equal(latestFromRSS('digi24', feed, now).length, 0);
});

test("a card without a date never takes its neighbour's, and a feed's time beats a card's", () => {
  const a = 'https://www.digi24.ro/stiri/actualitate/sanatate/cum-previi-infectiile-urinare-4092685';
  const b = 'https://www.digi24.ro/stiri/actualitate/social/imagini-cu-un-tanar-intr-un-tramvai-4093557';
  const html = `<article><h3><a href="${a}">Cum previi infecțiile urinare?</a></h3><time datetime="2026-12-24T11:00:19+02:00">acum 5 ore</time></article>
    <article><h3><a href="${b}">Imagini cu un tânăr într-un tramvai</a></h3></article>`;
  const items = listingItems(html, 'digi24');
  assert.equal(items.find((i) => i.url === a).published.date, Date.parse('2026-12-24T11:00:19+02:00'));
  assert.equal(items.find((i) => i.url === b).published, null);
  const copy = (publishedAt) => ({ id: b, publishedAt, title: 't', source: 'digi24' });
  const merged = mergeWire([{ article: copy(1000), precision: PRECISION.second, fromPage: true }, { article: copy(5000), precision: PRECISION.minute }], 9000);
  assert.equal(merged[0].publishedAt, 5000);
});
