// Resumable Common Crawl harvester using https://data.commoncrawl.org/ (CloudFront S3 mirror).
// Uses HTTP Range binary search on cluster.idx -> CDX gzip block Range -> WARC/ARC byte-range fetch.
// NEVER uses index.commoncrawl.org (blocked / connection-refused from cloud environments, #10/#12).
// Zero native or external dependencies (Node 20+ ESM).

import { gunzipSync } from 'node:zlib';
import { readOldPage } from './old-pages.mjs';

const CC_DATA_BASE = 'https://data.commoncrawl.org';
const USER_AGENT = 'StiriRo-ArchiveIndexer/1.0 (+https://github.com/cezarxz1972/StiriRo)';

export const CC_DOMAINS = [
  { id: 'adevarul', name: 'Adevărul', domain: 'adevarul.ro', article: /_0_\d+\.html|-1_[0-9a-f]{24}(\/index\.html)?\/?$/ },
  { id: 'protv', name: 'Știrile ProTV', domain: 'stirileprotv.ro' },
  { id: 'digi24', name: 'Digi24', domain: 'digi24.ro' },
  { id: 'ziare', name: 'Ziare.com', domain: 'ziare.com', article: /-\d{5,}(\.html)?$/ },
  { id: 'zf', name: 'Ziarul Financiar', domain: 'zf.ro' },
  { id: 'antena3', name: 'Antena 3', domain: 'antena3.ro' },
  { id: 'jurnalul', name: 'Jurnalul', domain: 'jurnalul.ro' },
  { id: 'realitatea', name: 'Realitatea', domain: 'realitatea.net' },
  { id: 'evz', name: 'Evenimentul Zilei', domain: 'evz.ro' },
  { id: 'libertatea', name: 'Libertatea', domain: 'libertatea.ro' },
  { id: 'romanialibera', name: 'România Liberă', domain: 'romanialibera.ro' },
  { id: 'wallstreet', name: 'Wall-Street.ro', domain: 'wall-street.ro' },
  { id: 'capital', name: 'Capital', domain: 'capital.ro' },
  { id: 'cotidianul', name: 'Cotidianul', domain: 'cotidianul.ro' },
  { id: 'profit', name: 'Profit.ro', domain: 'profit.ro' },
  { id: 'observator', name: 'Observator', domain: 'observatornews.ro' },
  { id: 'a1', name: 'Antena 1', domain: 'a1.ro' },
];

export const CC_CRAWLS = [
  { id: 'CC-MAIN-2008-2009', years: [2008, 2009] },
  { id: 'CC-MAIN-2009-2010', years: [2009, 2010] },
  { id: 'CC-MAIN-2012', years: [2012] },
  { id: 'CC-MAIN-2013-20', years: [2013] },
  { id: 'CC-MAIN-2013-48', years: [2013] },
  { id: 'CC-MAIN-2014-10', years: [2014] },
  { id: 'CC-MAIN-2014-35', years: [2014] },
  { id: 'CC-MAIN-2014-52', years: [2014] },
  { id: 'CC-MAIN-2015-14', years: [2015] },
  { id: 'CC-MAIN-2015-32', years: [2015] },
  { id: 'CC-MAIN-2015-48', years: [2015] },
  { id: 'CC-MAIN-2016-18', years: [2016] },
  { id: 'CC-MAIN-2016-36', years: [2016] },
  { id: 'CC-MAIN-2016-50', years: [2016] },
  { id: 'CC-MAIN-2017-17', years: [2017] },
  { id: 'CC-MAIN-2017-34', years: [2017] },
  { id: 'CC-MAIN-2017-47', years: [2017] },
];

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/** Convert `adevarul.ro` -> `ro,adevarul` (SURT domain prefix). */
export function domainToSurtBase(domain) {
  return String(domain)
    .toLowerCase()
    .replace(/^www\./, '')
    .split('.')
    .reverse()
    .join(',');
}

// Common Crawl asks to stay under 10 small requests a second and to wait at least 10 s after a
// refusal (commoncrawl.org/blog/oct-nov-2023-performance-issues). One pace for the whole run.
const pace = { interval: 150, next: 0, refusals: 0, waits: [20000, 60000, 180000, 300000] };

/** For tests and for --delay-ms: the time between two requests. */
export function setPace(interval, waits = pace.waits) {
  Object.assign(pace, { interval, waits, next: 0, refusals: 0 });
}

class RefusedError extends Error {}

async function myTurn() {
  const now = Date.now();
  const at = Math.max(now, pace.next);
  pace.next = at + pace.interval;
  if (at > now) await sleep(at - now);
}

/** One request at the common pace; a refusal makes every request wait, and many end the run. */
async function ask(url, init = {}) {
  let failures = 0;
  for (;;) {
    await myTurn();
    const sent = Date.now();
    let res = null;
    let error = null;
    try {
      res = await fetch(url, {
        ...init,
        headers: { 'User-Agent': USER_AGENT, ...init.headers },
        signal: AbortSignal.timeout(30000),
      });
      if (res.ok) {
        const buffer = Buffer.from(await res.arrayBuffer());
        pace.refusals = 0;
        return { status: res.status, headers: res.headers, buffer };
      }
      if (res.status === 404) return { status: 404, headers: res.headers, buffer: null };
    } catch (err) {
      error = err;
    }
    if (res && [403, 429, 503].includes(res.status)) {
      // Requests sent before the pause began belong to the same refusal.
      if (sent >= (pace.pausedAt || 0)) {
        if (pace.refusals >= pace.waits.length) throw new RefusedError(`HTTP ${res.status} again and again`);
        pace.pausedAt = Date.now() + pace.waits[pace.refusals];
        pace.next = Math.max(pace.next, pace.pausedAt);
        pace.refusals++;
        console.log(`[pace] HTTP ${res.status}, waiting ${pace.waits[pace.refusals - 1] / 1000} s`);
      }
      continue;
    }
    if (++failures > 4) throw error || new Error(`HTTP ${res.status} for ${url}`);
    await sleep(Math.min(1000 * 2 ** failures, 15000));
  }
}

async function fetchBufferWithRetry(url, headers = {}) {
  return ask(url, { headers });
}

async function getContentLength(url) {
  const res = await ask(url, { method: 'HEAD' });
  const len = Number(res.headers.get('content-length') || 0);
  if (!len) throw new Error(`HEAD ${url} returned missing/zero Content-Length`);
  return len;
}

/** One address per story: no tracking parameters, no fragment. */
export function storyUrl(rawUrl) {
  const u = new URL(rawUrl);
  u.hash = '';
  for (const key of [...u.searchParams.keys()]) {
    if (/^(utm_|fb_|fbclid|gclid|ref$|ref_|comm_ref|displayAjax$|c$)/i.test(key)) u.searchParams.delete(key);
  }
  return u.toString();
}

/** The same story under http/https, with and without www. */
function urlVariants(url) {
  const bare = url.replace(/^https?:\/\/(www\.)?/, '');
  return ['http://', 'https://', 'http://www.', 'https://www.'].map((p) => p + bare);
}

function parseClusterLine(line) {
  const parts = line.trim().split('\t');
  if (parts.length < 4) return null;
  const key = parts[0];
  const cdxFile = parts[1];
  const offset = Number(parts[2]);
  const length = Number(parts[3]);
  if (!cdxFile || !Number.isFinite(offset) || !Number.isFinite(length)) return null;
  return { key, cdxFile, offset, length };
}

/**
 * Binary-search `cluster.idx` over HTTP Range requests to find all CDX gzip blocks
 * that may contain URLs for `domain` (both `ro,domain)/` and `ro,domain,www)/`).
 */
export async function findClusterBlocks(crawlId, domain) {
  const idxUrl = `${CC_DATA_BASE}/cc-index/collections/${crawlId}/indexes/cluster.idx`;
  const totalSize = await getContentLength(idxUrl);
  const surtBase = domainToSurtBase(domain);
  const lowerBound = `${surtBase})`; // ')' (41) < ',' (44) < '-' (45)

  // Small cluster.idx (< 2 MB, e.g. 2008-2010 crawls): fetch directly in 1 request
  if (totalSize <= 2 * 1024 * 1024) {
    const { buffer } = await fetchBufferWithRetry(idxUrl);
    if (!buffer) return [];
    const lines = buffer.toString('utf8').split('\n');
    return extractMatchingClusterLines(lines, surtBase, lowerBound);
  }

  // Binary search for the byte offset where lines >= lowerBound begin
  let lo = 0;
  let hi = totalSize;
  const WINDOW = 16384;

  while (hi - lo > WINDOW) {
    const mid = Math.floor((lo + hi) / 2);
    const start = Math.max(0, mid - 2048);
    const end = Math.min(totalSize - 1, mid + 4096);
    const { buffer } = await fetchBufferWithRetry(idxUrl, { Range: `bytes=${start}-${end}` });
    if (!buffer) break;
    const text = buffer.toString('utf8');
    // Skip first partial line if start > 0
    const firstNl = start > 0 ? text.indexOf('\n') : -1;
    const secondNl = text.indexOf('\n', firstNl + 1);
    if (secondNl === -1) break;
    const sampleLine = text.slice(firstNl + 1, secondNl);
    if (sampleLine < lowerBound) {
      lo = mid;
    } else {
      hi = mid;
    }
  }

  // Read forward from slightly before `lo` until keys pass `surtBase,`
  const blocks = [];
  let cursor = Math.max(0, lo - 8192);
  let prevLine = null;
  let entered = false;
  const CHUNK = 131072; // 128 KB

  while (cursor < totalSize) {
    const end = Math.min(totalSize - 1, cursor + CHUNK - 1);
    const { buffer } = await fetchBufferWithRetry(idxUrl, { Range: `bytes=${cursor}-${end}` });
    if (!buffer || buffer.length === 0) break;

    let text = buffer.toString('utf8');
    if (cursor > 0) {
      const nl = text.indexOf('\n');
      if (nl !== -1) text = text.slice(nl + 1);
    }
    // Trim trailing partial line unless at EOF
    let consumedBytes = buffer.length;
    if (end < totalSize - 1) {
      const lastNl = text.lastIndexOf('\n');
      if (lastNl !== -1) {
        const trailing = Buffer.byteLength(text.slice(lastNl + 1), 'utf8');
        consumedBytes = buffer.length - trailing;
        text = text.slice(0, lastNl);
      }
    }

    const lines = text.split('\n');
    let done = false;
    for (const line of lines) {
      if (!line) continue;
      const key = line.split('\t')[0];
      const matches = key.startsWith(`${surtBase})`) || key.startsWith(`${surtBase},`);
      if (!entered) {
        if (matches || key >= lowerBound) {
          entered = true;
          if (prevLine) {
            const p = parseClusterLine(prevLine);
            if (p) blocks.push(p);
          }
          if (matches) {
            const p = parseClusterLine(line);
            if (p) blocks.push(p);
          } else if (key > `${surtBase},~`) {
            done = true;
            break;
          }
        } else {
          prevLine = line;
        }
      } else {
        if (matches) {
          const p = parseClusterLine(line);
          if (p) blocks.push(p);
        } else {
          done = true;
          break;
        }
      }
    }
    if (done || consumedBytes <= 0) break;
    cursor += consumedBytes;
    // Safety cap: don't scan more than 16 MB of cluster.idx for a single domain
    if (cursor - lo > 16 * 1024 * 1024) break;
  }

  // Deduplicate by cdxFile + offset
  const seen = new Set();
  return blocks.filter((b) => {
    const k = `${b.cdxFile}:${b.offset}`;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

function extractMatchingClusterLines(lines, surtBase, lowerBound) {
  const blocks = [];
  let prev = null;
  let entered = false;
  for (const line of lines) {
    if (!line) continue;
    const key = line.split('\t')[0];
    const matches = key.startsWith(`${surtBase})`) || key.startsWith(`${surtBase},`);
    if (!entered) {
      if (matches || key >= lowerBound) {
        entered = true;
        if (prev) {
          const p = parseClusterLine(prev);
          if (p) blocks.push(p);
        }
        if (matches) {
          const p = parseClusterLine(line);
          if (p) blocks.push(p);
        } else {
          break;
        }
      } else {
        prev = line;
      }
    } else if (matches) {
      const p = parseClusterLine(line);
      if (p) blocks.push(p);
    } else {
      break;
    }
  }
  return blocks;
}

/** Heuristic filter to skip homepages, tag/category listings, assets, and search pages. */
export function isLikelyArticleUrl(rawUrl) {
  let u;
  try {
    u = new URL(rawUrl);
  } catch {
    return false;
  }
  const path = u.pathname || '/';
  if (path === '/' || path.length < 12 || path.includes('/.../')) return false;
  if (/\.(css|js|jpg|jpeg|png|gif|webp|svg|ico|xml|json|pdf|zip|mp4|mp3|woff2?|ttf|eot|txt)$/i.test(path)) {
    return false;
  }
  if (/^\/(tag|tags|eticheta|categorie|category|author|autor|cautare|cauta|search|feed|rss|wp-content|wp-includes|wp-admin|wp-json|login|register|arhiva\/?$|ultimele-stiri\/?$|video\/?$|foto\/?$)/i.test(path)) {
    return false;
  }
  if (/\/(page|pagina|pag)[/-]\d+/i.test(path)) return false;
  // Comments, print copies, company listings, webcams and subject pages are not stories.
  if (/\/(comment|comentarii|catalog|webcam|cautare|emisiuni\/read|continut\/stiri)\/|-imprima-\d+/i.test(path)) return false;
  if (u.search && /[?&](s|q|page|p|paged|replytocom)=/i.test(u.search)) return false;
  // Require at least one hyphen or numeric ID in the last path segment
  const lastSeg = path.replace(/\/+$/, '').split('/').pop() || '';
  if (!lastSeg.includes('-') && !/\d{4,}/.test(lastSeg)) return false;
  return true;
}

/** Parse CDX lines from a decompressed gzip block for the target domain. */
export function parseCdxBlock(buf, surtBase, article = null) {
  const text = gunzipSync(buf).toString('utf8');
  const records = [];
  for (const line of text.split('\n')) {
    if (!line) continue;
    const sp1 = line.indexOf(' ');
    if (sp1 === -1) continue;
    const surt = line.slice(0, sp1);
    if (!surt.startsWith(`${surtBase})`) && !surt.startsWith(`${surtBase},www)`)) continue;
    const sp2 = line.indexOf(' ', sp1 + 1);
    if (sp2 === -1) continue;
    const timestamp = line.slice(sp1 + 1, sp2);
    const jsonStr = line.slice(sp2 + 1).trim();
    if (!jsonStr.startsWith('{')) continue;

    let meta;
    try {
      meta = JSON.parse(jsonStr);
    } catch {
      continue;
    }
    const status = String(meta.status || '');
    if (status !== '200') continue;
    const mime = String(meta['mime-detected'] || meta.mime || '').toLowerCase();
    if (mime && !mime.includes('html')) continue;
    if (!meta.url || !meta.filename || meta.offset == null || meta.length == null) continue;
    if (!isLikelyArticleUrl(meta.url)) continue;
    if (article && !article.test(meta.url.split(/[?#]/)[0])) continue;

    records.push({
      url: meta.url,
      timestamp,
      filename: meta.filename,
      offset: Number(meta.offset),
      length: Number(meta.length),
    });
  }
  return records;
}

/** Extract HTML body string from a decompressed WARC or legacy ARC record buffer. */
export function extractHtmlFromWarcOrArc(rawBuf) {
  const sepCrLf = Buffer.from('\r\n\r\n');
  const sepLf = Buffer.from('\n\n');

  let offset = 0;
  const headStr = rawBuf.subarray(0, Math.min(rawBuf.length, 64)).toString('latin1');

  if (headStr.startsWith('WARC/')) {
    // WARC record: WARC headers \r\n\r\n HTTP headers \r\n\r\n HTML body
    const warcEnd = rawBuf.indexOf(sepCrLf);
    if (warcEnd === -1) return '';
    offset = warcEnd + 4;
  } else {
    // Legacy ARC record (2008-2012): single header line \n HTTP headers \r\n\r\n HTML body
    const firstNl = rawBuf.indexOf(0x0a);
    if (firstNl === -1) return '';
    offset = firstNl + 1;
  }

  let httpEnd = rawBuf.indexOf(sepCrLf, offset);
  let headerBytes;
  let bodyBuf;
  if (httpEnd !== -1) {
    headerBytes = rawBuf.subarray(offset, httpEnd);
    bodyBuf = rawBuf.subarray(httpEnd + 4);
  } else {
    httpEnd = rawBuf.indexOf(sepLf, offset);
    if (httpEnd === -1) return '';
    headerBytes = rawBuf.subarray(offset, httpEnd);
    bodyBuf = rawBuf.subarray(httpEnd + 2);
  }

  const httpHeaders = headerBytes.toString('latin1');
  const charsetMatch = /charset\s*=\s*["']?([a-z0-9_-]+)/i.exec(httpHeaders);
  let charset = (charsetMatch?.[1] || '').toLowerCase();

  // Also sniff meta charset from the first 2 KB of HTML if header didn't specify
  if (!charset) {
    const headHtml = bodyBuf.subarray(0, Math.min(bodyBuf.length, 2048)).toString('latin1');
    const metaCs = /charset\s*=\s*["']?([a-z0-9_-]+)/i.exec(headHtml);
    if (metaCs) charset = metaCs[1].toLowerCase();
  }

  if (charset === 'iso-8859-2' || charset === 'latin2' || charset === 'windows-1250' || charset === 'cp1250') {
    try {
      return new TextDecoder(charset === 'cp1250' ? 'windows-1250' : charset).decode(bodyBuf);
    } catch {
      // fall through to utf-8
    }
  }
  const text = bodyBuf.toString('utf8');
  // Some old pages say UTF-8 but are not; Romanian sites of the time used windows-1250.
  if ((text.match(/\uFFFD/g) || []).length > 20) return new TextDecoder('windows-1250').decode(bodyBuf);
  return text;
}

/** One archived page as a row for the store, or null when it is not a dated story. */
async function readRecord(rec, dom, skipped) {
  const { buffer } = await fetchBufferWithRetry(`${CC_DATA_BASE}/${rec.filename}`, {
    Range: `bytes=${rec.offset}-${rec.offset + rec.length - 1}`,
  });
  const skip = (why) => {
    skipped[why] = (skipped[why] || 0) + 1;
    return null;
  };
  if (!buffer) return skip('missing');
  let html;
  try {
    html = extractHtmlFromWarcOrArc(gunzipSync(buffer));
  } catch {
    return skip('unreadable');
  }
  if (html.length < 200) return skip('empty');
  const story = readOldPage(html, rec.url, rec.timestamp, skip);
  return story && {
    url: rec.url,
    source_id: dom.id,
    source_name: dom.name,
    title: story.title,
    title_folded: story.titleFolded,
    snippet: story.snippet,
    body_folded: story.bodyFolded,
    author: story.author,
    published_at: story.publishedAt,
    year: story.year,
    origin: 'commoncrawl',
    wayback_url: '',
  };
}

/**
 * Harvest 2008-2017 Romanian news articles from Common Crawl via data.commoncrawl.org.
 */
export async function harvestCc(store, options = {}) {
  const {
    fromYear = 2008,
    toYear = 2017,
    domains = null,   // array of domain names or source IDs
    crawls = null,    // array of crawl IDs (e.g. ['CC-MAIN-2014-10'])
    maxArticles = 0,  // 0 = unlimited (per domain+crawl)
    maxBlocks = 0,    // 0 = unlimited CDX blocks per domain+crawl
    delayMs = 150,
    concurrency = 6,
    // Turso's free plan: 5 GB stored and 10 million rows written a month.
    maxBytes = 4.5e9,
    maxRowsWritten = 9e6,
    dryRun = false,
    resume = true,
    log = console.log,
  } = options;

  setPace(delayMs);

  const selectedDomains = domains && domains.length > 0
    ? CC_DOMAINS.filter((d) => domains.includes(d.id) || domains.includes(d.domain))
    : CC_DOMAINS;

  if (selectedDomains.length === 0) {
    throw new Error(`No matching CC domains. Available: ${CC_DOMAINS.map((d) => d.id).join(', ')}`);
  }

  const selectedCrawls = crawls && crawls.length > 0
    ? crawls.map((id) => ({ id }))
    : CC_CRAWLS.filter((c) => c.years.some((y) => y >= fromYear && y <= toYear));

  if (selectedCrawls.length === 0) {
    throw new Error(`No Common Crawl collections match ${fromYear}-${toYear}`);
  }

  const summary = {
    mode: 'cc',
    dryRun,
    crawlsProcessed: 0,
    domainsProcessed: 0,
    cdxMatched: 0,
    articlesExtracted: 0,
    articlesIndexed: 0,
    alreadyIndexed: 0,
    skippedOutOfRange: 0,
    errors: 0,
    details: [],
  };

  const month = `usage:${new Date().toISOString().slice(0, 7)}`;
  let writtenBefore = 0;
  if (!dryRun) {
    if (!(await store.getCheckpoint('cc2:trial-removed'))) {
      await store.removeTrialRows();
      await store.saveCheckpoint('cc2:trial-removed', 'DONE', 0);
    }
    writtenBefore = Number((await store.getCheckpoint(month))?.cursor || 0);
  }

  /** Why the run must stop now, or '' to go on. Turso blocks the whole database past its free limits. */
  async function limitReached() {
    if (dryRun) return '';
    const written = writtenBefore + (store.rowsWritten || 0);
    await store.saveCheckpoint(month, String(written), 0);
    if (written >= maxRowsWritten) return `rows written this month: ${written}`;
    const bytes = await store.sizeBytes();
    log(`[limits] ${(bytes / 1e9).toFixed(2)} GB stored, ${written} rows written this month`);
    return bytes >= maxBytes ? `storage: ${(bytes / 1e9).toFixed(2)} GB` : '';
  }

  function refused(err) {
    summary.stopped = `Common Crawl refuses requests (${err.message})`;
    log(`[limits] ${summary.stopped}. The next run continues from here.`);
    return summary;
  }

  for (const crawl of selectedCrawls) {
    for (const dom of selectedDomains) {
      // "cc2": the first version read wrong dates and could skip pages, so its marks do not count.
      const jobKey = `cc2:${crawl.id}:${dom.id}`;
      const tag = `[cc:${crawl.id}:${dom.id}]`;
      const checkpoint = resume && !dryRun ? await store.getCheckpoint(jobKey) : null;
      if (checkpoint?.cursor === 'DONE') {
        log(`${tag} Already DONE (${checkpoint.rows_indexed} rows), skipping`);
        continue;
      }

      const startBlockIdx = checkpoint?.cursor ? Number(checkpoint.cursor) || 0 : 0;
      let totalDomainRows = checkpoint?.rows_indexed || 0;
      const skipped = {};
      let extractedHere = 0;
      let indexedHere = 0;

      let blocks;
      try {
        blocks = await findClusterBlocks(crawl.id, dom.domain);
      } catch (err) {
        if (err instanceof RefusedError) return refused(err);
        summary.errors++;
        log(`${tag} cluster.idx error: ${err.message}`);
        continue;
      }

      log(`${tag} Found ${blocks.length} CDX block(s), starting at #${startBlockIdx}`);
      const surtBase = domainToSurtBase(dom.domain);
      const seenUrls = new Set();
      const blockLimit = maxBlocks > 0 ? Math.min(blocks.length, startBlockIdx + maxBlocks) : blocks.length;
      let next = startBlockIdx;

      for (let bi = startBlockIdx; bi < blockLimit; bi++) {
        const stop = await limitReached();
        if (stop) {
          summary.stopped = stop;
          log(`[limits] Stopped before the free plan runs out (${stop}). The next run continues from here.`);
          return summary;
        }

        const blk = blocks[bi];
        let records;
        try {
          const { buffer } = await fetchBufferWithRetry(
            `${CC_DATA_BASE}/cc-index/collections/${crawl.id}/indexes/${blk.cdxFile}`,
            { Range: `bytes=${blk.offset}-${blk.offset + blk.length - 1}` }
          );
          if (!buffer) throw new Error('missing');
          records = parseCdxBlock(buffer, surtBase, dom.article);
        } catch (err) {
          if (err instanceof RefusedError) return refused(err);
          // Leave the mark here, so the next run asks for this block again.
          summary.errors++;
          log(`${tag} CDX block #${bi} error: ${err.message}`);
          break;
        }
        summary.cdxMatched += records.length;

        let todo = [];
        for (const rec of records) {
          const url = storyUrl(rec.url);
          const key = urlVariants(url)[0];
          if (seenUrls.has(key)) continue;
          seenUrls.add(key);
          todo.push({ ...rec, url });
        }
        if (!dryRun && todo.length > 0) {
          const have = await store.existingUrls(todo.flatMap((r) => urlVariants(r.url)));
          const before = todo.length;
          todo = todo.filter((r) => !urlVariants(r.url).some((u) => have.has(u)));
          summary.alreadyIndexed += before - todo.length;
        }

        let failed = 0;
        let reachedCap = false;
        let refusal = null;
        const size = Math.max(1, concurrency);
        for (let i = 0; i < todo.length && !reachedCap; i += 50) {
          const queue = todo.slice(i, i + 50);
          const batch = [];
          await Promise.all(Array.from({ length: size }, async () => {
            for (let rec = queue.shift(); rec; rec = queue.shift()) {
              const row = await readRecord(rec, dom, skipped).catch((err) => {
                if (err instanceof RefusedError) refusal = err;
                failed++;
                return null;
              });
              if (row && (row.year < fromYear || row.year > toYear)) summary.skippedOutOfRange++;
              else if (row) batch.push(row);
              if (refusal) queue.length = 0;
            }
          }));

          if (maxArticles > 0 && extractedHere + batch.length >= maxArticles) {
            batch.length = maxArticles - extractedHere;
            reachedCap = true;
          }
          extractedHere += batch.length;
          summary.articlesExtracted += batch.length;
          if (!dryRun && batch.length > 0) {
            const written = await store.upsertArticles(batch, { batchSize: 50 });
            indexedHere += written;
            totalDomainRows += written;
            summary.articlesIndexed += written;
          }
          if (refusal) return refused(refusal);
        }
        summary.errors += failed;

        // A capped block, or one where many pages did not arrive, is read again by the next run.
        const complete = !reachedCap && failed <= todo.length * 0.02;
        if (complete) next = bi + 1;
        if (!dryRun) {
          await store.saveCheckpoint(jobKey, next >= blocks.length ? 'DONE' : String(next), totalDomainRows);
        }
        log(`${tag} Block ${bi + 1}/${blocks.length}: ${todo.length} pages, ${extractedHere} stories so far`);
        if (!complete) break;
      }

      if (blocks.length === 0 && !dryRun) await store.saveCheckpoint(jobKey, 'DONE', totalDomainRows);
      summary.domainsProcessed++;
      summary.details.push({
        crawl: crawl.id,
        domain: dom.domain,
        extracted: extractedHere,
        indexed: dryRun ? 0 : indexedHere,
        skipped,
      });
      log(`${tag} Done: extracted=${extractedHere}, indexed=${dryRun ? '0 (dry-run)' : indexedHere}, skipped=${JSON.stringify(skipped)}`);
    }
    summary.crawlsProcessed++;
  }

  return summary;
}
