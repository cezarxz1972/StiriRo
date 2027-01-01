// Month and year files that outlets publish for programs (ported from SitemapParser, SitemapMatcher, KanalDDates).
// They hold addresses and dates; the address is the headline without diacritics.
import { hasAllWords } from '../public/search-core.js';
import { parseRomanianDate, PRECISION } from './dates.js';
import { makeArticle } from './parse.js';
import { sourceOf } from './sources.js';
import { decodeEntities, slug } from './text.js';

const dayFormat = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Bucharest' });
const dayOf = (ms) => dayFormat.format(ms);

/** [{ url, date, imageURL }]; Kanal D's entries lose the dates known to be later edits. */
export function sitemapEntries(xml, source = null) {
  const entries = [];
  for (const block of String(xml ?? '').split('<url>').slice(1)) {
    const url = block.match(/<loc>\s*([^<]+?)\s*<\/loc>/)?.[1];
    if (!url) continue;
    const stamp = block.match(/<(?:news:publication_date|lastmod)>\s*([^<]+?)\s*</)?.[1];
    const image = block.match(/<image:loc>\s*([^<]+?)\s*</)?.[1];
    entries.push({ url: decodeEntities(url), date: stamp ? parseRomanianDate(stamp)?.date ?? null : null, imageURL: image ? decodeEntities(image) : null });
  }
  return source === 'kanald' ? settled(entries) : entries;
}

/**
 * Kanal D lists a story under its last edit. Numbers at the end of addresses are given in order, so a story cannot be
 * newer than one with a higher number: where the days disagree, only its page knows the date. The file's first day
 * gathers edits of older stories, with nothing older to compare them with.
 */
function settled(entries) {
  const numbered = entries.map((entry) => ({ entry, id: +(entry.url.match(/-(\d{4,9})\/?$/)?.[1] ?? NaN) })).filter((x) => x.id && x.entry.date != null);
  if (!numbered.length) return entries;
  const opening = dayOf(numbered.reduce((min, x) => Math.min(min, x.entry.date), Infinity));
  const undated = new Set();
  let oldest = Infinity;
  for (const { entry } of numbered.sort((a, b) => b.id - a.id)) {
    oldest = Math.min(oldest, entry.date);
    if (dayOf(entry.date) !== dayOf(oldest) || dayOf(entry.date) === opening) undated.add(entry);
  }
  return entries.map((e) => (undated.has(e) ? { ...e, date: null } : e));
}

export function titleFromSlug(url) {
  const words = slug(url).replace(/-+\d{5,}$/, '').split(/[-_]+/).filter(Boolean).join(' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
}

const isStory = (url, source) => {
  const path = new URL(url).pathname;
  if (source !== 'protv') return /-\d{4,}\/?$/.test(path) && !/^\/emisiuni/.test(path);
  return path.endsWith('.html') && !/^\/(video|stiri-despre|autori?|cautare|tag|taguri|ultimele-stiri|img)\//.test(path)
    && (path.split('/').length > 2 || path.split('-').length >= 4);
};

/**
 * The entries whose address has every word, as articles. `stub`: the headline comes from the address.
 * @param months first and last month of the file ("2023-02"): a date outside them is a later edit.
 */
export function sitemapArticles(entries, source, words, { from, to }) {
  return entries.flatMap((entry) => {
    const title = titleFromSlug(entry.url);
    if (!hasAllWords(title, words) || sourceOf(entry.url) !== source || !isStory(entry.url, source)) return [];
    const month = entry.date == null ? null : dayOf(entry.date).slice(0, 7);
    const dated = month != null && month >= from && month <= to;
    return [{ ...makeArticle({ url: entry.url, title, summary: '', imageURL: entry.imageURL, source, publishedAt: dated ? entry.date : null }), stub: true, datePrecision: PRECISION.day }];
  });
}
