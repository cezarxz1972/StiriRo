// Resumable WordPress REST API bulk JSON harvester for 2008-2017 Romanian news.
// Slices by month to avoid ElasticPress's 10,000-hit pagination cap (#11).
// Zero native or external dependencies (Node 20+ ESM).

import { foldRo, stripHtml, makeSnippet, truncateBody, normalizeIsoDate } from './text.mjs';

export const WP_SOURCES = [
  { id: 'hotnews', name: 'HotNews', baseUrl: 'https://hotnews.ro', minYear: 2008 },
  { id: 'mediafax', name: 'Mediafax', baseUrl: 'https://www.mediafax.ro', minYear: 2008 },
  { id: 'gandul', name: 'Gândul', baseUrl: 'https://www.gandul.ro', minYear: 2011 },
  { id: 'economica', name: 'Economica.net', baseUrl: 'https://www.economica.net', minYear: 2011 },
  { id: 'ziuaveche', name: 'Ziuaveche', baseUrl: 'https://www.ziuaveche.ro', minYear: 2010 },
  { id: 'prosport', name: 'ProSport', baseUrl: 'https://www.prosport.ro', minYear: 2008 },
];

const USER_AGENT = 'StiriRo-ArchiveIndexer/1.0 (+https://github.com/cezarxz1972/StiriRo)';

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function daysInMonth(year, month) {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

function monthKey(year, month) {
  return `${year}-${String(month).padStart(2, '0')}`;
}

async function fetchJsonWithRetry(url, maxRetries = 4) {
  let lastErr;
  for (let attempt = 0; attempt <= maxRetries; attempt++) {
    try {
      const res = await fetch(url, {
        headers: {
          'User-Agent': USER_AGENT,
          Accept: 'application/json',
        },
        signal: AbortSignal.timeout(25000),
      });

      // WordPress returns 400 when page exceeds X-WP-TotalPages
      if (res.status === 400) {
        const body = await res.text().catch(() => '');
        if (body.includes('rest_post_invalid_page_number')) {
          return { status: 400, done: true, data: [], totalPages: 0 };
        }
        throw new Error(`HTTP 400: ${body.slice(0, 200)}`);
      }

      if (res.status === 429 || res.status >= 500) {
        const retryAfter = Number(res.headers.get('retry-after') || 0);
        const waitMs = retryAfter > 0
          ? Math.min(retryAfter * 1000, 30000)
          : Math.min(1500 * 2 ** attempt + Math.random() * 500, 20000);
        if (attempt < maxRetries) {
          await sleep(waitMs);
          continue;
        }
        throw new Error(`HTTP ${res.status} after ${maxRetries + 1} attempts`);
      }

      if (!res.ok) {
        throw new Error(`HTTP ${res.status} ${res.statusText}`);
      }

      const totalPages = Number(res.headers.get('x-wp-totalpages') || 0);
      const totalItems = Number(res.headers.get('x-wp-total') || 0);
      const data = await res.json();
      return { status: res.status, done: false, data: Array.isArray(data) ? data : [], totalPages, totalItems };
    } catch (err) {
      lastErr = err;
      if (attempt === maxRetries) throw err;
      await sleep(Math.min(1000 * 2 ** attempt + Math.random() * 500, 15000));
    }
  }
  throw lastErr;
}

function mapWpPost(post, source, fromYear, toYear) {
  const url = String(post?.link || '').trim();
  if (!url) return null;

  const title = stripHtml(post?.title?.rendered || '');
  if (!title) return null;

  // WordPress after=/before= filter on site-local `date` (Europe/Bucharest),
  // so prefer `date` to avoid UTC-2 shifts dropping Jan 1 00:00-01:59 posts.
  const parsedDate = normalizeIsoDate(post?.date || post?.date_gmt);
  if (!parsedDate) return null;
  if (parsedDate.year < fromYear || parsedDate.year > toYear) return null;

  const bodyText = stripHtml(post?.content?.rendered || '');
  const snippet = makeSnippet(bodyText || title, 280);

  let author = '';
  const embeddedAuthor = post?._embedded?.author;
  if (Array.isArray(embeddedAuthor) && embeddedAuthor[0]?.name) {
    author = stripHtml(embeddedAuthor[0].name).slice(0, 120);
  }

  return {
    url,
    source_id: source.id,
    source_name: source.name,
    title,
    title_folded: foldRo(title),
    snippet,
    body_folded: truncateBody(foldRo(bodyText)),
    author,
    published_at: parsedDate.iso,
    year: parsedDate.year,
    origin: 'wp-rest',
    wayback_url: '',
  };
}

/**
 * Harvest WordPress REST archives month-by-month into the given store.
 */
export async function harvestWp(store, options = {}) {
  const {
    fromYear = 2008,
    toYear = 2017,
    sources = null,
    maxPagesPerMonth = 0, // 0 = unlimited (capped at 100 by ElasticPress safety)
    maxMonths = 0,        // 0 = unlimited
    perPage = 100,
    delayMs = 250,
    dryRun = false,
    resume = true,
    log = console.log,
  } = options;

  const selected = sources && sources.length > 0
    ? WP_SOURCES.filter((s) => sources.includes(s.id))
    : WP_SOURCES;

  if (selected.length === 0) {
    throw new Error(`No matching WP sources. Available: ${WP_SOURCES.map((s) => s.id).join(', ')}`);
  }

  const summary = {
    mode: 'wp',
    dryRun,
    sourcesProcessed: 0,
    monthsProcessed: 0,
    articlesFetched: 0,
    articlesIndexed: 0,
    errors: 0,
    perSource: {},
  };

  for (const source of selected) {
    const startYear = Math.max(fromYear, source.minYear);
    if (startYear > toYear) {
      log(`[wp:${source.id}] Skipping (archive starts ${source.minYear} > toYear ${toYear})`);
      continue;
    }

    const jobKey = `wp:${source.id}:${fromYear}-${toYear}`;
    const checkpoint = resume && !dryRun ? await store.getCheckpoint(jobKey) : null;
    const resumeAfter = checkpoint?.cursor || '';
    let sourceRows = checkpoint?.rows_indexed || 0;
    let sourceMonthsDone = 0;
    let sourceFetched = 0;

    log(`[wp:${source.id}] Starting ${startYear}-${toYear}` + (resumeAfter ? ` (resuming after ${resumeAfter})` : ''));

    outer: for (let year = startYear; year <= toYear; year++) {
      for (let month = 1; month <= 12; month++) {
        const mk = monthKey(year, month);
        if (resumeAfter && mk <= resumeAfter) continue;
        if (maxMonths > 0 && sourceMonthsDone >= maxMonths) break outer;

        const lastDay = daysInMonth(year, month);
        const after = `${mk}-01T00:00:00`;
        const before = `${mk}-${String(lastDay).padStart(2, '0')}T23:59:59`;

        let page = 1;
        let monthFetched = 0;
        let monthIndexed = 0;
        const hardPageCap = maxPagesPerMonth > 0 ? maxPagesPerMonth : 100;

        while (page <= hardPageCap) {
          const params = new URLSearchParams({
            after,
            before,
            per_page: String(perPage),
            page: String(page),
            orderby: 'date',
            order: 'asc',
            _fields: 'id,date,date_gmt,link,title,content,author,_embedded',
            _embed: 'author',
          });
          const url = `${source.baseUrl}/wp-json/wp/v2/posts?${params.toString()}`;

          let resp;
          try {
            resp = await fetchJsonWithRetry(url);
          } catch (err) {
            summary.errors++;
            log(`[wp:${source.id}] ${mk} p${page} ERROR: ${err.message}`);
            break;
          }

          if (resp.done || resp.data.length === 0) break;

          const mapped = [];
          for (const post of resp.data) {
            const row = mapWpPost(post, source, fromYear, toYear);
            if (row) mapped.push(row);
          }

          monthFetched += mapped.length;
          sourceFetched += mapped.length;
          summary.articlesFetched += mapped.length;

          if (!dryRun && mapped.length > 0) {
            const written = await store.upsertArticles(mapped, { batchSize: 60 });
            monthIndexed += written;
            sourceRows += written;
            summary.articlesIndexed += written;
          }

          if (resp.totalPages > 0 && page >= resp.totalPages) break;
          if (resp.data.length < perPage) break;

          page++;
          if (delayMs > 0) await sleep(delayMs);
        }

        sourceMonthsDone++;
        summary.monthsProcessed++;
        log(`[wp:${source.id}] ${mk}: fetched=${monthFetched}, indexed=${dryRun ? '0 (dry-run)' : monthIndexed}`);

        if (!dryRun) {
          await store.saveCheckpoint(jobKey, mk, sourceRows);
        }
        if (delayMs > 0) await sleep(delayMs);
      }
    }

    summary.sourcesProcessed++;
    summary.perSource[source.id] = { fetched: sourceFetched, totalRows: sourceRows, months: sourceMonthsDone };
  }

  return summary;
}
