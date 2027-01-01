// What a search means and how its results are ordered. Used by the server (lib/) and by the phone (app.js),
// so both always agree.

/** Lowercase words without diacritics or punctuation, separated by one space. */
export const fold = (text) => String(text ?? '').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();

export const terms = (text) => fold(text).split(' ').filter(Boolean);

// "buget", "bugetul", "bugetului" are one word. Longest first.
const ENDINGS = ['urilor', 'urile', 'ului', 'ilor', 'elor', 'uri', 'ele', 'lui', 'ul', 'ii', 'ei', 'le', 'i', 'e', 'a'];
const TYPED_ENDINGS = ['urilor', 'urile', 'ului', 'ilor', 'elor', 'ul'];

function stemOf(term) {
  const ending = TYPED_ENDINGS.find((e) => term.endsWith(e) && term.length - e.length >= 5);
  return ending ? term.slice(0, -ending.length) : null;
}

/** `term` as typed starts the word, or both are forms of the same word. */
export function wordMatches(word, term) {
  if (word.startsWith(term)) return true;
  const stem = stemOf(term);
  return stem != null && word.startsWith(stem) && (word === stem || ENDINGS.includes(word.slice(stem.length)));
}

/** Every word of the search is in the text, whatever the order. */
export function hasAllWords(text, query) {
  const wanted = Array.isArray(query) ? query : terms(query);
  const words = terms(text);
  return wanted.length > 0 && wanted.every((t) => words.some((w) => wordMatches(w, t)));
}

const FIRST_YEAR = 2008;
export const ARCHIVE_MIN_YEAR = 2008;
export const ARCHIVE_MAX_YEAR = 2017;
const TIME_WORDS = ['in', 'din', 'anul', 'anului'];

function daysInMonth(year, month) {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

/** Normalize a year ('2009'), year-month ('2009-05'), or ISO date ('2009-05-15') to 'YYYY-MM-DD'. */
export function normalizeDateBound(value, edge = 'start') {
  if (value == null) return null;
  const s = String(value).trim();
  if (!s) return null;
  let m = s.match(/^(\d{4})$/);
  if (m) return edge === 'end' ? `${m[1]}-12-31` : `${m[1]}-01-01`;
  m = s.match(/^(\d{4})-(\d{2})$/);
  if (m) {
    const y = +m[1], mo = +m[2];
    if (mo < 1 || mo > 12) return null;
    const d = edge === 'end' ? String(daysInMonth(y, mo)).padStart(2, '0') : '01';
    return `${m[1]}-${m[2]}-${d}`;
  }
  m = s.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (m) {
    const y = +m[1], mo = +m[2], d = +m[3];
    if (mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo)) return null;
    return `${m[1]}-${m[2]}-${m[3]}`;
  }
  return null;
}

const DATE_RANGE_PATTERNS = [
  // Full ISO date range: 2008-05-01 - 2012-10-31 or 2008-05-01..2012-10-31
  /(?:^|\s)(?:(?:în|in|din|între|intre|perioada)\s+)?(\d{4}-\d{2}-\d{2})\s*(?:\.\.|[-–—]|și|si|până\s+în|pana\s+in)\s*(\d{4}-\d{2}-\d{2})(?=$|\s|[.,;!?])/i,
  // Year range with dash/ellipsis: 2008-2017, 2009..2012, 2008 - 2015, 2008–2017
  /(?:^|\s)(?:(?:în|in|din|între|intre|perioada)\s+)?(\d{4})\s*(?:\.\.|[-–—])\s*(\d{4})(?=$|\s|[.,;!?])/i,
  // Romanian natural phrasing: "între 2008 și 2012", "din 2008 până în 2012"
  /(?:^|\s)(?:între|intre)\s+(\d{4})\s+(?:și|si)\s+(\d{4})(?=$|\s|[.,;!?])/i,
  /(?:^|\s)(?:din\s+)?(\d{4})\s+(?:până|pana)\s+(?:în|in)\s+(\d{4})(?=$|\s|[.,;!?])/i,
];

/** Extract an explicit date/year range from query text or from/to options. */
export function parseDateRange(text, opts = {}) {
  const query = String(text ?? '').trim();
  const now = opts?.now ?? Date.now();
  const last = yearOf(now);

  let from = normalizeDateBound(opts?.from, 'start');
  let to = normalizeDateBound(opts?.to, 'end');
  let stripped = query;
  let inline = false;

  if (!from && !to && query) {
    for (const re of DATE_RANGE_PATTERNS) {
      const m = query.match(re);
      if (!m) continue;
      const a = normalizeDateBound(m[1], 'start');
      const b = normalizeDateBound(m[2], 'end');
      if (!a || !b) continue;
      const ya = +a.slice(0, 4), yb = +b.slice(0, 4);
      if (ya < FIRST_YEAR || yb < FIRST_YEAR || ya > last || yb > last) continue;
      from = a <= b ? a : normalizeDateBound(m[2], 'start');
      to = a <= b ? b : normalizeDateBound(m[1], 'end');
      stripped = `${query.slice(0, m.index)} ${query.slice(m.index + m[0].length)}`.replace(/\s+/g, ' ').trim();
      inline = true;
      break;
    }
  }

  if (from && to && from > to) [from, to] = [to, from];
  const yearFrom = from ? +from.slice(0, 4) : null;
  const yearTo = to ? +to.slice(0, 4) : null;
  return { from, to, yearFrom, yearTo, stripped, inline };
}

/** True when a year or date range targets the 2008–2017 historical archive window. */
export function isHistoricalRange(from, to, year = null) {
  if (year != null && year >= ARCHIVE_MIN_YEAR && year <= ARCHIVE_MAX_YEAR) return true;
  const yf = from ? +String(from).slice(0, 4) : null;
  const yt = to ? +String(to).slice(0, 4) : null;
  if (yf != null && yt != null) return yf <= ARCHIVE_MAX_YEAR && yt >= ARCHIVE_MIN_YEAR && yt <= ARCHIVE_MAX_YEAR;
  if (yt != null) return yt >= ARCHIVE_MIN_YEAR && yt <= ARCHIVE_MAX_YEAR;
  if (yf != null) return yf >= ARCHIVE_MIN_YEAR && yf <= ARCHIVE_MAX_YEAR;
  return false;
}

/** True if `year` appears in `text` as a standalone token outside quotes and not preceded by '/'. */
function hasStandaloneYear(text, year) {
  const outsideQuotes = String(text ?? '').replace(/"[^"]*"|„[^”"]*”/g, ' ');
  return new RegExp(`(?:^|[^\\w/])(?:(?:în|in|din|anul|anului)\\s+)?${year}(?=$|[^\\w/])`, 'i').test(outsideQuotes);
}

/** Remove a standalone year token (and optional Romanian preposition) outside quotes and not preceded by '/'. */
export function stripStandaloneYear(text, year) {
  if (!year) return String(text ?? '').trim();
  const re = new RegExp(`(^|[^\\w/])(?:(?:în|in|din|anul|anului)\\s+)?${year}(?=$|[^\\w/])`, 'gi');
  const parts = String(text ?? '').split(/("[^"]*"|„[^”"]*”)/g);
  const cleaned = parts.map((part, i) => (i % 2 === 1 ? part : part.replace(re, '$1'))).join('');
  return cleaned.replace(/\s+/g, ' ').trim();
}

/** "buget în 2023" → the word "buget" and the year 2023. Also supports explicit ranges (2008-2017, 2009..2012) and from/to opts. */
export function parseQuery(text, now = Date.now(), opts = null) {
  const query = String(text ?? '').trim();
  const hasExplicit = Boolean(opts && (opts.from || opts.to));
  const range = parseDateRange(query, { now, from: opts?.from, to: opts?.to });
  if (range.from || range.to) {
    const restWords = terms(range.stripped);
    if (restWords.length || hasExplicit) {
      const sameYear = range.yearFrom != null && range.yearFrom === range.yearTo ? range.yearFrom : null;
      return {
        text: query,
        words: restWords.length ? restWords : terms(query),
        year: sameYear,
        from: range.from,
        to: range.to,
        yearFrom: range.yearFrom,
        yearTo: range.yearTo,
      };
    }
  }
  const words = terms(query);
  const last = yearOf(now);
  const at = words.findIndex((w) => /^\d{4}$/.test(w) && +w >= FIRST_YEAR && +w <= last && hasStandaloneYear(query, w));
  if (at < 0 || words.length === 1) return { text: query, words, year: null };
  let from = at;
  while (from > 0 && TIME_WORDS.includes(words[from - 1])) from--;
  const rest = [...words.slice(0, from), ...words.slice(at + 1)];
  return rest.length ? { text: query, words: rest, year: +words[at] } : { text: query, words, year: null };
}

const yearFormat = new Intl.DateTimeFormat('en-US', { timeZone: 'Europe/Bucharest', year: 'numeric' });
/** The year in Romania. */
export const yearOf = (ms) => +yearFormat.format(ms);

/** Published in that year, or the headline names it. */
export const inYear = (a, year) => (a.publishedAt != null && yearOf(a.publishedAt) === year) || terms(a.title).includes(String(year));

/** Published within [from, to] (YYYY-MM-DD, Europe/Bucharest). */
export function inDateRange(a, from, to) {
  if (!from && !to) return true;
  if (a.publishedAt == null) return false;
  const day = dayFormat.format(a.publishedAt);
  if (from && day < from) return false;
  if (to && day > to) return false;
  return true;
}

/** Whole phrase in the headline, then all words there, then author or subject, then the summary, then the rest. */
export function relevance(a, query) {
  const wanted = typeof query === 'string' ? parseQuery(query).words : query;
  if (!wanted.length) return 0;
  const title = fold(a.title);
  if (` ${title}`.includes(` ${wanted.join(' ')}`)) return 5;
  if (hasAllWords(title, wanted)) return 4;
  if (hasAllWords(a.author, wanted) || hasAllWords(a.subject, wanted)) return 3;
  if (hasAllWords(`${title} ${a.summary}`, wanted)) return 2;
  return wanted.some((t) => hasAllWords(title, [t])) ? 1 : 0;
}

/** Newest first; what has no date comes last. */
const newest = (a, b) => (b.publishedAt ?? -Infinity) - (a.publishedAt ?? -Infinity) || 0;
const oldest = (a, b) => (a.publishedAt ?? Infinity) - (b.publishedAt ?? Infinity) || 0;

export function sortFound(list, query, sort = 'relevance') {
  if (sort === 'newest') return [...list].sort(newest);
  if (sort === 'oldest') return [...list].sort(oldest);
  const { words, year } = parseQuery(query);
  const rank = (a) => relevance(a, words) + (year && terms(a.title).includes(String(year)) ? 0.5 : 0);
  return list.map((a) => [rank(a), a]).sort(([x, a], [y, b]) => y - x || newest(a, b)).map(([, a]) => a);
}

/** How much a copy says: a real headline first, then the exactness of its date. */
const worth = (a) => (a.stub ? 0 : 10) + (a.publishedAt == null ? 0 : 1 + (a.datePrecision ?? 0));

function better(a, b) {
  const [main, other] = worth(b) > worth(a) ? [b, a] : [a, b];
  return {
    ...main,
    publishedAt: main.publishedAt ?? other.publishedAt,
    imageURL: main.imageURL ?? other.imageURL,
    author: main.author ?? other.author,
    summary: main.summary || other.summary,
    subject: main.subject ?? other.subject,
    video: main.video || other.video,
  };
}

const dayFormat = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Bucharest' });

/** Each story once: by address, and by headline within one outlet and day. */
export function mergeFound(list) {
  const byID = new Map();
  for (const a of list) byID.set(a.id, byID.has(a.id) ? better(byID.get(a.id), a) : a);
  const byHeadline = new Map();
  for (const a of byID.values()) {
    const key = a.publishedAt == null ? a.id : `${a.source} ${dayFormat.format(a.publishedAt)} ${fold(a.title)}`;
    byHeadline.set(key, byHeadline.has(key) ? better(byHeadline.get(key), a) : a);
  }
  return [...byHeadline.values()];
}
