// Stage-1 Online 2008–2017 Romanian News Archive Discovery.
// Combines three cloud-IP-safe online providers in parallel:
//   1. Turso FTS5 Cloud Index (when TURSO_DATABASE_URL is configured; <100ms)
//   2. Free Open WordPress REST APIs (Mediafax, HotNews, Gândul, Economica, Ziua Veche, ProSport)
//      with mandatory local exact-phrase & token post-filtering (fixes ElasticPress FP bug)
//   3. Serper.dev Google Web Search (when SERPER_API_KEY is configured)

import { parseRomanianDate } from './dates.js';
import { archiveSourceName, archiveSourceOf } from './sources.js';
import { bestAuthor, canonical, collapseWhitespace, plainText } from './text.js';
import { foldForArchive, isTursoConfigured, searchTursoArchive, upsertTursoArticles } from './turso.js';

const ARCHIVE_UA = 'StiriRo/1.0 (+https://github.com/cezarxz1972/StiriRo)';

export const WP_ARCHIVE_OUTLETS = [
  { id: 'mediafax', name: 'Mediafax', host: 'www.mediafax.ro', start: '2007-03-15', elasticPress: true, fullText: true },
  { id: 'hotnews', name: 'HotNews', host: 'hotnews.ro', start: '2000-01-01', elasticPress: false, fullText: false },
  { id: 'gandul', name: 'Gândul', host: 'www.gandul.ro', start: '2011-03-01', elasticPress: true, fullText: true },
  { id: 'economica', name: 'Economica.net', host: 'www.economica.net', start: '2011-10-14', elasticPress: false, fullText: true },
  { id: 'ziuaveche', name: 'Ziua Veche', host: 'www.ziuaveche.ro', start: '2010-01-22', elasticPress: false, fullText: true },
  { id: 'prosport', name: 'ProSport', host: 'www.prosport.ro', start: '2008-01-31', elasticPress: true, fullText: true },
];

const SERPER_SITE_BATCHES = [
  [
    'stirileprotv.ro', 'digi24.ro', 'adevarul.ro', 'ziare.com', 'evz.ro',
    'libertatea.ro', 'romanialibera.ro', 'zf.ro', 'antena3.ro',
  ],
  [
    'jurnalul.ro', 'realitatea.net', 'wall-street.ro', 'capital.ro', 'observatornews.ro',
    'hotnews.ro', 'mediafax.ro', 'gandul.ro', 'economica.net',
  ],
];

const BUCHAREST_DAY = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Bucharest',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
});

function toIsoDay(ms) {
  if (!Number.isFinite(ms)) return null;
  try {
    return BUCHAREST_DAY.format(new Date(ms));
  } catch {
    return new Date(ms).toISOString().slice(0, 10);
  }
}

/**
 * Normalizes `from` and `to` bounds (`YYYY` or `YYYY-MM-DD`) into `{ from, to }`.
 * Defaults to `2008-01-01` .. `2017-12-31`.
 */
export function normalizeDateBounds(rawFrom, rawTo) {
  const parseBound = (raw, isEnd) => {
    const s = String(raw ?? '').trim();
    if (/^\d{4}$/.test(s)) return isEnd ? `${s}-12-31` : `${s}-01-01`;
    if (/^\d{4}-\d{2}-\d{2}$/.test(s)) return s;
    const m = s.match(/^(\d{4}-\d{2}-\d{2})/);
    if (m) return m[1];
    return null;
  };
  let from = parseBound(rawFrom, false) || '2008-01-01';
  let to = parseBound(rawTo, true) || '2017-12-31';
  if (from > to) [from, to] = [to.slice(0, 4) + '-01-01', from.slice(0, 4) + '-12-31'];
  if (from > to) [from, to] = [to, from];
  return { from, to };
}

/**
 * Parses a user archive query into exact phrases (quoted strings + slash/hyphen compounds
 * like `34/2009` or `1/2011`) and required individual tokens, all diacritic-folded.
 */
export function parseArchiveQuery(rawQuery) {
  const raw = String(rawQuery ?? '').trim();
  const phrases = [];
  const tokens = [];

  const withoutQuotes = raw.replace(/"([^"]+)"/g, (_, phrase) => {
    const folded = foldForArchive(phrase);
    if (folded) phrases.push(folded);
    return ' ';
  });

  for (const part of withoutQuotes.split(/\s+/)) {
    const cleaned = part.replace(/["'()]/g, '').trim();
    if (!cleaned) continue;
    // Slash/hyphen compounds with digits (e.g. 34/2009, 1/2011) must stay adjacent.
    if (/[/-]/.test(cleaned) && /\d/.test(cleaned)) {
      const folded = foldForArchive(cleaned);
      if (folded) {
        if (folded.includes(' ')) phrases.push(folded);
        else tokens.push(folded);
      }
      continue;
    }
    const folded = foldForArchive(cleaned);
    if (!folded) continue;
    for (const tok of folded.split(' ')) {
      if (tok) tokens.push(tok);
    }
  }

  return {
    raw,
    phrases: [...new Set(phrases)],
    tokens: [...new Set(tokens)],
    plainSearch: collapseWhitespace(raw.replace(/"/g, ' ')),
  };
}

/**
 * Strictly verifies that a folded text contains all required phrases (exact word boundaries)
 * and all required tokens (exact boundaries for short/numeric tokens, word-start for >=4-char words).
 */
export function matchesArchiveQuery(foldedText, parsed) {
  if (!parsed.phrases.length && !parsed.tokens.length) return true;
  const padded = ` ${foldedText} `;

  for (const phrase of parsed.phrases) {
    if (!padded.includes(` ${phrase} `)) return false;
  }
  for (const tok of parsed.tokens) {
    if (tok.length < 4 || /^\d+$/.test(tok)) {
      if (!padded.includes(` ${tok} `)) return false;
    } else {
      if (!padded.includes(` ${tok}`)) return false;
    }
  }
  return true;
}

/** Extracts a clean snippet centered around the first matched phrase/token in `bodyText`. */
export function extractSnippet(bodyText, parsed, maxLen = 240) {
  const clean = collapseWhitespace(bodyText);
  if (!clean) return '';
  if (clean.length <= maxLen) return clean;

  const folded = foldForArchive(clean);
  const needles = [...parsed.phrases, ...parsed.tokens].filter((n) => n.length >= 2);
  let matchIdx = -1;
  for (const needle of needles) {
    const idx = folded.indexOf(needle);
    if (idx >= 0) {
      matchIdx = idx;
      break;
    }
  }

  if (matchIdx <= 60) {
    return clean.slice(0, maxLen).replace(/\s+\S*$/, '') + '…';
  }
  // Approximate offset in original string (diacritics are 1:1 with NFC characters in RO).
  const approxStart = Math.max(0, Math.min(clean.length - maxLen, matchIdx - 70));
  const slice = clean.slice(approxStart, approxStart + maxLen);
  const trimmedStart = approxStart > 0 ? slice.replace(/^\S*\s+/, '') : slice;
  const trimmed = approxStart + maxLen < clean.length ? trimmedStart.replace(/\s+\S*$/, '') : trimmedStart;
  return `${approxStart > 0 ? '…' : ''}${trimmed}${approxStart + maxLen < clean.length ? '…' : ''}`;
}

function wpAuthor(post) {
  const embedded = Array.isArray(post?._embedded?.author)
    ? post._embedded.author.map((a) => a?.name).filter(Boolean)
    : [];
  const meta = post?.parsely?.meta ?? {};
  const metaAuthors = Array.isArray(meta.author)
    ? meta.author.map((a) => (typeof a === 'string' ? a : a?.name))
    : [typeof meta.author === 'string' ? meta.author : meta.author?.name];
  return bestAuthor([
    ...embedded,
    ...metaAuthors,
    typeof meta.creator === 'string' ? meta.creator : meta.creator?.name,
    post?.yoast_head_json?.author,
  ]);
}

function wpPublishedMs(post, outletId) {
  // HotNews posts migrated in 2024 carry Romanian local time in `date_gmt` too.
  const isGMT = post.date_gmt && !(outletId === 'hotnews' && post.date_gmt === post.date);
  let ms = isGMT ? parseRomanianDate(`${post.date_gmt}Z`)?.date : null;
  ms ??= parseRomanianDate(post.date ?? '')?.date ?? null;
  return ms;
}

async function queryWpOutlet(outlet, parsed, { from, to, page, timeout = 8500 }) {
  if (outlet.start > to) {
    return {
      provider: {
        id: outlet.id,
        name: outlet.name,
        status: 'skipped',
        count: 0,
        note: `arhiva începe în ${outlet.start.slice(0, 4)}`,
      },
      items: [],
      hasMore: false,
    };
  }

  // ElasticPress strips quotes anyway; pass clean search text and strictly post-filter locally.
  const searchTerm = outlet.elasticPress ? parsed.plainSearch : parsed.raw;
  const params = new URLSearchParams({
    search: searchTerm,
    after: `${from}T00:00:00`,
    before: `${to}T23:59:59`,
    per_page: '50',
    page: String(page),
    _embed: 'author',
  });
  const url = `https://${outlet.host}/wp-json/wp/v2/posts?${params.toString()}`;

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const res = await fetch(url, {
      headers: {
        'User-Agent': ARCHIVE_UA,
        Accept: 'application/json',
        'Accept-Language': 'ro-RO,ro;q=0.9,en;q=0.5',
      },
      signal: controller.signal,
    });

    // WP returns 400 rest_post_invalid_page_number when page > totalPages.
    if (res.status === 400) {
      return {
        provider: { id: outlet.id, name: outlet.name, status: 'ok', count: 0, hasMore: false },
        items: [],
        hasMore: false,
      };
    }
    if (res.status === 403 || res.status === 429) {
      return {
        provider: { id: outlet.id, name: outlet.name, status: 'refused', count: 0, error: `HTTP ${res.status}` },
        items: [],
        hasMore: false,
      };
    }
    if (!res.ok) {
      return {
        provider: { id: outlet.id, name: outlet.name, status: 'error', count: 0, error: `HTTP ${res.status}` },
        items: [],
        hasMore: false,
      };
    }

    const totalPages = parseInt(res.headers.get('x-wp-totalpages') ?? '1', 10) || 1;
    const totalRaw = parseInt(res.headers.get('x-wp-total') ?? '0', 10) || 0;
    const posts = await res.json();
    if (!Array.isArray(posts)) {
      return {
        provider: { id: outlet.id, name: outlet.name, status: 'ok', count: 0, hasMore: false },
        items: [],
        hasMore: false,
      };
    }

    const items = [];
    for (const post of posts) {
      const link = post?.link;
      const title = plainText(post?.title?.rendered ?? '');
      if (!link || !title) continue;

      const bodyPlain = plainText(post?.content?.rendered ?? '');
      const excerptPlain = plainText(post?.excerpt?.rendered ?? '');
      const foldedFull = foldForArchive(`${title} ${bodyPlain || excerptPlain}`);

      // Mandatory local exact-phrase & token post-filter (fixes ElasticPress multi-token FP bug).
      if (!matchesArchiveQuery(foldedFull, parsed)) continue;

      const publishedAt = wpPublishedMs(post, outlet.id);
      const published = toIsoDay(publishedAt);
      if (published && (published < from || published > to)) continue;

      const snippet = extractSnippet(bodyPlain || excerptPlain, parsed);
      items.push({
        id: canonical(link),
        url: link,
        source: outlet.id,
        sourceName: outlet.name,
        title,
        summary: snippet,
        snippet,
        author: wpAuthor(post),
        imageURL: post.jetpack_featured_media_url || null,
        publishedAt,
        published,
        year: published ? parseInt(published.slice(0, 4), 10) : null,
        provider: outlet.id,
        origin: 'wp-rest',
        waybackUrl: null,
        bodyFolded: foldedFull.slice(0, 30000),
      });
    }

    const hasMore = page < totalPages && page < 20;
    return {
      provider: {
        id: outlet.id,
        name: outlet.name,
        status: 'ok',
        count: items.length,
        rawCount: posts.length,
        totalRaw,
        hasMore,
      },
      items,
      hasMore,
    };
  } catch (error) {
    return {
      provider: {
        id: outlet.id,
        name: outlet.name,
        status: error?.name === 'AbortError' ? 'timeout' : 'error',
        count: 0,
        error: String(error?.message ?? error),
      },
      items: [],
      hasMore: false,
    };
  } finally {
    clearTimeout(timer);
  }
}

async function querySerperBatch(queryText, sites, { from, to, page, apiKey, timeout = 7000 }) {
  const siteExpr = sites.map((s) => `site:${s}`).join(' OR ');
  const q = `${queryText} (${siteExpr}) after:${from} before:${to}`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const res = await fetch('https://google.serper.dev/search', {
      method: 'POST',
      headers: {
        'X-API-KEY': apiKey,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ q, gl: 'ro', hl: 'ro', num: 20, page }),
      signal: controller.signal,
    });
    if (!res.ok) throw new Error(`Serper HTTP ${res.status}`);
    const data = await res.json();
    return Array.isArray(data?.organic) ? data.organic : [];
  } finally {
    clearTimeout(timer);
  }
}

async function querySerper(parsed, { from, to, page, timeout = 8000 }) {
  const apiKey = String(process.env.SERPER_API_KEY ?? '').trim();
  if (!apiKey) {
    return {
      provider: { id: 'serper', name: 'Google Web (Serper)', status: 'unconfigured', count: 0 },
      items: [],
      hasMore: false,
    };
  }

  try {
    const settled = await Promise.allSettled(
      SERPER_SITE_BATCHES.map((sites) => querySerperBatch(parsed.raw, sites, { from, to, page, apiKey, timeout }))
    );
    const rawItems = settled.flatMap((r) => (r.status === 'fulfilled' ? r.value : []));
    const items = [];
    const seen = new Set();

    for (const r of rawItems) {
      const link = r?.link;
      const title = collapseWhitespace(r?.title ?? '');
      if (!link || !title) continue;
      const source = archiveSourceOf(link);
      if (!source) continue;
      const id = canonical(link);
      if (seen.has(id)) continue;

      const parsedDate = r?.date ? parseRomanianDate(r.date)?.date ?? (Number.isFinite(Date.parse(r.date)) ? Date.parse(r.date) : null) : null;
      const published = toIsoDay(parsedDate);
      // Reject clear date leaks outside requested [from, to] window.
      if (published && (published < from || published > to)) continue;

      const snippet = collapseWhitespace(r?.snippet ?? '');
      seen.add(id);
      items.push({
        id,
        url: link,
        source,
        sourceName: archiveSourceName(source) || source,
        title,
        summary: snippet,
        snippet,
        author: null,
        imageURL: null,
        publishedAt: parsedDate,
        published,
        year: published ? parseInt(published.slice(0, 4), 10) : null,
        provider: 'serper',
        origin: 'serper',
        waybackUrl: null,
      });
    }

    const anyFailed = settled.every((r) => r.status === 'rejected');
    if (anyFailed) {
      const err = settled[0].reason;
      return {
        provider: { id: 'serper', name: 'Google Web (Serper)', status: 'error', count: 0, error: String(err?.message ?? err) },
        items: [],
        hasMore: false,
      };
    }

    return {
      provider: { id: 'serper', name: 'Google Web (Serper)', status: 'ok', count: items.length, hasMore: rawItems.length >= 15 },
      items,
      hasMore: rawItems.length >= 15 && page < 5,
    };
  } catch (error) {
    return {
      provider: { id: 'serper', name: 'Google Web (Serper)', status: 'error', count: 0, error: String(error?.message ?? error) },
      items: [],
      hasMore: false,
    };
  }
}

async function queryTurso(rawQuery, { from, to, page, sourceId = null, timeout = 5000 }) {
  if (!isTursoConfigured()) {
    return {
      provider: { id: 'turso', name: 'Arhivă Cloud (Turso)', status: 'unconfigured', count: 0 },
      items: [],
      hasMore: false,
    };
  }
  try {
    const res = await searchTursoArchive({
      query: rawQuery,
      from,
      to,
      limit: 50,
      offset: (page - 1) * 50,
      sourceId,
      timeout,
    });
    return {
      provider: { id: 'turso', name: 'Arhivă Cloud (Turso)', status: 'ok', count: res.items.length, hasMore: res.hasMore },
      items: res.items,
      hasMore: res.hasMore,
    };
  } catch (error) {
    return {
      provider: { id: 'turso', name: 'Arhivă Cloud (Turso)', status: 'error', count: 0, error: String(error?.message ?? error) },
      items: [],
      hasMore: false,
    };
  }
}

function scoreItem(item, parsed) {
  const titleFolded = ` ${foldForArchive(item.title)} `;
  let score = 0;
  for (const p of parsed.phrases) {
    if (titleFolded.includes(` ${p} `)) score += 30;
  }
  let allTokensInTitle = parsed.tokens.length > 0;
  for (const t of parsed.tokens) {
    if (titleFolded.includes(` ${t}`)) score += 8;
    else allTokensInTitle = false;
  }
  if (allTokensInTitle) score += 15;
  if (item.provider === 'turso') score += 3;
  return score;
}

function deduplicateItems(allItems) {
  const byId = new Map();
  for (const item of allItems) {
    const existing = byId.get(item.id);
    if (!existing) {
      byId.set(item.id, item);
      continue;
    }
    // Keep richer metadata (longer snippet, exact date, author, waybackUrl).
    byId.set(item.id, {
      ...existing,
      title: item.title.length > existing.title.length ? item.title : existing.title,
      summary: item.summary.length > existing.summary.length ? item.summary : existing.summary,
      snippet: item.snippet.length > existing.snippet.length ? item.snippet : existing.snippet,
      author: existing.author || item.author || null,
      imageURL: existing.imageURL || item.imageURL || null,
      publishedAt: existing.publishedAt ?? item.publishedAt ?? null,
      published: existing.published || item.published || null,
      year: existing.year ?? item.year ?? null,
      waybackUrl: existing.waybackUrl || item.waybackUrl || null,
    });
  }
  return [...byId.values()];
}

/**
 * Online Stage-1 2008–2017 archive search combining Turso FTS5, 6 free WP REST outlets, and Serper.dev.
 */
export async function searchArchive2008(rawQuery, { from: rawFrom, to: rawTo, page = 1, sourceIds = null } = {}) {
  const { from, to } = normalizeDateBounds(rawFrom, rawTo);
  const parsed = parseArchiveQuery(rawQuery);
  const safePage = Math.min(20, Math.max(1, parseInt(page, 10) || 1));

  if (!parsed.phrases.length && !parsed.tokens.length) {
    return { items: [], providers: [], from, to, hasMore: false };
  }

  const filterSet = Array.isArray(sourceIds) && sourceIds.length ? new Set(sourceIds) : null;
  const wpOutlets = filterSet
    ? WP_ARCHIVE_OUTLETS.filter((o) => filterSet.has(o.id))
    : WP_ARCHIVE_OUTLETS;
  const singleSourceId = filterSet && filterSet.size === 1 ? [...filterSet][0] : null;

  const tasks = [
    queryTurso(rawQuery, { from, to, page: safePage, sourceId: singleSourceId }),
    ...wpOutlets.map((outlet) => queryWpOutlet(outlet, parsed, { from, to, page: safePage })),
    querySerper(parsed, { from, to, page: safePage }),
  ];

  const settled = await Promise.all(tasks);
  const providers = settled.map((r) => r.provider);
  const hasMore = settled.some((r) => r.hasMore);

  const rawDiscovered = settled.flatMap((r) => r.items);
  const deduped = deduplicateItems(rawDiscovered);

  // Write-through cache newly discovered WP/Serper items into Turso when configured (non-blocking).
  if (isTursoConfigured()) {
    const cacheable = deduped.filter((i) => i.provider !== 'turso' && i.published);
    if (cacheable.length) {
      upsertTursoArticles(cacheable.slice(0, 50), { timeout: 3500 }).catch(() => {});
    }
  }

  // Strip internal bodyFolded before returning JSON response.
  const items = deduped
    .sort((a, b) => {
      const diff = scoreItem(b, parsed) - scoreItem(a, parsed);
      if (diff !== 0) return diff;
      return (b.publishedAt ?? 0) - (a.publishedAt ?? 0);
    })
    .map(({ bodyFolded: _ignored, ...pub }) => pub);

  return { items, providers, from, to, hasMore };
}
