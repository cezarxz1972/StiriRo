// Reads title, publication date and text from the 2008-2017 pages kept by Common Crawl.
//
// Those pages rarely carry JSON-LD or article:published_time, so the date is read from what
// the reader saw: a labelled date ("Data publicarii: ...") or the date printed beside the headline.
// A page whose own date cannot be found gives null. The day it was crawled is never used as a
// publication date, because it can be years later.
// Zero native or external dependencies (Node 20+ ESM).

import { decodeEntities, foldRo, makeSnippet, stripHtml, truncateBody } from './text.mjs';

const MONTHS = {
  ian: 1, ianuarie: 1, jan: 1, feb: 2, februarie: 2, mar: 3, martie: 3, apr: 4, aprilie: 4, mai: 5, may: 5,
  iun: 6, iunie: 6, jun: 6, iul: 7, iulie: 7, jul: 7, aug: 8, august: 8, sep: 9, sept: 9, septembrie: 9,
  oct: 10, octombrie: 10, noi: 11, nov: 11, noiembrie: 11, dec: 12, decembrie: 12,
  january: 1, february: 2, march: 3, april: 4, june: 6, july: 7, september: 9, october: 10, november: 11, december: 12,
};
const MONTH_RE = Object.keys(MONTHS).sort((a, b) => b.length - a.length).join('|');
const TIME_RE = '(?:[\\s,|\\-–—]*(?:la\\s+)?(?:ora\\s*)?(\\d{1,2}):(\\d{2})(?::\\d{2})?)?';
const WORD_DATE = new RegExp(`\\b(\\d{1,2})[\\s.\\-]+(${MONTH_RE})\\b[.,]?[\\s\\-]*((?:19|20)\\d{2})\\b${TIME_RE}`, 'i');
const NUM_DATE = new RegExp(`\\b(\\d{1,2})[./-](\\d{1,2})[./-]((?:19|20)\\d{2})\\b${TIME_RE}`);

const PUBLISHED_LABEL = /(data\s+publicarii|publicat(?:\s+(?:la|pe|in))?|postat(?:\s+(?:la|pe|in))?|adaugat)\s*:?\s*(?:(?:luni|marti|miercuri|joi|vineri|sambata|duminica)\s*,?)?\s*$/;
const UPDATED_LABEL = /(actualizat|update|updated|ultimul\s+update|ultima\s+actualizare|modificat)\b[^0-9]*$/;
const WEEKDAY = /^(luni|marti|miercuri|joi|vineri|sambata|duminica)\b/;
const COMMENT_HINT = /comment|coment|forum|records_|reply|disqus/i;
const HEADING = /^h[1-4]$/;
const BLOCK = /^(address|article|aside|blockquote|body|br|center|dd|div|dl|dt|figcaption|figure|footer|form|h[1-6]|header|hr|li|main|nav|ol|p|section|table|tbody|td|th|tr|ul)$/;
const SITE_NAME = /^(stirile\s*pro\s*tv|stirileprotv(\.ro)?|adevarul(\.ro)?|digi\s*24(\.ro)?|ziare(\.com)?|zf(\.ro)?|ziarul\s+financiar|antena\s*[13](\.ro)?|a1(\.ro)?|jurnalul(\s+national)?(\.ro)?|realitatea\s*(\.net|tv)?|evz(\.ro)?|evenimentul\s+zilei|libertatea(\.ro)?|romania\s+libera(\s*:\s*editia\s+online)?|wall-street(\.ro)?|capital(\.ro)?|cotidianul(\.ro)?|profit(\.ro)?|observator(\.tv)?|pro\s*tv)$/;

/** Hours Bucharest is ahead of UTC on that day (EU rule: last Sunday of March to October). */
function bucharestOffset(y, mo, d) {
  const lastSunday = (month) => 31 - new Date(Date.UTC(y, month - 1, 31)).getUTCDay();
  const day = mo * 100 + d;
  return day >= 300 + lastSunday(3) && day < 1000 + lastSunday(10) ? 3 : 2;
}

function makeDate(y, mo, d, h, mi) {
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  const hasTime = h !== undefined && h <= 23 && mi <= 59;
  const t = hasTime ? Date.UTC(y, mo - 1, d, h - bucharestOffset(y, mo, d), mi) : Date.UTC(y, mo - 1, d, 12);
  if (new Date(Date.UTC(y, mo - 1, d)).getUTCDate() !== d) return null;
  // `year` follows the day printed on the page, also in the first hours of January 1.
  return { iso: new Date(t).toISOString().replace(/\.\d{3}Z$/, 'Z'), year: y, time: t };
}

/** First printed date in a text, with where it starts and ends. */
export function findPrintedDate(text) {
  const s = String(text || '');
  let best = null;
  for (const [re, named] of [[WORD_DATE, true], [NUM_DATE, false]]) {
    const m = re.exec(s);
    if (!m || (best && m.index >= best.index)) continue;
    const mo = named ? MONTHS[m[2].toLowerCase()] : Number(m[2]);
    const date = makeDate(Number(m[3]), mo, Number(m[1]),
      m[4] === undefined ? undefined : Number(m[4]), m[5] === undefined ? undefined : Number(m[5]));
    if (date) best = { ...date, index: m.index, end: m.index + m[0].length };
  }
  return best;
}

/** Machine-written dates: ISO 8601, with or without a zone. No zone means Bucharest time. */
function parseMachineDate(raw) {
  const s = String(raw || '').trim().replace(/-\+/, '+');
  const m = /^(\d{4})-(\d{2})-(\d{2})(?:[T\s]+(\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?\s*(Z|[+-]\d{2}:?\d{2})?)?$/i.exec(s);
  if (!m) return findPrintedDate(s);
  const date = makeDate(+m[1], +m[2], +m[3], m[4] && +m[4], m[5] && +m[5]);
  if (!date || !m[6]) return date;
  const zone = /^z$/i.test(m[6]) ? 0 : (m[6][0] === '-' ? -1 : 1) * (+m[6].slice(1, 3) * 60 + +m[6].slice(-2));
  const t = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]) - zone * 60000;
  return { iso: new Date(t).toISOString().replace(/\.\d{3}Z$/, 'Z'), year: +m[1], time: t };
}

function crawlTime(ts) {
  const m = /^(\d{4})(\d{2})(\d{2})(\d{2})?(\d{2})?/.exec(String(ts || ''));
  return m ? Date.UTC(+m[1], +m[2] - 1, +m[3], +(m[4] || 23), +(m[5] || 59)) : Infinity;
}

function attr(tag, name) {
  const m = new RegExp(`\\b${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i').exec(tag);
  return m ? decodeEntities(m[1] ?? m[2] ?? m[3] ?? '').trim() : '';
}

function parseAgo(text, crawled) {
  const m = /^acum\s+(?:(\d+)\s+ani?\b)?\s*(?:(\d+)\s+lun[ai]\b)?\s*(?:(\d+)\s+(?:zile|zi)\b)?\s*(?:(\d+)\s+(?:ore|ora)\b)?[^a-z]*(?:minute?)?$/.exec(foldRo(text));
  if (!m || !(m[1] || m[2] || m[3] || m[4])) return null;
  const t = new Date(crawled - (+(m[4] || 0) * 3600 + +(m[3] || 0) * 86400) * 1000);
  t.setUTCMonth(t.getUTCMonth() - +(m[2] || 0) - 12 * +(m[1] || 0));
  return makeDate(t.getUTCFullYear(), t.getUTCMonth() + 1, t.getUTCDate());
}

/** Visible text in page order; each piece knows its tag, class and whether it is a link. */
function readChunks(html) {
  const start = html.search(/<body\b/i);
  const src = (start === -1 ? html : html.slice(start))
    .replace(/<!--[\s\S]*?-->/g, ' ')
    .replace(/<(script|style|noscript|svg|iframe|object|select|textarea)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, ' ');
  const chunks = [];
  const re = /<(\/?)([a-z][a-z0-9]*)\b((?:[^>"']|"[^"]*"|'[^']*')*)>|([^<]+)|</gi;
  let m;
  let block = 0;
  let link = false;
  let heading = '';
  let tag = '';
  let cls = '';
  while ((m = re.exec(src)) !== null) {
    if (m[4] !== undefined) {
      const text = decodeEntities(m[4]).replace(/\s+/g, ' ').trim();
      if (text) chunks.push({ text, block, link, heading, tag, cls });
      continue;
    }
    if (!m[2]) continue;
    const name = m[2].toLowerCase();
    const closing = m[1] === '/';
    if (BLOCK.test(name)) block++;
    if (name === 'a') link = !closing;
    if (HEADING.test(name)) heading = closing ? '' : name;
    if (!closing) {
      tag = name;
      cls = `${attr(m[3], 'class')} ${attr(m[3], 'id')}`;
    }
  }
  return chunks;
}

/** Same pieces joined per block, so a headline split by <b> or <br> stays readable. */
function groupBlocks(chunks) {
  const blocks = [];
  for (let i = 0; i < chunks.length; i++) {
    const c = chunks[i];
    let b = blocks[blocks.length - 1];
    if (!b || b.id !== c.block) {
      b = { id: c.block, text: '', linkChars: 0, heading: c.heading, cls: c.cls, first: i, last: i };
      blocks.push(b);
    }
    b.text += (b.text ? ' ' : '') + c.text;
    if (c.link) b.linkChars += c.text.length;
    b.last = i;
  }
  return blocks;
}

function words(text) {
  return new Set(foldRo(text).split(/[^a-z0-9]+/).filter((w) => w.length > 2));
}

function overlap(of, within) {
  if (of.size === 0) return 0;
  let n = 0;
  for (const w of of) if (within.has(w)) n++;
  return n / of.size;
}

function cleanTitle(raw) {
  const parts = stripHtml(raw).split(/\s+(?:\||--|[-–—»])\s+/).map((p) => p.trim()).filter(Boolean);
  while (parts.length > 1 && SITE_NAME.test(foldRo(parts[parts.length - 1]))) parts.pop();
  while (parts.length > 1 && SITE_NAME.test(foldRo(parts[0]))) parts.shift();
  const title = parts.length === 1 ? parts[0] : trimSite(stripHtml(raw));
  return SITE_NAME.test(foldRo(title)) ? '' : title;
}

/** Drops the site's name from both ends but keeps the separators inside the headline. */
function trimSite(text) {
  let s = text;
  for (;;) {
    const tail = /^(.*)\s+(?:\||--|[-–—»])\s+(.+?)$/.exec(s);
    const head = /^(.+?)\s+(?:\||--|[-–—»])\s+(.*)$/.exec(s);
    if (tail && SITE_NAME.test(foldRo(tail[2]))) s = tail[1];
    else if (head && SITE_NAME.test(foldRo(head[1]))) s = head[2];
    else return s.trim();
  }
}

function slugWords(url) {
  let path = '';
  try {
    path = decodeURIComponent(new URL(url).pathname.replace(/\+/g, ' '));
  } catch {
    return new Set();
  }
  const segs = path.replace(/\.html?$/i, '').split('/').filter(Boolean);
  const best = segs.reduce((a, b) => (words(b).size > words(a).size ? b : a), '');
  return new Set([...words(best.replace(/_/g, ' '))].filter((w) => !/^\d+$/.test(w) && !/^[0-9a-f]{20,}$/.test(w)));
}

function readMeta(html) {
  const meta = new Map();
  for (const m of html.matchAll(/<(?:meta|time|span|div)\b[^>]*>/gi)) {
    const tag = m[0];
    const isMeta = /^<meta/i.test(tag);
    const keys = isMeta ? ['property', 'name', 'itemprop'] : ['itemprop'];
    for (const k of keys) {
      const key = attr(tag, k).toLowerCase();
      const value = key && (attr(tag, 'content') || attr(tag, 'datetime'));
      if (value && !meta.has(key)) meta.set(key, value);
    }
  }
  return meta;
}

function readJsonLd(html) {
  const out = {};
  const visit = (node) => {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) return node.forEach(visit);
    if (node['@graph']) visit(node['@graph']);
    const types = [].concat(node['@type'] || []).join(' ');
    if (!/Article|BlogPosting|Reportage/i.test(types)) return;
    out.title ||= typeof node.headline === 'string' ? stripHtml(node.headline) : '';
    out.date ||= typeof node.datePublished === 'string' ? node.datePublished : '';
    out.body ||= typeof node.articleBody === 'string' ? stripHtml(node.articleBody) : '';
    const author = [].concat(node.author || []).map((a) => (typeof a === 'string' ? a : a?.name)).filter((a) => typeof a === 'string');
    out.author ||= decodeEntities(author.join(', '));
  };
  for (const m of html.matchAll(/<script\b[^>]*application\/ld\+json[^>]*>([\s\S]*?)<\/script>/gi)) {
    try {
      visit(JSON.parse(m[1].replace(/[\u0000-\u001F]+/g, ' ')));
    } catch {
      // A broken block says nothing; the page's own text still counts.
    }
  }
  return out;
}

/** True when a piece of text is a byline date, not a sentence that mentions a day. */
function isDateLine(text, date) {
  const rest = foldRo(text.slice(0, date.index) + ' ' + text.slice(date.end))
    .replace(/\b(luni|marti|miercuri|joi|vineri|sambata|duminica|monday|tuesday|wednesday|thursday|friday|saturday|sunday|lun|mie|vin|sam|dum|ora|publicat|postat|data|publicarii|adaugat|pe|la|in|de|stire|actualizata|ian\w*|feb\w*|mar\w*|apr\w*|mai|iun\w*|iul\w*|aug\w*|sep\w*|oct\w*|noi\w*|dec\w*)\b/g, '')
    .replace(/[^a-z]+/g, '');
  return rest.length <= 22;
}

function pickDate({ html, url, chunks, anchor, meta, ld, crawled }) {
  const DAY = 86400000;
  const ok = (d) => d && d.year >= 1995 && d.time <= crawled + DAY ? d : null;
  const sameDay = (d) => Math.abs(d.time - crawled) < DAY;

  let d = ok(parseMachineDate(ld.date));
  if (d) return d;
  for (const key of ['article:published_time', 'og:published_time', 'datepublished', 'publish-date', 'publishdate', 'pubdate', 'dc.date.issued', 'sailthru.date', 'cxenseparse:recs:publishtime']) {
    d = meta.has(key) && ok(parseMachineDate(meta.get(key)));
    if (d) return d;
  }

  const dated = [];
  for (let i = 0; i < chunks.length; i++) {
    const c = chunks[i];
    const found = ok(findPrintedDate(c.text));
    if (!found) continue;
    const before = foldRo(`${i > 0 && chunks[i - 1].text.length < 40 ? chunks[i - 1].text : ''} ${c.text.slice(0, found.index)}`);
    dated.push({
      i, date: found,
      published: PUBLISHED_LABEL.test(before),
      updated: UPDATED_LABEL.test(before),
      line: isDateLine(c.text, found),
      comment: COMMENT_HINT.test(c.cls) || (i > 0 && COMMENT_HINT.test(chunks[i - 1].cls)),
    });
  }

  const from = anchor ? anchor.first : 0;
  const labelled = dated.find((x) => x.published && !x.updated && x.i >= from)
    || dated.find((x) => x.published && !x.updated && x.line && !x.comment);
  // Digi24 kept the story's own date on the element that holds it.
  const owner = /\bdata-owner="[^"]*"\s+data-date="([^"]+)"/i.exec(html);
  d = owner && ok(findPrintedDate(owner[1]));
  if (d) return d;
  if (labelled) return labelled.date;

  // Jurnalul, România Liberă and A1 ended the description with the day.
  const posted = /postat pe\s+(.{6,24})$/i.exec(meta.get('description') || '');
  d = posted && ok(findPrintedDate(posted[1]));
  if (d) return d;

  let update = null;
  if (anchor) {
    let prose = 0;
    let all = 0;
    let next = 0;
    while (next < dated.length && dated[next].i <= anchor.first) next++;
    for (let i = anchor.first; i < chunks.length && prose <= 6000 && all <= 9000; i++) {
      const near = prose <= 700 && all <= 1800;
      if (next < dated.length && dated[next].i === i) {
        const x = dated[next++];
        // Wall-Street.ro links the date under the headline; Ziare.com prints it after a long first paragraph.
        const beside = !chunks[i].link || i <= anchor.last + 4;
        if (x.line && beside && !x.comment && (near || WEEKDAY.test(foldRo(chunks[i].text)))) {
          if (!x.updated) return x.date;
          update ??= x.date;
        }
      }
      if (i <= anchor.last) continue;
      all += chunks[i].text.length;
      if (!chunks[i].link) prose += chunks[i].text.length;
    }
    let chars = 0;
    for (let i = anchor.first - 1; i >= 0 && chars <= 160; i--) {
      const x = dated.find((y) => y.i === i);
      // A date above the headline equal to the crawl day is the site's calendar.
      if (x && x.line && !x.updated && !sameDay(x.date)) return x.date;
      chars += chunks[i].text.length;
    }
  }

  // Știrile ProTV, 2011-2013: "acum 1 an 9 zile", counted from the day of the copy.
  if (anchor && Number.isFinite(crawled)) {
    const ago = chunks.slice(anchor.first, anchor.first + 30).map((c) => parseAgo(c.text, crawled)).find(Boolean);
    if (ok(ago)) return ago;
  }

  const path = /\/(20\d\d)\/(\d\d)\/(\d\d)(?:\/|$)/.exec(url) || /[/_-](20\d\d)-(\d\d)-(\d\d)(?=[/_.?-]|$)/.exec(url);
  d = path && ok(makeDate(+path[1], +path[2], +path[3]));
  if (d) return d;
  const us = /\/(\d\d)-(\d\d)-(20\d\d)\//.exec(url); // ziare.com, 2008-2009: month first
  d = us && ok(makeDate(+us[3], +us[1], +us[2]));
  return d || update;
}

function pickBody(blocks, anchor, chunks) {
  const out = [];
  let kept = 0;
  let noise = 0;
  const startAt = anchor ? blocks.indexOf(anchor) + 1 : 0;
  for (let i = startAt; i < blocks.length; i++) {
    const b = blocks[i];
    if (COMMENT_HINT.test(b.cls) && kept > 0 && b.text.length > 30) break;
    const folded = b.text.length < 60 ? foldRo(b.text) : '';
    if (kept > 200 && /^(comentarii|comentariile|adauga (un )?comentariu|articole (similare|asemanatoare|recomandate)|stiri similare|cele mai (citite|noi|comentate)|citeste (si|mai multe despre)|prima pagina pe scurt|ultimele stiri)\b/.test(folded)) break;
    const prose = b.text.length - b.linkChars;
    if (b.text.length >= 50 && !b.heading && prose / b.text.length >= 0.6) {
      out.push(b.text);
      kept += b.text.length;
      noise = 0;
    } else {
      noise += b.text.length;
      if (kept > 400 && noise > 500) break;
    }
  }
  return out.join(' ');
}

/**
 * Title, date and text of an archived article page, or null (with `why`) when the page is a list,
 * a comment page, or does not show when the story was published.
 */
export function readOldPage(html, url, crawledAt, onSkip = () => {}) {
  const src = String(html || '');
  const crawled = crawlTime(crawledAt);
  const meta = readMeta(src);
  const ld = readJsonLd(src);
  const chunks = readChunks(src);
  const blocks = groupBlocks(chunks);
  const slug = slugWords(url);

  const titleTag = cleanTitle(/<title\b[^>]*>([\s\S]*?)<\/title>/i.exec(src)?.[1] || '');
  const given = [cleanTitle(ld.title || ''), cleanTitle(meta.get('og:title') || ''), titleTag].filter(Boolean);
  const headings = blocks.filter((b) => b.heading && b.text.length >= 8 && !SITE_NAME.test(foldRo(b.text)));

  // The headline on the page is the heading closest to the address and to the page's own title.
  const closeness = (text, bySlug) => {
    const w = words(text);
    return Math.max(bySlug ? overlap(slug, w) * 0.95 : 0, ...given.map((g) => Math.min(overlap(words(g), w), overlap(w, words(g)))));
  };
  const pick = (list, bySlug) => list.reduce((best, b) => {
    const score = closeness(b.text, bySlug);
    return score > (best?.score ?? 0.55) ? { b, score } : best;
  }, null)?.b;
  const anchor = pick(headings, true) || pick(blocks.filter((b) => b.text.length >= 12 && b.text.length <= 260), given.length === 0) || null;

  let title = given.find((g) => overlap(slug, words(g)) >= 0.5) || '';
  if (anchor && overlap(slug, words(anchor.text)) >= 0.5) title = cleanTitle(anchor.text) || title;
  title = (title || given[0] || (anchor ? cleanTitle(anchor.text) : '')).replace(/\s+/g, ' ').trim();
  if (title.length < 8) {
    onSkip('title');
    return null;
  }

  const date = pickDate({ html: src, url, chunks, anchor, meta, ld, crawled });
  if (!date) {
    onSkip('date');
    return null;
  }

  const body = (ld.body || '').length >= 120 ? ld.body : pickBody(blocks, anchor, chunks);
  const description = stripHtml(ld.body ? '' : meta.get('og:description') || meta.get('description') || '')
    .replace(/[.\s]*Postat pe\s+.{6,24}$/i, '');
  const useful = description.length >= 40 && overlap(words(description), words(`${title} ${body}`)) >= 0.5;
  const snippet = makeSnippet(useful ? description : body, 280);
  if (body.length < 80 && !useful) {
    onSkip('text');
    return null;
  }

  return {
    title: title.slice(0, 300),
    titleFolded: foldRo(title.slice(0, 300)),
    snippet,
    bodyFolded: truncateBody(foldRo(body || description)),
    author: (ld.author || '').slice(0, 120),
    publishedAt: date.iso,
    year: date.year,
  };
}
