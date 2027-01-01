// Pure-JS text utilities for Romanian diacritic folding, HTML stripping,
// entity decoding, date normalization, and JSON-LD / meta article extraction.
// Zero native or external dependencies (Node 20+ ESM).

const NAMED_ENTITIES = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
  nbsp: ' ',
  ndash: '-',
  mdash: '-',
  hellip: '...',
  laquo: '"',
  raquo: '"',
  bdquo: '"',
  ldquo: '"',
  rdquo: '"',
  lsquo: "'",
  rsquo: "'",
  sbquo: "'",
  copy: '(c)',
  reg: '(R)',
  trade: '(TM)',
  euro: 'EUR',
  bull: '-',
  middot: ' ',
  shy: '',
  // Common Latin/Romanian named entities
  acirc: 'â',
  Acirc: 'Â',
  icirc: 'î',
  Icirc: 'Î',
  abreve: 'ă',
  Abreve: 'Ă',
  scedil: 'ş',
  Scedil: 'Ş',
  tcedil: 'ţ',
  Tcedil: 'Ţ',
  scomma: 'ș',
  Scomma: 'Ș',
  tcomma: 'ț',
  Tcomma: 'Ț',
};

const RO_FOLD_MAP = {
  'ă': 'a', 'Ă': 'a',
  'â': 'a', 'Â': 'a',
  'î': 'i', 'Î': 'i',
  'ș': 's', 'Ș': 's',
  'ş': 's', 'Ş': 's',
  'ț': 't', 'Ț': 't',
  'ţ': 't', 'Ţ': 't',
};

/**
 * Fold Romanian diacritics (ăâîșțşţ -> aaistst), strip remaining combining marks,
 * lowercase, and collapse whitespace.
 */
export function foldRo(str) {
  if (!str) return '';
  let out = String(str).replace(/[ăĂâÂîÎșȘşŞțȚţŢ]/g, (ch) => RO_FOLD_MAP[ch] || ch);
  out = out.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
  return out.toLowerCase().replace(/\s+/g, ' ').trim();
}

/** Decode HTML named and numeric entities safely. */
export function decodeEntities(str) {
  if (!str) return '';
  return String(str).replace(/&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);/g, (m, code) => {
    if (code[0] === '#') {
      const num = code[1] === 'x' || code[1] === 'X'
        ? parseInt(code.slice(2), 16)
        : parseInt(code.slice(1), 10);
      if (!Number.isFinite(num) || num <= 0 || num > 0x10ffff) return '';
      try {
        return String.fromCodePoint(num);
      } catch {
        return '';
      }
    }
    return Object.prototype.hasOwnProperty.call(NAMED_ENTITIES, code) ? NAMED_ENTITIES[code] : m;
  });
}

/** Strip HTML tags, scripts, styles, comments, and decode entities into clean text. */
export function stripHtml(html) {
  if (!html) return '';
  let s = String(html);
  s = s.replace(/<!--[\s\S]*?-->/g, ' ');
  s = s.replace(/<(script|style|noscript|svg|template|iframe|object|embed)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ');
  s = s.replace(/<\/?(p|div|br|li|ul|ol|h[1-6]|tr|td|th|blockquote|section|article|header|footer|hr)\b[^>]*>/gi, ' ');
  s = s.replace(/<[^>]+>/g, ' ');
  s = decodeEntities(s);
  return s.replace(/\s+/g, ' ').trim();
}

/** Create a clean plain-text snippet of at most maxLen characters. */
export function makeSnippet(text, maxLen = 280) {
  const clean = String(text || '').replace(/\s+/g, ' ').trim();
  if (clean.length <= maxLen) return clean;
  const cut = clean.slice(0, maxLen);
  const lastSpace = cut.lastIndexOf(' ');
  return (lastSpace > maxLen * 0.6 ? cut.slice(0, lastSpace) : cut).trim() + '…';
}

/** Truncate folded body to keep Turso storage lean while preserving full-text recall. */
export function truncateBody(text, maxLen = 24000) {
  if (!text) return '';
  const s = String(text);
  return s.length <= maxLen ? s : s.slice(0, maxLen);
}

/**
 * Normalize a variety of date strings (ISO 8601, RFC 2822, YYYYMMDDHHMMSS, DD.MM.YYYY)
 * into canonical UTC ISO-8601 `YYYY-MM-DDTHH:MM:SSZ` plus integer `year`.
 */
export function normalizeIsoDate(raw) {
  if (!raw) return null;
  const s = String(raw).trim();
  if (!s) return null;

  // Wayback / Common Crawl 14-digit timestamp: YYYYMMDDHHMMSS
  const ccMatch = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$/.exec(s);
  if (ccMatch) {
    const [, y, mo, d, h, mi, se] = ccMatch;
    const dt = new Date(`${y}-${mo}-${d}T${h}:${mi}:${se}Z`);
    if (!Number.isNaN(dt.getTime())) {
      return { iso: dt.toISOString().replace(/\.\d{3}Z$/, 'Z'), year: dt.getUTCFullYear() };
    }
  }

  // Romanian DD.MM.YYYY or DD-MM-YYYY
  const roMatch = /^(\d{1,2})[./-](\d{1,2})[./-](\d{4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$/.exec(s);
  if (roMatch) {
    const [, d, mo, y, h = '12', mi = '00', se = '00'] = roMatch;
    const dt = new Date(
      `${y}-${mo.padStart(2, '0')}-${d.padStart(2, '0')}T${h.padStart(2, '0')}:${mi}:${se}Z`
    );
    if (!Number.isNaN(dt.getTime())) {
      return { iso: dt.toISOString().replace(/\.\d{3}Z$/, 'Z'), year: dt.getUTCFullYear() };
    }
  }

  // WordPress `YYYY-MM-DD HH:MM:SS` or `YYYY-MM-DDTHH:MM:SS` (without tz)
  let candidate = s;
  if (/^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(:\d{2})?$/.test(candidate)) {
    candidate = candidate.replace(/\s+/, 'T') + 'Z';
  } else if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$/.test(candidate)) {
    candidate += 'Z';
  } else if (/^\d{4}-\d{2}-\d{2}$/.test(candidate)) {
    candidate += 'T12:00:00Z';
  }

  const dt = new Date(candidate);
  if (!Number.isNaN(dt.getTime())) {
    const year = dt.getUTCFullYear();
    if (year >= 1995 && year <= 2035) {
      return { iso: dt.toISOString().replace(/\.\d{3}Z$/, 'Z'), year };
    }
  }
  return null;
}

/** Attempt to extract a publication date from a URL path. */
export function extractDateFromUrl(url) {
  if (!url) return null;
  const s = String(url);
  // /YYYY/MM/DD/
  let m = /\/(20(?:0[89]|1[0-7]))\/(0[1-9]|1[0-2])\/(0[1-9]|[12]\d|3[01])(?:\/|$|[?#_-])/.exec(s);
  if (m) return normalizeIsoDate(`${m[1]}-${m[2]}-${m[3]}T12:00:00Z`);
  // -YYYY-MM-DD or _YYYY-MM-DD
  m = /[_/-](20(?:0[89]|1[0-7]))-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])(?:\/|$|[?#.])/.exec(s);
  if (m) return normalizeIsoDate(`${m[1]}-${m[2]}-${m[3]}T12:00:00Z`);
  // /YYYY/MM/
  m = /\/(20(?:0[89]|1[0-7]))\/(0[1-9]|1[0-2])\//.exec(s);
  if (m) return normalizeIsoDate(`${m[1]}-${m[2]}-15T12:00:00Z`);
  return null;
}

/** Flatten JSON-LD objects (including @graph and nested arrays). */
function collectJsonLdNodes(parsed, out = []) {
  if (!parsed || typeof parsed !== 'object') return out;
  if (Array.isArray(parsed)) {
    for (const item of parsed) collectJsonLdNodes(item, out);
    return out;
  }
  out.push(parsed);
  if (Array.isArray(parsed['@graph'])) {
    for (const item of parsed['@graph']) collectJsonLdNodes(item, out);
  }
  return out;
}

function extractAuthorName(author) {
  if (!author) return '';
  if (typeof author === 'string') return decodeEntities(author).trim();
  if (Array.isArray(author)) {
    return author.map(extractAuthorName).filter(Boolean).join(', ');
  }
  if (typeof author === 'object') {
    if (typeof author.name === 'string') return decodeEntities(author.name).trim();
    if (Array.isArray(author.name)) return author.name.map(String).join(', ').trim();
  }
  return '';
}

function getMetaContent(html, attrName, attrValues) {
  const valueSet = new Set(attrValues.map((v) => v.toLowerCase()));
  const metaRe = /<meta\b[^>]*>/gi;
  let m;
  while ((m = metaRe.exec(html)) !== null) {
    const tag = m[0];
    const keyMatch = new RegExp(`\\b${attrName}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i').exec(tag);
    if (!keyMatch) continue;
    const key = (keyMatch[1] || keyMatch[2] || keyMatch[3] || '').toLowerCase().trim();
    if (!valueSet.has(key)) continue;
    const contentMatch = /\bcontent\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(tag);
    if (contentMatch) {
      const val = decodeEntities(contentMatch[1] ?? contentMatch[2] ?? contentMatch[3] ?? '').trim();
      if (val) return val;
    }
  }
  return '';
}

function extractParagraphText(html) {
  // Prefer <article>...</article> if present and non-trivial
  const articleMatch = /<article\b[^>]*>([\s\S]*?)<\/article>/i.exec(html);
  const scope = articleMatch && articleMatch[1].length > 300 ? articleMatch[1] : html;

  const cleaned = scope
    .replace(/<!--[\s\S]*?-->/g, ' ')
    .replace(/<(script|style|noscript|svg|nav|header|footer|aside|form|iframe)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ');

  const paragraphs = [];
  const pRe = /<p\b[^>]*>([\s\S]*?)<\/p>/gi;
  let m;
  while ((m = pRe.exec(cleaned)) !== null) {
    const txt = stripHtml(m[1]);
    if (txt.length >= 35) paragraphs.push(txt);
  }
  if (paragraphs.length > 0) return paragraphs.join(' ');
  return stripHtml(cleaned);
}

/**
 * Extract structured article fields from raw HTML (JSON-LD NewsArticle + <meta> + <article>/<p>).
 * Pure JS/regex — zero native or heavy DOM dependencies.
 */
export function extractArticleFromHtml(html, url, fallbackDate = null) {
  if (!html) return null;
  const src = String(html);

  let ldTitle = '';
  let ldBody = '';
  let ldDesc = '';
  let ldDate = '';
  let ldAuthor = '';

  const ldRe = /<script\b[^>]*type\s*=\s*["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = ldRe.exec(src)) !== null) {
    const rawJson = m[1].trim();
    if (!rawJson) continue;
    let parsed;
    try {
      parsed = JSON.parse(rawJson);
    } catch {
      try {
        // Handle occasional unescaped control chars in old Romanian news JSON-LD
        parsed = JSON.parse(rawJson.replace(/[\u0000-\u001F]+/g, ' '));
      } catch {
        continue;
      }
    }
    const nodes = collectJsonLdNodes(parsed);
    for (const node of nodes) {
      const types = Array.isArray(node['@type']) ? node['@type'] : [node['@type']];
      const isArticle = types.some(
        (t) => typeof t === 'string' && /Article|NewsArticle|BlogPosting|Reportage/i.test(t)
      );
      if (!isArticle) continue;
      if (!ldTitle && (node.headline || node.name)) {
        ldTitle = stripHtml(node.headline || node.name);
      }
      if (!ldBody && node.articleBody) {
        ldBody = stripHtml(node.articleBody);
      }
      if (!ldDesc && node.description) {
        ldDesc = stripHtml(node.description);
      }
      if (!ldDate && (node.datePublished || node.dateCreated)) {
        ldDate = String(node.datePublished || node.dateCreated);
      }
      if (!ldAuthor && node.author) {
        ldAuthor = extractAuthorName(node.author);
      }
    }
  }

  const ogTitle = getMetaContent(src, 'property', ['og:title', 'twitter:title']);
  const metaTitleTag = (() => {
    const tm = /<title\b[^>]*>([\s\S]*?)<\/title>/i.exec(src);
    return tm ? stripHtml(tm[1]) : '';
  })();
  const h1Tag = (() => {
    const hm = /<h1\b[^>]*>([\s\S]*?)<\/h1>/i.exec(src);
    return hm ? stripHtml(hm[1]) : '';
  })();

  const title = (ldTitle || ogTitle || h1Tag || metaTitleTag || '')
    .replace(/\s*[|\-–—]\s*(Adevărul|Adevarul|Digi24|Știrile ProTV|Stirile ProTV|Ziare\.com|Ziarul Financiar|Antena 3|Jurnalul|Realitatea|EVZ|Libertatea|România Liberă|Wall-Street|Capital|Cotidianul|Profit\.ro|Observator|Antena 1).*$/i, '')
    .trim();

  const metaDesc =
    getMetaContent(src, 'property', ['og:description', 'twitter:description']) ||
    getMetaContent(src, 'name', ['description']);

  const metaDate =
    getMetaContent(src, 'property', ['article:published_time', 'og:published_time', 'pubdate']) ||
    getMetaContent(src, 'name', ['publish-date', 'pubdate', 'publishdate', 'date', 'dc.date.issued', 'sailthru.date', 'cXenseParse:recs:publishtime']) ||
    getMetaContent(src, 'itemprop', ['datePublished']);

  const metaAuthor =
    getMetaContent(src, 'name', ['author', 'article:author', 'cXenseParse:author']) ||
    getMetaContent(src, 'property', ['article:author']);

  const body = ldBody.length >= 120 ? ldBody : extractParagraphText(src);
  const snippet = makeSnippet(ldDesc || metaDesc || body, 280);
  const author = (ldAuthor || metaAuthor || '').slice(0, 120);

  // Date priority: JSON-LD -> meta -> URL -> fallback (e.g. CC crawl timestamp)
  const parsedDate =
    normalizeIsoDate(ldDate) ||
    normalizeIsoDate(metaDate) ||
    extractDateFromUrl(url) ||
    normalizeIsoDate(fallbackDate);

  if (!title || !parsedDate) return null;

  return {
    title,
    titleFolded: foldRo(title),
    snippet,
    bodyFolded: truncateBody(foldRo(body)),
    author,
    publishedAt: parsedDate.iso,
    year: parsedDate.year,
  };
}

/**
 * Build a safe FTS5 MATCH query from user input (handles quotes for exact phrases
 * and diacritic-folded tokens). Matches web/lib/turso.js semantics.
 */
export function buildFtsQuery(rawQuery) {
  const tokens = [];
  const re = /"([^"]+)"|(\S+)/g;
  let m;
  while ((m = re.exec(String(rawQuery || ''))) !== null) {
    if (m[1]) {
      const folded = foldRo(m[1]).replace(/["']/g, ' ').replace(/\s+/g, ' ').trim();
      if (folded) tokens.push(`"${folded}"`);
    } else if (m[2]) {
      const folded = foldRo(m[2]).replace(/[^a-z0-9]+/g, ' ').trim();
      if (!folded) continue;
      for (const part of folded.split(/\s+/)) {
        if (part) tokens.push(`"${part}"`);
      }
    }
  }
  return tokens.join(' ');
}
