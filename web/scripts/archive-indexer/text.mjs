// Pure-JS text utilities for Romanian diacritic folding, HTML stripping,
// entity decoding and date normalization. Old pages are read in old-pages.mjs.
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
  period: '.',
  comma: ',',
  colon: ':',
  excl: '!',
  quest: '?',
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
