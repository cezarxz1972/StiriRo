// Whole searches against stand-in outlets: which pages are asked for, and what comes of the answers.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { gzipSync } from 'node:zlib';
import { searchArchives, resetArchive } from '../lib/archive.js';
import { protvCard, protvPage, protvAuthorPage, observatorCard, observatorPage, agerpresPage } from './pages.js';

const NOW = Date.parse('2027-01-01T20:00:00+02:00');
let asked = [];

/** Answers by the beginning of the address; anything else is 404. */
function outlets(pages) {
  globalThis.fetch = async (url) => {
    const u = String(url);
    asked.push(u);
    const key = Object.keys(pages).filter((k) => u === k || (k.endsWith('*') && u.startsWith(k.slice(0, -1)))).sort((a, b) => b.length - a.length)[0];
    const answer = key == null ? 404 : typeof pages[key] === 'function' ? await pages[key](u) : pages[key];
    if (answer === 'broken') throw new TypeError('fetch failed');
    return typeof answer === 'number' ? new Response('<h1>nu</h1>', { status: answer }) : new Response(answer, { status: 200 });
  };
}

beforeEach(() => { asked = []; resetArchive(); });
const search = (q, options = {}) => searchArchives(q, { now: NOW, budget: 3000, pause: 0, ...options });

const P = 'https://stirileprotv.ro';
const tags = (...slugs) => `<urlset>${slugs.map((s) => `<url><loc>${P}/stiri-despre/${s}/</loc></url>`).join('')}</urlset>`;
const authors = (...slugs) => `<urlset>${slugs.map((s) => `<url><loc>${P}/autor/${s}/</loc></url>`).join('')}</urlset>`;
const month = (...items) => `<urlset>${items.map(([path, date]) => `<url><loc>${P}/stiri/${path}.html</loc><lastmod>${date}</lastmod></url>`).join('')}</urlset>`;
const lists = { [`${P}/sitemap-tags.xml`]: tags('bugetari', 'buget', 'klaus-iohannis', 'colectiv', 'carmen-iohannis', 'club-colectiv'), [`${P}/sitemap-authors.xml`]: authors('sabrina-saghin', 'sebastian-popescu') };
const inviere = protvCard({ slug: 'politic/iohannis-la-slujba-de-inviere', title: 'Klaus Iohannis, la slujba de Înviere', date: '2026-04-05T13:46:00+03:00' });

test('no search ever asks for a page the outlets close to programs, nor for protv.md', async () => {
  outlets({});
  for (const mode of ['all', 'author']) {
    for (const q of ['Iohannis', 'Klaus Iohannis', 'Andreea Popescu', 'buget 2023', 'Colectiv 2015', 'xqzvblorptu']) {
      for (const page of [1, 2]) await search(q, { mode, page });
      resetArchive();
    }
  }
  const closed = [/stirileprotv\.ro\/cautare/, /agerpres\.ro\/(search|advanced_search)/, /kanald\.ro\/(cauta|\?s=|page\/)/, /observatornews\.ro\/cautare/, /protv\.md/];
  for (const u of asked) for (const rule of closed) assert.doesNotMatch(u, rule);
  assert.ok(asked.length > 50);
});

test('ProTV: the subject comes from its own list of subjects, never guessed', async () => {
  outlets({ ...lists, [`${P}/stiri-despre/klaus-iohannis/`]: protvPage('klaus-iohannis', inviere) });
  const found = await search('Iohannis', { sources: ['protv'] });
  assert.deepEqual(found.articles.map((a) => a.title), ['Klaus Iohannis, la slujba de Înviere']);
  assert.ok(!asked.includes(`${P}/stiri-despre/iohannis/`));
  assert.ok(asked.includes(`${P}/stiri-despre/carmen-iohannis/`));
});

test('ProTV: the exact subject goes before one that only begins like it', async () => {
  outlets(lists);
  await search('buget', { sources: ['protv'] });
  assert.ok(asked.indexOf(`${P}/stiri-despre/buget/`) > 0);
  const second = asked.indexOf(`${P}/stiri-despre/bugetari/`);
  assert.ok(second < 0 || second > asked.indexOf(`${P}/stiri-despre/buget/`));
});

test('ProTV: 404 means no results, not a source that failed', async () => {
  outlets(lists);
  for (const q of ['Iohannis', 'xqzvblorptu']) {
    const found = await search(q, { sources: ['protv'] });
    assert.deepEqual(found.articles, []);
    assert.deepEqual([found.failed, found.refused, found.paused], [[], [], []]);
  }
});

test('ProTV: no answer at all is a failure, and a refusal is said as one and not insisted on', async () => {
  outlets({ [`${P}/*`]: 'broken' });
  assert.deepEqual((await search('Iohannis', { sources: ['protv'] })).failed, ['protv']);
  resetArchive();
  asked = [];
  outlets({ [`${P}/*`]: 429 });
  assert.deepEqual((await search('Iohannis', { sources: ['protv'] })).refused, ['protv']);
  const before = asked.length;
  assert.ok(before <= 2);
  assert.deepEqual((await search('buget', { sources: ['protv'] })).paused, ['protv']);
  assert.equal(asked.length, before);
});

test('ProTV: a year is read from its month files and the headline from the story itself', async () => {
  const story = `${P}/stiri/politic/legea-bugetului-a-fost-adoptata.html`;
  outlets({
    ...lists,
    [`${P}/sitemap/2023.12.xml`]: month(['politic/legea-bugetului-a-fost-adoptata', '2023-12-10T10:00:00+02:00'], ['social/vremea-de-maine-in-toata-tara', '2023-12-11T10:00:00+02:00']),
    [story]: '<html><head><meta property="og:title" content="Legea bugetului a fost adoptată"><meta property="og:image" content="https://stirileprotv.ro/img/p.jpg"></head><body><h1>Legea bugetului a fost adoptată</h1></body></html>',
  });
  const found = await search('buget în 2023', { sources: ['protv'] });
  assert.deepEqual(found.articles.map((a) => [a.title, a.stub ?? false]), [['Legea bugetului a fost adoptată', false]]);
  assert.deepEqual(found.withMore, ['protv']);
});

test('ProTV: before 2017 the subject is opened where that year is, not at its first page', async () => {
  const page = (n) => protvPage('colectiv', protvCard({ slug: `actualitate/incendiul-din-colectiv-partea-${n}`, title: `Incendiul din Colectiv, partea ${n}`, date: `${2027 - n}-06-01T10:00:00+03:00` }), 17);
  outlets({ ...lists, [`${P}/stiri-despre/colectiv/`]: page(1), [`${P}/stiri-despre/colectiv/?page=*`]: (u) => page(+u.split('=')[1]) });
  const found = await search('Colectiv 2015', { sources: ['protv'] });
  assert.deepEqual(found.articles.map((a) => a.title), ['Incendiul din Colectiv, partea 12']);
  assert.ok(asked.filter((u) => u.includes('/stiri-despre/colectiv/')).length <= 7);
  assert.ok(!asked.some((u) => u.includes('/sitemap/')));
});

test('ProTV: reporters are found whatever the order of their names', async () => {
  const card = protvCard({ slug: 'social/reportaj-din-apuseni', title: 'Reportaj din Apuseni, la prima zăpadă', date: '2026-12-05T13:46:00+02:00' });
  outlets({ ...lists, [`${P}/autor/sabrina-saghin/`]: protvAuthorPage('sabrina-saghin', 'Sabrina Saghin', card) });
  for (const q of ['Sabrina Saghin', 'saghin sabrina', 'Saghin']) {
    const found = await search(q, { mode: 'author', sources: ['protv'] });
    assert.deepEqual(found.articles.map((a) => [a.title, a.author]), [['Reportaj din Apuseni, la prima zăpadă', 'Sabrina Saghin']], q);
  }
});

test('ProTV: when its pages of the minute are spent, the search says so', async () => {
  outlets({ ...lists, [`${P}/sitemap/*`]: month() });
  const answers = [];
  for (const q of ['iohannis 2020', 'iohannis 2019', 'iohannis 2018', 'iohannis 2017']) answers.push(await search(q, { sources: ['protv'], maxWait: 1 }));
  assert.ok(asked.filter((u) => u.startsWith(P)).length <= 16);
  assert.deepEqual(answers.at(-1).paused, ['protv']);
  // When it is worth asking again, in seconds.
  assert.ok(answers.at(-1).retryIn > 30 && answers.at(-1).retryIn <= 63, `${answers.at(-1).retryIn}`);
  assert.equal(answers[0].retryIn, null);
});

test('Observator: an unknown subject leads to the front page and gives nothing', async () => {
  const front = observatorPage('x', observatorCard({ id: 675001, title: 'Proiectul care ar putea ajuta România', date: '01.01.2027 la 10:00', image: 'https://img.observatornews.ro/a.jpg' })).replace('/articole-despre/x/', '/');
  outlets({ 'https://observatornews.ro/articole-despre/*': front });
  const found = await search('xqzvblorptu', { sources: ['observator'] });
  assert.deepEqual([found.articles, found.failed, found.withMore], [[], [], []]);
});

test('Agerpres: its sections are read, the words kept, and the limit said', async () => {
  outlets({ 'https://agerpres.ro/politic/1': agerpresPage });
  const found = await search('Bolojan', { sources: ['agerpres'] });
  assert.equal(found.articles.length, 1);
  assert.match(found.notes.agerpres, /ultimele/);
  assert.deepEqual((await search('Iohannis', { sources: ['agerpres'] })).articles, []);
});

test('Kanal D: its own archive files are searched', async () => {
  const file = `<urlset>${[['serbanescu-despre-bugetul-de-stat-20000002', '2025-03-02T10:00+02:00'], ['casa-iubirii-seara-de-azi-20000001', '2025-03-01T10:00+02:00'], ['o-poveste-veche-de-la-tara-20000000', '2025-01-01T10:00+02:00']].map(([s, d]) => `<url><loc>https://www.kanald.ro/${s}</loc><lastmod>${d}</lastmod></url>`).join('')}</urlset>`;
  outlets({ 'https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_2025.xml.gz': () => gzipSync(file) });
  const found = await search('buget', { sources: ['kanald'] });
  assert.deepEqual(found.articles.map((a) => a.title), ['Serbanescu despre bugetul de stat']);
  assert.deepEqual(found.failed, []);
});

test("Kanal D: says when last year's file has not appeared yet", async () => {
  outlets({ 'https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_2025.xml.gz': () => gzipSync('<urlset><url><loc>https://www.kanald.ro/o-stire-oarecare-20000001</loc></url></urlset>') });
  assert.match((await search('buget', { sources: ['kanald'] })).notes.kanald, /2026 încă nu are fișierul complet/);
  assert.doesNotMatch((await search('buget 2025', { sources: ['kanald'] })).notes.kanald, /2026 încă/);
});

test('Digi24 and HotNews: a year keeps only what belongs to it', async () => {
  const digi = (id, title, date) => `<article><h2><a href="https://www.digi24.ro/stiri/economie/${id}">${title}</a></h2><time datetime="${date}">x</time></article>`;
  const posts = [{ link: 'https://hotnews.ro/bugetul-pe-2023-a-fost-adoptat-1234567', title: { rendered: 'Bugetul a fost adoptat de Parlament' }, date: '2023-01-05T10:00:00', date_gmt: '2023-01-05T08:00:00' }];
  outlets({
    'https://www.digi24.ro/cautare*': digi('bugetul-aep-creste-cu-aproape-4000001', 'Bugetul AEP crește în 2027', '2026-12-21T12:00:00+02:00') + digi('bugetul-pe-anul-acesta-adoptat-2000001', 'Bugetul, adoptat de Guvern', '2023-02-01T12:00:00+02:00'),
    'https://hotnews.ro/wp-json/*': JSON.stringify(posts),
  });
  const found = await search('buget 2023', { sources: ['digi24', 'hotnews'] });
  assert.deepEqual(found.articles.map((a) => a.title).sort(), ['Bugetul a fost adoptat de Parlament', 'Bugetul, adoptat de Guvern']);
  const url = new URL(asked.find((u) => u.includes('wp-json')));
  assert.equal(url.searchParams.get('search'), 'buget');
  assert.match(url.searchParams.get('after'), /^2022-11-01/);
  assert.match(url.searchParams.get('before'), /^2024-01-01/);
});

test('one slow outlet keeps what it found, and the others do not wait for it', async () => {
  outlets({ ...lists, [`${P}/stiri-despre/klaus-iohannis/`]: protvPage('klaus-iohannis', inviere), [`${P}/sitemap/*`]: () => new Promise((r) => setTimeout(() => r(404), 5000).unref()) });
  const started = Date.now();
  const found = await search('Iohannis', { sources: ['protv'], budget: 2500 });
  assert.ok(Date.now() - started < 3500);
  assert.equal(found.articles.length, 1);
});
