// Archive search: the pages each outlet leaves open to programs (robots.txt read on 1 January 2027), ported from
// Sources/StiriCore/Archive (ArchivePlanner, ProTVArchiveService, ArchivePageSeeker).
//
// Closed to programs, so never asked for: ProTV /cautare/, Agerpres /search, Kanal D /cauta, Observator /cautare/.
// A 404 is an answer ("nothing here"). A 403 or 429 is a refusal: the outlet is left alone and the search says so.
import { gunzipSync } from 'node:zlib';
import { fold, hasAllWords, inYear, mergeFound, parseQuery, sortFound, terms, yearOf } from '../public/search-core.js';
import { isFrontPage, lastPageOf, resultsOnPage } from './cards.js';
import { PRECISION } from './dates.js';
import { extractArticle } from './extract.js';
import { fetchRaw, withTimeout } from './http.js';
import { OBSERVATOR_AUTHORS } from './observator-authors.js';
import { createPacer, Paused, protvPacer } from './pace.js';
import { wordpressArticles } from './parse.js';
import { sitemapArticles, sitemapEntries } from './sitemaps.js';
import { SOURCE_IDS } from './sources.js';

const MINUTE = 60_000, DAY = 24 * 60 * MINUTE;
/** ProTV refuses an address for 3.5 to 6 minutes after too many pages. */
const REST = 6 * MINUTE;

// ---------- Reading ----------

let pacer = protvPacer;
const pages = new Map(), files = new Map();

/** Forgets everything read (tests). */
export function resetArchive() {
  pages.clear();
  files.clear();
  pacer = createPacer({ breath: 0 });
}

function keep(map, key, value, limit) {
  map.delete(key);
  map.set(key, value);
  if (map.size > limit) map.delete(map.keys().next().value);
}

/** What one search reads of one outlet, and how the outlet answered. */
class Reader {
  constructor({ source, now, budget, maxWait, pause }) {
    Object.assign(this, { source, now, maxWait, pause, until: Date.now() + budget });
    this.found = [];
    this.more = false;
    this.note = null;
    this.trouble = { failed: 0, refused: 0, paused: 0 };
  }

  get timeLeft() { return Math.max(0, this.until - Date.now()); }
  add(articles) { this.found.push(...articles); }

  /** Text of a page; '' when the outlet has no such page; null when it gave no answer. */
  async get(url, { life = 5 * MINUTE, limit = 60 } = {}) {
    const known = pages.get(url);
    if (known && Date.now() - known.at < life) return known.text;
    const answer = await this.ask(url);
    if (answer == null) return null;
    const text = answer.toString('utf8');
    keep(pages, url, { text, at: Date.now() }, limit);
    return text;
  }

  async ask(url) {
    if (this.trouble.refused || !this.timeLeft) return null;
    const load = () => fetchRaw(url, { timeout: this.timeLeft });
    let answer;
    try {
      answer = this.source === 'protv' ? await pacer.run(load, { maxWait: Math.min(this.maxWait, this.timeLeft) }) : await load();
    } catch (error) {
      this.trouble[error instanceof Paused ? 'paused' : 'failed']++;
      return null;
    }
    if (answer.status === 404 || answer.status === 410) return Buffer.alloc(0);
    if (answer.ok) return answer.body;
    if (answer.status === 403 || answer.status === 429) {
      this.trouble.refused++;
      if (this.source === 'protv') pacer.rest(REST);
    } else this.trouble.failed++;
    return null;
  }

  /** Entries of a month or year file. One that is closed never changes. */
  async file(url, isClosed) {
    const known = files.get(url);
    if (known && (known.isClosed || Date.now() - known.at < 30 * MINUTE)) return known.entries;
    const body = await this.ask(url);
    if (body == null) return [];
    let xml;
    try { xml = (body[0] === 0x1f && body[1] === 0x8b ? gunzipSync(body) : body).toString('utf8'); } catch { this.trouble.failed++; return []; }
    const entries = sitemapEntries(xml, this.source);
    keep(files, url, { entries, at: Date.now(), isClosed: isClosed && entries.length > 0 }, 40);
    return entries;
  }

  /** Files in their order, a few at a time; each adds what it has as soon as it was read. */
  async readFiles(volumes, words, atOnce = 4) {
    const queue = [...volumes];
    await Promise.all(Array.from({ length: atOnce }, async () => {
      for (let v = queue.shift(); v; v = queue.shift()) this.add(sitemapArticles(await this.file(v.url, v.isClosed), this.source, words, v));
    }));
  }

  state() {
    if (this.trouble.refused) return 'refused';
    if (this.trouble.paused) return 'paused';
    return this.trouble.failed && !this.found.length ? 'failed' : 'ok';
  }
}

// ---------- Months ----------

const pad = (n) => String(n).padStart(2, '0');
const monthFormat = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Bucharest', year: 'numeric', month: '2-digit' });
const MONTH_NAMES = ['ian.', 'feb.', 'mar.', 'apr.', 'mai', 'iun.', 'iul.', 'aug.', 'sept.', 'oct.', 'nov.', 'dec.'];
const nameOf = (month) => `${MONTH_NAMES[+month.slice(5) - 1]} ${month.slice(0, 4)}`;

/** "2026-12", newest first. A year begins two months early: its budget and plans are news by then. */
function monthsBack(now, first, year) {
  const today = monthFormat.format(now).slice(0, 7);
  const top = year && `${year}-12` < today ? `${year}-12` : today;
  const bottom = year ? `${year - 1}-11` : first;
  const result = [];
  for (let [y, m] = top.split('-').map(Number); `${y}-${pad(m)}` >= (bottom > first ? bottom : first);) {
    result.push(`${y}-${pad(m)}`);
    if (--m === 0) { y--; m = 12; }
  }
  return { months: result, today };
}

const volume = (month, today, url) => ({ url, from: month, to: month, isClosed: month < today });

// ---------- Știrile ProTV ----------

const PROTV = 'https://stirileprotv.ro';
const slugsIn = (xml, folder) => [...String(xml).matchAll(new RegExp(`<loc>\\s*https://stirileprotv\\.ro/${folder}/([a-z0-9-]+)/?\\s*</loc>`, 'g'))].map((m) => m[1]);

/** Subjects on the site's own list with every word, the exact ones first; `partial`: made of some of the words only. */
function chooseSubjects(known, words) {
  const typed = words.join('-');
  const exact = [], alike = [], partial = [];
  for (const slug of known) {
    const parts = slug.split('-');
    if (words.every((w) => parts.includes(w))) exact.push(slug);
    else if (hasAllWords(parts.join(' '), words)) alike.push(slug);
    else if (parts.every((p) => p.length >= 3 && words.includes(p))) partial.push(slug);
  }
  exact.sort((a, b) => (b === typed) - (a === typed));
  return { whole: [...exact, ...alike].slice(0, 2), partial: partial.slice(0, 2) };
}

const pageURL = (base, page, parameter = 'page') => base + (page > 1 ? `?${parameter}=${page}` : '');

async function listPage(reader, base, page, words) {
  const html = await reader.get(pageURL(base, page));
  if (!html) return null;
  const articles = resultsOnPage(html, reader.source, { words, now: reader.now });
  const dates = articles.map((a) => a.publishedAt).filter(Boolean);
  return { html, articles, last: Math.max(page, lastPageOf(html, new URL(base).pathname.slice(1, -1))), oldest: dates.length ? Math.min(...dates.slice(-3)) : null };
}

/** The first page of a newest-first list with something from before the end of `year`, in a few guesses. */
async function pageOfYear(reader, base, year, words, glimpse) {
  const end = Date.parse(`${year + 1}-01-01T00:00:00+02:00`);
  const first = await listPage(reader, base, 1, words);
  if (!first) return null;
  glimpse(first);
  if (first.oldest == null || first.oldest < end || first.last === 1) return { page: 1, last: first.last };
  let low = { page: 1, at: first.oldest }, high = { page: first.last, at: Date.parse('2008-07-28T00:00:00+03:00') };
  for (let tries = 0; tries < 4 && high.page - low.page > 1; tries++) {
    const share = (low.at - end) / Math.max(1, low.at - high.at);
    const page = Math.min(high.page - 1, Math.max(low.page + 1, Math.round(low.page + (high.page - low.page) * share)));
    const seen = await listPage(reader, base, page, words);
    if (!seen) break;
    glimpse(seen);
    if (seen.oldest != null && seen.oldest >= end) low = { page, at: seen.oldest };
    else high = { page, at: seen.oldest ?? high.at };
  }
  return { page: high.page - low.page > 1 ? low.page + 1 : high.page, last: first.last };
}

/** One page of a list, or of the part of it that is about `year`. */
async function readList(reader, base, page, year, { words = [], change = (a) => a } = {}) {
  const add = (seen) => reader.add(seen.articles.map(change));
  let at = page, last = null;
  if (year) {
    const start = await pageOfYear(reader, base, year, words, page === 1 ? add : () => {});
    if (!start) return null;
    at = start.page + page - 1;
    if (at > start.last) return null;
  }
  const seen = await listPage(reader, base, at, words);
  if (!seen) return null;
  add(seen);
  last = seen.last;
  if (at < last && (!year || seen.oldest == null || yearOf(seen.oldest) >= year)) reader.more = true;
  return seen;
}

const FIRST_FILE = '2017-01';

async function protvAuthors(reader, { words, year }, page) {
  const list = await reader.get(`${PROTV}/sitemap-authors.xml`, { life: DAY });
  const slugs = slugsIn(list ?? '', 'autor').filter((s) => words.every((w) => s.split('-').includes(w))).slice(0, 3);
  await Promise.all(slugs.map(async (slug) => {
    const name = slug.replace(/-\d.*$/, '').split('-').map((w) => w[0].toUpperCase() + w.slice(1)).join(' ');
    const base = `${PROTV}/autor/${slug}/`;
    await readList(reader, base, page, year, { change: (a) => ({ ...a, author: name }) });
  }));
  return slugs;
}

async function protv(reader, query, page, mode) {
  const { words, year } = query;
  if (mode === 'author') {
    const slugs = await protvAuthors(reader, query, page);
    reader.note = slugs.length ? 'reporterii au pagini din noiembrie 2020; înainte știrile erau semnate „Redacția”' : null;
    return;
  }
  const { months, today } = monthsBack(reader.now, FIRST_FILE, year);
  const perPage = year ? 4 : 2;
  const batch = months.slice((page - 1) * perPage, page * perPage);

  const subjects = (async () => {
    const list = await reader.get(`${PROTV}/sitemap-tags.xml`, { life: DAY });
    if (!list) return;
    const { whole, partial } = chooseSubjects(slugsIn(list, 'stiri-despre'), words);
    await Promise.all((whole.length ? whole : partial).map((slug, index) => readList(reader, `${PROTV}/stiri-despre/${slug}/`, page,
      // Looking for a year costs a few pages: only the main subject gets them where the month files have the rest.
      year && (index === 0 || !batch.length) ? year : null,
      { words, change: (a) => ({ ...a, subject: slug.replaceAll('-', ' ') }) })));
    if (!whole.length) reader.found = reader.found.filter((a) => hasAllWords(`${a.title} ${a.summary}`, words));
  })();
  // A full name may be a reporter's, whom headlines never mention.
  const reporters = words.length > 1 && !year ? subjects.then(() => protvAuthors(reader, query, page)) : null;
  await subjects;
  await Promise.all([reporters, reader.readFiles(batch.map((m) => volume(m, today, `${PROTV}/sitemap/${m.replace('-', '.')}.xml`)), words, 2)]);
  if (page * perPage < months.length) reader.more = true;
  const read = months.slice(0, page * perPage);
  reader.note = year && year < 2017 ? 'pentru 2008–2016 caut deocamdată numai în paginile de subiect'
    : read.length ? `paginile de subiect și titlurile din ${nameOf(read.at(-1))} – ${nameOf(read[0])}` : null;
}

// ---------- The others ----------

async function digi24(reader, query, page, mode) {
  if (mode === 'author') {
    const names = [query.words, [...query.words.slice(1), query.words[0]]];
    for (const name of query.words.length > 1 ? names : []) {
      const html = await reader.get(pageURL(`https://www.digi24.ro/autor/${name.join('-')}`, page, 'p'));
      const heading = html && [...html.matchAll(/<h1\b[^>]*>([\s\S]*?)<\/h1>/g)].map((m) => m[1].replace(/<[^>]+>/g, ' ').trim()).find((h) => hasAllWords(h, query.words));
      if (!heading) continue;
      const articles = resultsOnPage(html, 'digi24', { now: reader.now });
      reader.add(articles.map((a) => ({ ...a, author: heading })));
      reader.more = articles.length >= 8;
      return;
    }
    return;
  }
  const url = `https://www.digi24.ro/cautare?q=${encodeURIComponent(query.text)}${page > 1 ? `&p=${page}` : ''}`;
  const answers = (async () => {
    const html = await reader.get(url);
    if (!html) return;
    const articles = resultsOnPage(html, 'digi24', { words: query.words, now: reader.now });
    reader.add(articles);
    if (!query.year && articles.length >= 8) reader.more = true;
  })();
  if (query.year && query.year >= 2012) {
    // Its search lists the newest first and hundreds of pages; a year is read from its month files.
    const { months, today } = monthsBack(reader.now, '2012-09', query.year);
    await reader.readFiles(months.slice((page - 1) * 4, page * 4).map((m) => volume(m, today, `https://www.digi24.ro/sitemaps/sitemap-articles-${m}.xml`)), query.words);
    if (page * 4 < months.length) reader.more = true;
  }
  await answers;
}

const HOTNEWS = 'https://hotnews.ro/wp-json/wp/v2/posts';
const HOTNEWS_FIELDS = '_fields=date,date_gmt,modified_gmt,link,title,excerpt,jetpack_featured_media_url,parsely';

async function hotnews(reader, query, page, mode) {
  const posts = async (parameters) => {
    const text = await reader.get(`${HOTNEWS}?${parameters}`);
    try { return text ? JSON.parse(text) : []; } catch { return []; }
  };
  const { year } = query;
  const window = year ? `&after=${year - 1}-11-01T00:00:00&before=${year + 1}-01-01T00:00:00` : '';
  let filter = `search=${encodeURIComponent(year ? query.words.join(' ') : query.text)}&orderby=relevance`;
  if (mode === 'author') {
    // The author's number is on any of their stories.
    const some = await posts(`search=${encodeURIComponent(query.words.join(' '))}&per_page=30&_fields=autori,parsely`);
    const own = some.find((p) => p.autori?.length === 1 && hasAllWords([p.parsely?.meta?.author].flat().map((x) => x?.name ?? x).join(' '), query.words));
    if (!own) return;
    filter = `autori=${own.autori[0]}`;
  }
  const size = 50;
  const found = await posts(`${filter}&page=${page}&per_page=${size}${window}&${HOTNEWS_FIELDS}`);
  reader.add(wordpressArticles(found, 'hotnews', reader.now).map((a) => ({ ...a, datePrecision: PRECISION.second })));
  reader.more = found.length >= size;
}

async function observator(reader, query, page, mode) {
  if (mode === 'author') {
    const slugs = OBSERVATOR_AUTHORS.filter((s) => query.words.every((w) => s.split('-').includes(w))).slice(0, 2);
    await Promise.all(slugs.map(async (slug) => {
      const html = await reader.get(pageURL(`https://observatornews.ro/autori/${slug}.html`, page, 'p'));
      if (!html || isFrontPage(html, 'observator')) return;
      const name = slug.replace(/-id\d+$/, '').split('-').map((w) => w[0].toUpperCase() + w.slice(1)).join(' ');
      const articles = resultsOnPage(html, 'observator', { now: reader.now });
      reader.add(articles.map((a) => ({ ...a, author: name })));
      if (articles.length >= 40) reader.more = true;
    }));
    return;
  }
  // "buget+2023" may be a subject of its own, otherwise "buget" is.
  for (const words of query.year ? [terms(query.text), query.words] : [query.words]) {
    const html = await reader.get(pageURL(`https://observatornews.ro/articole-despre/${words.join('+')}/`, page, 'p'));
    if (!html) continue;
    const isFront = isFrontPage(html, 'observator');
    const articles = resultsOnPage(html, 'observator', { words: query.words, now: reader.now });
    reader.add(isFront ? articles : articles.map((a) => ({ ...a, subject: words.join(' ') })));
    if (isFront) continue;
    reader.more = articles.length >= 40;
    return;
  }
}

const KANALD_FILES = 'https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_';
const KANALD_SECTIONS = ['actualitate', 'stiri', 'social', 'politica', 'economie', 'international', 'vremea-meteo', 'inedit',
  'sanatate-frumusete', 'monden', 'vedete', 'divertisment', 'sport', 'interviuri'];

async function kanald(reader, query, page, mode) {
  if (mode === 'author') {
    // Its robots.txt asks for ten seconds between pages, so a search reads one.
    if (query.words.length < 2) return;
    const html = await reader.get(pageURL(`https://www.kanald.ro/autor/${query.words.join('-')}/`, page));
    const heading = html && html.match(/<h1\b[^>]*>([\s\S]*?)<\/h1>/)?.[1].replace(/<[^>]+>/g, ' ').trim();
    if (!heading || !hasAllWords(heading, query.words)) return;
    const articles = resultsOnPage(html, 'kanald', { now: reader.now });
    reader.add(articles.map((a) => ({ ...a, author: heading })));
    reader.more = articles.length >= 9;
    return;
  }
  const thisYear = yearOf(reader.now);
  const file = (year) => ({ url: `${KANALD_FILES}${year}.xml.gz`, from: `${year}-01`, to: `${year}-12`, isClosed: true });
  // The sections hold the current year, and the last one too until its own file appears in January.
  const sections = KANALD_SECTIONS.map((s) => ({ url: `${KANALD_FILES}${s}.xml.gz`, from: `${thisYear - 1}-01`, to: `${thisYear}-12`, isClosed: false }));
  const years = Array.from({ length: thisYear - 2017 }, (_, i) => thisYear - 1 - i).filter((y) => !query.year || y === query.year || y === query.year - 1);
  const batch = years.slice((page - 1) * 2, page * 2);
  const wantsSections = page === 1 && (!query.year || query.year >= thisYear - 1);
  await reader.readFiles([...(wantsSections ? sections : []), ...batch.map(file)], query.words);
  reader.more = page * 2 < years.length;
  const oldest = years.slice(0, page * 2).at(-1);
  const last = files.get(file(thisYear - 1).url);
  const lacksLast = (query.year ?? thisYear) >= thisYear - 1 && last && !last.entries.length ? `; ${thisYear - 1} încă nu are fișierul complet` : '';
  reader.note = oldest ? `titlurile din ${oldest}–${query.year ?? thisYear}${lacksLast}` : query.year && query.year < 2017 ? 'arhiva ei începe în 2017' : null;
}

const AGERPRES_SECTIONS = ['politic', 'social', 'economic'];

async function agerpres(reader, query, page, mode) {
  if (mode === 'author') { reader.note = 'nu are pagini de autor'; return; }
  if (query.year && query.year < yearOf(reader.now) - 1) { reader.note = 'nu poate fi căutată pe ani: căutarea ei este închisă programelor'; return; }
  // One page after another, a second apart, as its robots.txt asks.
  let isFirst = true;
  for (const number of [page * 2 - 1, page * 2]) {
    for (const section of AGERPRES_SECTIONS) {
      if (!isFirst) await new Promise((resolve) => setTimeout(resolve, reader.pause));
      isFirst = false;
      const html = await reader.get(`https://agerpres.ro/${section}/${number}`);
      if (html) reader.add(resultsOnPage(html, 'agerpres', { words: query.words, now: reader.now }).filter((a) => hasAllWords(`${a.title} ${a.summary}`, query.words)));
    }
  }
  reader.more = true;
  reader.note = `doar ultimele ${page * 2} pagini din Politic, Social și Economic (căutarea ei este închisă programelor)`;
}

const OUTLETS = { digi24, protv, observator, agerpres, kanald, hotnews };

// ---------- The search ----------

const wantsPage = (a) => a.stub && (a.source === 'protv' || a.source === 'digi24');

/** The first results known only by their address get the headline, picture and date of their own page. */
async function complete(reader, query) {
  const first = sortFound(mergeFound(reader.found), query.text).slice(0, 12).filter(wantsPage).slice(0, 4);
  await Promise.all(first.map(async (a) => {
    // Pages are left for the next search.
    if (reader.timeLeft < 1500 || (a.source === 'protv' && pacer.left() < 5)) return;
    const html = await reader.get(a.url);
    if (!html) return;
    const page = extractArticle(html, a.url);
    if (!page.title) return;
    reader.add([{ ...a, stub: false, title: page.title, imageURL: page.leadImage ?? a.imageURL, author: page.author ?? a.author,
      video: a.video || Boolean(page.video), publishedAt: page.publishedAt ?? a.publishedAt, datePrecision: page.publishedAt ? PRECISION.second : a.datePrecision }]);
  }));
}

/**
 * Searches the outlets' archives. Each outlet has `budget` ms; what it found until then is kept.
 * @returns `failed` gave no answer, `refused` turned the program away, `paused` are resting so as not to be refused,
 *   ask again in `retryIn` seconds, `withMore` have older pages to read, `notes` say what part of an archive was searched.
 */
export async function searchArchives(text, { page = 1, mode = 'all', sources = SOURCE_IDS, budget = 9000, now = Date.now(), maxWait = 3000, pause = 1000 } = {}) {
  const query = parseQuery(text, now);
  const answer = { query: text, page, failed: [], refused: [], paused: [], withMore: [], notes: {}, retryIn: null, articles: [] };
  if (!fold(text)) return answer;
  const readers = await Promise.all(sources.map(async (source) => {
    const reader = new Reader({ source, now, budget, maxWait, pause });
    const work = OUTLETS[source](reader, query, page, mode).then(() => complete(reader, query)).catch((error) => {
      console.error(`search ${source}:`, error);
      reader.trouble.failed++;
    });
    if (await withTimeout(work.then(() => true), budget) == null && !reader.found.length) reader.trouble.failed++;
    return { source, state: reader.state(), more: reader.more, note: reader.note, found: [...reader.found] };
  }));
  for (const { source, state, more, note } of readers) {
    if (state !== 'ok') answer[state].push(source);
    if (state === 'paused') answer.retryIn = Math.ceil(pacer.wait() / 1000);
    if (more) answer.withMore.push(source);
    if (note) answer.notes[source] = note;
  }
  const found = mergeFound(readers.flatMap((r) => r.found));
  answer.articles = sortFound(query.year ? found.filter((a) => inYear(a, query.year) || (a.stub && a.publishedAt == null)) : found, text);
  return answer;
}
