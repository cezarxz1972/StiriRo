// Resumable Common Crawl harvester using https://data.commoncrawl.org/ (CloudFront S3 mirror).
// Uses HTTP Range binary search on cluster.idx -> CDX gzip block Range -> WARC/ARC byte-range fetch.
// NEVER uses index.commoncrawl.org (blocked / connection-refused from cloud environments, #10/#12).
// Zero native or external dependencies (Node 20+ ESM).

import { gunzipSync } from 'node:zlib';
import { extractArticleFromHtml } from './text.mjs';

const CC_DATA_BASE = 'https://data.commoncrawl.org';
const USER_AGENT = 'StiriRo-ArchiveIndexer/1.0 (+https://github.com/cezarxz1972/StiriRo)';

export const CC_DOMAINS = [
  { id: 'adevarul', name: 'Adevărul', domain: 'adevarul.ro' },
  { id: 'protv', name: 'Știrile ProTV', domain: 'stirileprotv.ro' },
  { id: 'digi24', name: 'Digi24', domain: 'digi24.ro' },
  { id: 'ziare', name: 'Ziare.com', domain: 'ziare.com' },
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

async function fetchBufferWithRetry(url, headers = {}, maxRetries = 4) {
  let lastErr;
  for (let attempt = 0; attempt <= maxRetries; attempt++) {
    try {
      const res = await fetch(url, {
        headers: { 'User-Agent': USER_AGENT, ...headers },
        signal: AbortSignal.timeout(30000),
      });
      if (res.status === 404) return { status: 404, buffer: null };
      if (res.status === 429 || res.status >= 500) {
        if (attempt < maxRetries) {
          await sleep(Math.min(1000 * 2 ** attempt + Math.random() * 400, 15000));
          continue;
        }
        throw new Error(`HTTP ${res.status} for ${url}`);
      }
      if (!res.ok) throw new Error(`HTTP ${res.status} ${res.statusText} for ${url}`);
      const ab = await res.arrayBuffer();
      return { status: res.status, buffer: Buffer.from(ab) };
    } catch (err) {
      lastErr = err;
      if (attempt === maxRetries) throw err;
      await sleep(Math.min(800 * 2 ** attempt + Math.random() * 300, 12000));
    }
  }
  throw lastErr;
}

async function getContentLength(url) {
  const res = await fetch(url, {
    method: 'HEAD',
    headers: { 'User-Agent': USER_AGENT },
    signal: AbortSignal.timeout(20000),
  });
  if (!res.ok) throw new Error(`HEAD ${url} -> HTTP ${res.status}`);
  const len = Number(res.headers.get('content-length') || 0);
  if (!len) throw new Error(`HEAD ${url} returned missing/zero Content-Length`);
  return len;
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
  if (/\/(page|pagina|pag)\/\d+/i.test(path)) return false;
  if (u.search && /[?&](s|q|page|p|paged|utm_|replytocom)=/i.test(u.search)) return false;
  // Require at least one hyphen or numeric ID in the last path segment
  const lastSeg = path.replace(/\/+$/, '').split('/').pop() || '';
  if (!lastSeg.includes('-') && !/\d{4,}/.test(lastSeg)) return false;
  return true;
}

/** Parse CDX lines from a decompressed gzip block for the target domain. */
function parseCdxBlock(buf, surtBase) {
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
function extractHtmlFromWarcOrArc(rawBuf) {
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
  return bodyBuf.toString('utf8');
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
    delayMs = 100,
    dryRun = false,
    resume = true,
    log = console.log,
  } = options;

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
    skippedOutOfRange: 0,
    errors: 0,
    details: [],
  };

  for (const crawl of selectedCrawls) {
    for (const dom of selectedDomains) {
      const jobKey = `cc:${crawl.id}:${dom.id}`;
      const checkpoint = resume && !dryRun ? await store.getCheckpoint(jobKey) : null;
      if (checkpoint?.cursor === 'DONE') {
        log(`[cc:${crawl.id}:${dom.id}] Already DONE (${checkpoint.rows_indexed} rows), skipping`);
        continue;
      }

      const startBlockIdx = checkpoint?.cursor ? Number(checkpoint.cursor) || 0 : 0;
      let totalDomainRows = checkpoint?.rows_indexed || 0;
      let extractedHere = 0;
      let indexedHere = 0;

      let blocks;
      try {
        blocks = await findClusterBlocks(crawl.id, dom.domain);
      } catch (err) {
        summary.errors++;
        log(`[cc:${crawl.id}:${dom.id}] cluster.idx error: ${err.message}`);
        continue;
      }

      if (blocks.length === 0) {
        log(`[cc:${crawl.id}:${dom.id}] 0 CDX blocks found`);
        if (!dryRun) await store.saveCheckpoint(jobKey, 'DONE', totalDomainRows);
        continue;
      }

      log(`[cc:${crawl.id}:${dom.id}] Found ${blocks.length} CDX block(s), starting at #${startBlockIdx}`);
      const surtBase = domainToSurtBase(dom.domain);
      const seenUrls = new Set();
      const batch = [];
      let reachedCap = false;

      const blockLimit = maxBlocks > 0 ? Math.min(blocks.length, startBlockIdx + maxBlocks) : blocks.length;

      for (let bi = startBlockIdx; bi < blockLimit; bi++) {
        const blk = blocks[bi];
        const cdxUrl = `${CC_DATA_BASE}/cc-index/collections/${crawl.id}/indexes/${blk.cdxFile}`;
        let cdxResp;
        try {
          cdxResp = await fetchBufferWithRetry(cdxUrl, {
            Range: `bytes=${blk.offset}-${blk.offset + blk.length - 1}`,
          });
        } catch (err) {
          summary.errors++;
          log(`[cc:${crawl.id}:${dom.id}] CDX block #${bi} error: ${err.message}`);
          continue;
        }
        if (!cdxResp.buffer) continue;

        let records;
        try {
          records = parseCdxBlock(cdxResp.buffer, surtBase);
        } catch (err) {
          summary.errors++;
          log(`[cc:${crawl.id}:${dom.id}] CDX gunzip/parse error on #${bi}: ${err.message}`);
          continue;
        }

        summary.cdxMatched += records.length;

        for (const rec of records) {
          if (maxArticles > 0 && extractedHere >= maxArticles) {
            reachedCap = true;
            break;
          }
          if (seenUrls.has(rec.url)) continue;
          seenUrls.add(rec.url);

          const warcUrl = `${CC_DATA_BASE}/${rec.filename}`;
          let warcResp;
          try {
            warcResp = await fetchBufferWithRetry(warcUrl, {
              Range: `bytes=${rec.offset}-${rec.offset + rec.length - 1}`,
            });
          } catch (err) {
            summary.errors++;
            continue;
          }
          if (!warcResp.buffer) continue;

          let html;
          try {
            const raw = gunzipSync(warcResp.buffer);
            html = extractHtmlFromWarcOrArc(raw);
          } catch {
            continue;
          }
          if (!html || html.length < 200) continue;

          const extracted = extractArticleFromHtml(html, rec.url, rec.timestamp);
          if (!extracted) continue;
          if (extracted.year < fromYear || extracted.year > toYear) {
            summary.skippedOutOfRange++;
            continue;
          }

          batch.push({
            url: rec.url,
            source_id: dom.id,
            source_name: dom.name,
            title: extracted.title,
            title_folded: extracted.titleFolded,
            snippet: extracted.snippet,
            body_folded: extracted.bodyFolded,
            author: extracted.author,
            published_at: extracted.publishedAt,
            year: extracted.year,
            origin: 'commoncrawl',
            wayback_url: '',
          });
          extractedHere++;
          summary.articlesExtracted++;

          if (batch.length >= 50) {
            if (!dryRun) {
              const written = await store.upsertArticles(batch.splice(0, batch.length), { batchSize: 50 });
              indexedHere += written;
              totalDomainRows += written;
              summary.articlesIndexed += written;
            } else {
              batch.length = 0;
            }
          }

          if (delayMs > 0) await sleep(delayMs);
        }

        if (batch.length > 0) {
          if (!dryRun) {
            const written = await store.upsertArticles(batch.splice(0, batch.length), { batchSize: 50 });
            indexedHere += written;
            totalDomainRows += written;
            summary.articlesIndexed += written;
          } else {
            batch.length = 0;
          }
        }

        if (!dryRun) {
          const nextCursor = !reachedCap && bi + 1 >= blocks.length ? 'DONE' : String(bi + 1);
          await store.saveCheckpoint(jobKey, nextCursor, totalDomainRows);
        }

        if (reachedCap) break;
      }

      summary.domainsProcessed++;
      summary.details.push({
        crawl: crawl.id,
        domain: dom.domain,
        extracted: extractedHere,
        indexed: dryRun ? 0 : indexedHere,
      });
      log(`[cc:${crawl.id}:${dom.id}] Done: extracted=${extractedHere}, indexed=${dryRun ? '0 (dry-run)' : indexedHere}`);
    }
    summary.crawlsProcessed++;
  }

  return summary;
}
