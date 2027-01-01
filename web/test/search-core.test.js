// The words of a search, its year, and the order of what it found (shared by the server and the phone).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseQuery, hasAllWords, sortFound, mergeFound, inYear } from '../public/search-core.js';

const day = (d) => Date.parse(`${d}T12:00:00Z`);
const story = (title, more = {}) => ({ id: title, source: 'protv', title, summary: '', author: null, publishedAt: day('2026-01-01'), ...more });

test('words ignore diacritics, capitals and order', () => {
  assert.ok(hasAllWords('Discursul lui Klaus Iohannis', 'IOHANNIS klaus'));
  assert.ok(hasAllWords('Nicuşor Dan, la Iași', 'nicușor iasi'));
  assert.ok(!hasAllWords('Andreea Esca și Adela Popescu', 'Andreea Ionescu'));
});

test('a word is found with any of its endings, and nothing merely similar', () => {
  for (const typed of ['buget', 'bugetul', 'bugetului']) {
    for (const title of ['Buget 2023', 'Bugetul României', 'Legea bugetului']) assert.ok(hasAllWords(title, typed), `${typed} in "${title}"`);
  }
  assert.ok(!hasAllWords('Andreea Marin', 'Andrei'));
  assert.ok(!hasAllWords('Construcții noi', 'consul'));
});

test('a year next to words is a time, alone it is a word', () => {
  assert.deepEqual(parseQuery('buget în 2023', day('2027-01-01')), { text: 'buget în 2023', words: ['buget'], year: 2023 });
  assert.deepEqual(parseQuery('Colectiv 2015', day('2027-01-01')).year, 2015);
  assert.deepEqual(parseQuery('2023', day('2027-01-01')), { text: '2023', words: ['2023'], year: null });
  assert.equal(parseQuery('apollo 1969', day('2027-01-01')).year, null);
  assert.equal(parseQuery('buget 2031', day('2027-01-01')).year, null);
});

test('a story is of the year by its date in Romania or by its headline', () => {
  assert.ok(inYear(story('Bugetul, adoptat', { publishedAt: day('2023-05-01') }), 2023));
  assert.ok(inYear(story('Buget 2023: câți bani', { publishedAt: day('2022-12-06') }), 2023));
  assert.ok(!inYear(story('Bugetul, adoptat', { publishedAt: day('2026-05-01') }), 2023));
  assert.ok(inYear(story('Revelion', { publishedAt: Date.parse('2022-12-31T22:30:00Z') }), 2023));
  assert.ok(!inYear(story('Fără dată', { publishedAt: null }), 2023));
});

test('order: phrase in the headline, all words, author or subject, the rest; newest first inside each', () => {
  const list = [
    story('Altceva', { publishedAt: day('2026-12-30') }),
    story('De la tribună', { author: 'Klaus Iohannis' }),
    story('Iohannis despre Klaus', { publishedAt: day('2026-05-01') }),
    story('Klaus Iohannis, vechi', { publishedAt: day('2015-01-01') }),
    story('Klaus Iohannis, nou', { publishedAt: day('2026-01-01') }),
    story('Klaus Iohannis, fără dată', { publishedAt: null }),
    story('Ce a spus președintele', { subject: 'klaus iohannis', publishedAt: day('2026-06-01') }),
  ];
  assert.deepEqual(sortFound(list, 'klaus iohannis').map((a) => a.title), [
    'Klaus Iohannis, nou', 'Klaus Iohannis, vechi', 'Klaus Iohannis, fără dată', 'Iohannis despre Klaus',
    'Ce a spus președintele', 'De la tribună', 'Altceva']);
});

test('with a year, the headlines that name it come before the others that fit as well', () => {
  const list = [story('Bugetul, la Parlament', { publishedAt: day('2023-12-30') }), story('Buget 2023: câți bani', { publishedAt: day('2022-12-06') })];
  assert.deepEqual(sortFound(list, 'buget în 2023').map((a) => a.title), ['Buget 2023: câți bani', 'Bugetul, la Parlament']);
});

test('sorting by date leaves stories without one at the end', () => {
  const list = [story('a', { publishedAt: null }), story('b', { publishedAt: 1 }), story('c', { publishedAt: 2 })];
  assert.deepEqual(sortFound(list, 'x', 'newest').map((a) => a.title), ['c', 'b', 'a']);
  assert.deepEqual(sortFound(list, 'x', 'oldest').map((a) => a.title), ['b', 'c', 'a']);
});

test('one story found twice is shown once, with the better headline and date', () => {
  const stub = { ...story('Bugetul a fost adoptat'), id: 'x', stub: true, imageURL: null, publishedAt: day('2026-02-02'), datePrecision: 0 };
  const real = { ...story('Bugetul a fost adoptat, în sfârșit'), id: 'x', imageURL: 'p.jpg', publishedAt: day('2026-02-01'), datePrecision: 2 };
  for (const order of [[stub, real], [real, stub]]) {
    const [only, ...others] = mergeFound(order);
    assert.equal(others.length, 0);
    assert.equal(only.title, real.title);
    assert.equal(only.publishedAt, real.publishedAt);
    assert.equal(only.imageURL, 'p.jpg');
    assert.ok(!only.stub);
  }
  // The same headline of one outlet on one day, at two addresses.
  assert.equal(mergeFound([{ ...real, id: 'y' }, real]).length, 1);
  assert.equal(mergeFound([{ ...real, id: 'y', source: 'digi24' }, real]).length, 2);
});
