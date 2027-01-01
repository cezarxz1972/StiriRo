// Result pages as the outlets serve them (markup copied on 1 January 2027).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { resultsOnPage, lastPageOf } from '../lib/cards.js';
import { sitemapEntries, titleFromSlug, sitemapArticles } from '../lib/sitemaps.js';
import { wordpressArticles } from '../lib/parse.js';
import { protvCard, protvPage, observatorCard, observatorPage, agerpresPage } from './pages.js';

const NOW = Date.parse('2027-01-01T20:00:00+02:00');

test('a ProTV headline has neither the photographer nor the date glued to it', () => {
  const html = protvPage('klaus-iohannis', protvCard({ slug: 'politic/iohannis-la-slujba-de-inviere', title: 'Klaus Iohannis, la slujba de Înviere', credit: 'Inquam Photos / Octav Ganea', date: '2026-04-05T13:46:00+03:00', video: true }));
  const [a] = resultsOnPage(html, 'protv', { now: NOW });
  assert.equal(a.title, 'Klaus Iohannis, la slujba de Înviere');
  assert.equal(a.publishedAt, Date.parse('2026-04-05T13:46:00+03:00'));
  assert.match(a.imageURL, /^https:\/\/stirileprotv\.ro\/img\//);
  assert.equal(a.video, true);
});

test('the "VEZI: Retrospectivă" banner is not a result', () => {
  const banner = '<div class="live-text"><a href="https://stirileprotv.ro/stiri/actualitate/retrospectiva-2026-cele-mai-importante-stiri.html">VEZI: Retrospectivă 2026. Cele mai importante știri ale anului, pe scurt</a></div>';
  const card = protvCard({ slug: 'politic/iohannis-la-slujba-de-inviere', title: 'Klaus Iohannis, la slujba de Înviere', date: '2026-04-05T13:46:00+03:00' });
  assert.equal(resultsOnPage(banner + protvPage('klaus-iohannis', card), 'protv', { now: NOW }).length, 1);
  assert.equal(resultsOnPage(banner + protvPage('klaus-iohannis', ''), 'protv', { now: NOW }).length, 0);
});

test("Observator: results with their pictures, without the latest stories at the bottom", () => {
  const html = observatorPage('klaus+iohannis',
    observatorCard({ id: 672021, title: 'Orban, dezamăgit de Nicuşor Dan mai mult decât de Iohannis', date: '11.11.2026 la 15:20', image: 'https://img.observatornews.ro/one.jpg' })
    + observatorCard({ id: 619932, title: 'Nicuşor Dan: Dacian Cioloş ar putea fi consilier', date: '19.05.2025 la 20:53', image: 'https://img.observatornews.ro/two.jpg' }));
  const found = resultsOnPage(html, 'observator', { now: NOW });
  assert.deepEqual(found.map((a) => a.imageURL), ['https://img.observatornews.ro/one.jpg', 'https://img.observatornews.ro/two.jpg']);
  assert.equal(found[0].publishedAt, Date.parse('2026-11-11T15:20:00+02:00'));
});

for (const [source, home] of [['observator', 'https://observatornews.ro/'], ['kanald', 'https://www.kanald.ro']]) {
  test(`${source}: the front page sent instead of an answer only counts where a headline has every word`, () => {
    const link = (slug, title) => (source === 'observator'
      ? `<div class="stire"><h3>${title}</h3><a class="full-link" href="https://observatornews.ro/politic/${slug}-675001.html">${title}</a></div>`
      : `<a href="https://www.kanald.ro/${slug}-20552452">${title}</a>`);
    const html = `<head><link rel="canonical" href="${home}"></head>` + link('klaus-iohannis-la-sibiu', 'Klaus Iohannis, văzut la Sibiu de Anul Nou') + link('klaus-si-prietenii-lui', 'Klaus și prietenii lui au petrecut la munte');
    assert.deepEqual(resultsOnPage(html, source, { words: ['iohannis', 'klaus'], now: NOW }).map((a) => a.title), ['Klaus Iohannis, văzut la Sibiu de Anul Nou']);
    assert.deepEqual(resultsOnPage(html, source, { words: ['xqzvblorptu'], now: NOW }), []);
  });
}

test('a card without a date stays without one', () => {
  const html = '<head><link rel="canonical" href="https://www.digi24.ro/cautare?q=x"></head><article><h3><a href="https://www.digi24.ro/stiri/actualitate/cum-previi-infectiile-urinare-4092685">Cum previi infecțiile urinare?</a></h3></article>';
  assert.equal(resultsOnPage(html, 'digi24', { now: NOW })[0].publishedAt, null);
});

test('Agerpres: only the stories of the section, not the column of the latest ones', () => {
  const found = resultsOnPage(agerpresPage, 'agerpres', { now: NOW });
  assert.deepEqual(found.map((a) => a.title), ['Bolojan: După 20 de ani de apartenență la Uniunea Europeană, suntem o țară mai puternică']);
  assert.equal(found[0].publishedAt, Date.parse('2026-12-31T12:58:00+02:00'));
  assert.match(found[0].imageURL, /20261231130243/);
});

test('how many pages a list has', () => {
  assert.equal(lastPageOf('<a href="https://stirileprotv.ro/stiri-despre/colectiv/?page=2">2</a><a href="https://stirileprotv.ro/stiri-despre/colectiv/?page=17">17</a><a href="/ultimele-stiri/?page=900">x</a>', 'stiri-despre/colectiv'), 17);
  assert.equal(lastPageOf('<p>fără pagini</p>', 'stiri-despre/colectiv'), 1);
});

// ---------- Month and year files ----------

const entry = (loc, lastmod) => `<url><loc>${loc}</loc><lastmod>${lastmod}</lastmod></url>`;

test('a headline made from an address', () => {
  assert.equal(titleFromSlug('https://stirileprotv.ro/stiri/politic/legea-bugetului-pe-2023.html'), 'Legea bugetului pe 2023');
  assert.equal(titleFromSlug('https://www.kanald.ro/marine-le-pen-obtine-o-mare-victorie-20373760'), 'Marine le pen obtine o mare victorie');
});

test('stories of a month file are matched by the words of their address', () => {
  const xml = entry('https://stirileprotv.ro/stiri/politic/legea-bugetului-a-fost-adoptata.html', '2023-02-10T10:00:00+02:00')
    + entry('https://stirileprotv.ro/stiri/politic/alegeri-in-moldova-de-maine.html', '2023-02-11T10:00:00+02:00')
    + entry('https://stirileprotv.ro/autor/buget-popescu/', '2023-02-11T10:00:00+02:00')
    + entry('https://protv.md/actualitate/bugetul-de-stat-al-moldovei--1.html', '2023-02-11T10:00:00+02:00');
  const found = sitemapArticles(sitemapEntries(xml), 'protv', ['buget'], { from: '2023-02', to: '2023-02' });
  assert.deepEqual(found.map((a) => [a.title, a.stub, a.datePrecision]), [['Legea bugetului a fost adoptata', true, 0]]);
});

test('a date outside the file\'s own month is a later edit, not a publication date', () => {
  const xml = entry('https://stirileprotv.ro/stiri/politic/legea-bugetului-a-fost-adoptata.html', '2025-06-10T10:00:00+03:00');
  assert.equal(sitemapArticles(sitemapEntries(xml), 'protv', ['buget'], { from: '2023-02', to: '2023-02' })[0].publishedAt, null);
});

test('Kanal D: an old story edited later carries no date', () => {
  const base = 'https://www.kanald.ro/bugetul-de-stat-pentru-toata-lumea';
  const xml = entry(`${base}-20000001`, '2023-03-01T10:00+02:00') + entry(`${base}-20000002`, '2023-09-09T10:00+03:00') + entry(`${base}-20000003`, '2023-03-05T10:00+02:00') + entry(`${base}-20000000`, '2023-01-01T10:00+02:00');
  const dates = Object.fromEntries(sitemapArticles(sitemapEntries(xml, 'kanald'), 'kanald', ['buget'], { from: '2023-01', to: '2023-12' }).map((a) => [a.url.slice(-1), a.publishedAt]));
  assert.equal(dates[1], Date.parse('2023-03-01T10:00:00+02:00'));
  assert.equal(dates[2], null, 'edited after a younger story had appeared');
  assert.equal(dates[3], Date.parse('2023-03-05T10:00:00+02:00'));
  assert.equal(dates[0], null, 'the first day of the file gathers edits of older stories');
});

test('HotNews posts moved in 2024 give Romanian time as GMT', () => {
  const post = (date, date_gmt) => [{ link: 'https://hotnews.ro/a-1234567', title: { rendered: 'Un titlu' }, date, date_gmt }];
  assert.equal(wordpressArticles(post('2016-11-26T02:41:00', '2016-11-26T02:41:00'), 'hotnews')[0].publishedAt, Date.parse('2016-11-26T02:41:00+02:00'));
  assert.equal(wordpressArticles(post('2024-09-16T14:24:41', '2024-09-16T11:24:41'), 'hotnews')[0].publishedAt, Date.parse('2024-09-16T14:24:41+03:00'));
});
