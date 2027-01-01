// Text helpers ported from StiriCore/Text (RomanianText, HTMLText, URLCanonicalizer, AuthorNormalizer).
import { decodeHTML } from 'entities';

/** Lowercases, folds Romanian diacritics (incl. legacy cedilla forms) and turns punctuation into spaces. */
export function normalize(text) {
  return String(text ?? '')
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, ' ');
}

export const STOPWORDS = new Set([
  'acea', 'aceasta', 'aceea', 'acel', 'acela', 'acele', 'acelasi', 'acest', 'acesta', 'aceste',
  'acestea', 'acestei', 'acestui', 'acolo', 'acum', 'adica', 'afara', 'ale', 'alt', 'alta', 'alte', 'altfel',
  'altii', 'altul', 'am', 'anul', 'apoi', 'aproape', 'are', 'asa', 'asta', 'astazi', 'astfel', 'asupra', 'atat',
  'atata', 'atunci', 'aveau', 'avea', 'avem', 'aveti', 'azi', 'buna', 'bine', 'care', 'caror', 'carui', 'cat',
  'cate', 'cati', 'catre', 'ce', 'cea', 'cei', 'cel', 'cele', 'celor', 'cine', 'cum', 'cumva', 'da', 'daca',
  'dar', 'dat', 'data', 'de', 'deci', 'deja', 'deoarece', 'desi', 'despre', 'din', 'dintr', 'dintre', 'doar',
  'dupa', 'ea', 'ei', 'el', 'ele', 'era', 'este', 'esti', 'eu', 'fara', 'fata', 'fi', 'fie', 'fiecare', 'fiind',
  'foarte', 'fost', 'fosta', 'fusese', 'inainte', 'inca', 'incat', 'insa', 'intr', 'intre', 'isi', 'iar', 'ieri',
  'lor', 'lui', 'mai', 'mare', 'mari', 'mult', 'multe', 'multi', 'nici', 'niste', 'noi', 'nostru', 'noua', 'nu',
  'numai', 'oare', 'ori', 'orice', 'pana', 'pe', 'pentru', 'peste', 'poate', 'pot', 'prea', 'prin', 'printr',
  'putea', 'sale', 'sau', 'se', 'spre', 'sub', 'sunt', 'suntem', 'sunteti', 'tot', 'toata', 'toate', 'toti',
  'totusi', 'tu', 'un', 'una', 'unde', 'unei', 'unele', 'uneori', 'unii', 'unor', 'unui', 'unul', 'va', 'vor',
  'voi', 'zi', 'zile', 'ziua', 'the', 'and', 'for', 'cand', 'vreo', 'doi', 'trei', 'patru', 'cinci',
  'video', 'foto', 'live', 'update', 'breaking', 'stiri', 'stire', 'exclusiv', 'ultima', 'ora', 'ore',
  'spune', 'spus', 'anunta', 'anuntat', 'declarat', 'dezvaluit', 'afla', 'iata', 'facut', 'face',
  'sambata', 'duminica', 'luni', 'marti', 'miercuri', 'joi', 'vineri', 'decembrie', 'ianuarie', 'noaptea',
  'seara', 'dimineata',
]);

export function tokens(text) {
  return normalize(text)
    .split(' ')
    .filter((t) => t.length >= 3 && !STOPWORDS.has(t) && !/^\d+$/.test(t));
}

/** Prefix stemming: the first six letters identify a Romanian word well enough for clustering. */
export const stem = (t) => (t.length > 6 ? t.slice(0, 6) : t);

export const stems = (text) => new Set(tokens(text).map(stem));

export function collapseWhitespace(text) {
  return String(text ?? '').split(/\s+/).filter(Boolean).join(' ');
}

/** Strips tags, decodes entities and collapses whitespace. */
export function plainText(html) {
  let text = String(html ?? '');
  if (text.includes('<')) text = text.replace(/<[^>]*>/g, ' ');
  if (text.includes('&')) text = decodeHTML(text);
  return collapseWhitespace(text);
}

export function decodeEntities(text) {
  return decodeHTML(String(text ?? ''));
}

/** `https://host/path` without www, query, fragment or trailing slash. */
export function canonical(url) {
  try {
    const u = new URL(url);
    let host = u.hostname.toLowerCase();
    if (host.startsWith('www.')) host = host.slice(4);
    let path = u.pathname;
    while (path.length > 1 && path.endsWith('/')) path = path.slice(0, -1);
    return `https://${host}${path === '/' ? '' : path}`;
  } catch {
    return String(url);
  }
}

/** Last path component without extension, lowercased. */
export function slug(url) {
  try {
    const parts = new URL(url).pathname.split('/').filter(Boolean);
    const last = parts.at(-1) ?? '';
    return last.replace(/\.[a-z0-9]{1,5}$/i, '').toLowerCase();
  } catch {
    return '';
  }
}

export function resolveURL(raw, base) {
  try {
    return new URL(String(raw).replace(/&amp;/g, '&'), base).href;
  } catch {
    return null;
  }
}

// ---------- Authors ----------

const AUTHOR_PREFIXES = [
  'scris de', 'articol de', 'autor:', 'autori:', 'autorul:', 'autor', 'redactor:', 'redactor',
  'editor:', 'de către', 'de catre', 'by', 'de', 'text:', 'text de', 'foto:', 'sursa:',
];

export function normalizeAuthor(raw) {
  if (raw == null) return null;
  let name = plainText(raw);
  if (!name) return null;
  let changed = true;
  while (changed) {
    changed = false;
    const lower = name.toLowerCase();
    for (const prefix of AUTHOR_PREFIXES) {
      if (!lower.startsWith(prefix)) continue;
      const rest = name.slice(prefix.length);
      if (!(prefix.endsWith(':') || rest[0] === ' ' || rest[0] === ':')) continue;
      name = rest.replace(/^[\s:\-–—|,]+|[\s:\-–—|,]+$/g, '');
      changed = true;
      break;
    }
  }
  const cut = name.search(/[|•]/);
  if (cut >= 0) name = name.slice(0, cut);
  // Where a name would stand on pages without one (Digi24).
  if (/^data (public|actualiz)/i.test(name)) return null;
  const pub = name.toLowerCase().indexOf(' publicat');
  if (pub >= 0) name = name.slice(0, pub);
  name = collapseWhitespace(name.replace(/^[\s,.;:\-–—]+|[\s,.;:\-–—]+$/g, ''));
  if (name.length < 2 || name.length > 80) return null;
  const lower = name.toLowerCase();
  if (AUTHOR_PREFIXES.some((p) => p.replace(/:/g, '') === lower)) return null;
  if (lower.includes('http') || lower.includes('www.') || lower.includes('@')) return null;
  if (name.split(' ').length > 8) return null;
  if (/^[\d\p{P}\s]+$/u.test(name)) return null;
  return name;
}

const DESK_WORDS = ['redactia', 'redactie', 'agerpres', 'digi24', 'hotnews', 'observator', 'kanal d', 'stirile protv', 'protv', 'desk'];

export function isDesk(name) {
  const folded = normalize(name);
  return DESK_WORDS.some((w) => folded.includes(w));
}

/** Prefers a named journalist over a desk byline. */
export function bestAuthor(candidates) {
  const names = candidates.map(normalizeAuthor).filter(Boolean);
  return names.find((n) => !isDesk(n)) ?? names[0] ?? null;
}
