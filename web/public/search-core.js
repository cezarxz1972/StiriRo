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
const TIME_WORDS = ['in', 'din', 'anul', 'anului'];

/** "buget în 2023" → the word "buget" and the year 2023. A year typed alone stays a word. */
export function parseQuery(text, now = Date.now()) {
  const query = String(text ?? '').trim();
  const words = terms(query);
  const last = yearOf(now);
  const at = words.findIndex((w) => /^\d{4}$/.test(w) && +w >= FIRST_YEAR && +w <= last);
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
