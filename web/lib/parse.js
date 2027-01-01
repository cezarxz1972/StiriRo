// Feed and listing parsing, ported from StiriCore/Parsing and Search/ArchiveSearchProvider.
import { articleLinkPattern, SOURCES } from './sources.js';
import { canonical, slug as slugOf, plainText, normalize, decodeEntities, normalizeAuthor, bestAuthor, resolveURL } from './text.js';
import { parseFeedDate, parseRomanianDate, bucharestOffset } from './dates.js';

// ---------- RSS ----------

function tagText(xml, name) {
  const re = new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`, 'i');
  const m = xml.match(re);
  if (!m) return '';
  let value = m[1].trim();
  const cdata = [...value.matchAll(/<!\[CDATA\[([\s\S]*?)\]\]>/g)];
  if (cdata.length) {
    value = value.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1');
    return value.trim();
  }
  return decodeEntities(value).trim();
}

function attr(tag, name) {
  const m = tag.match(new RegExp(`\\s${name}\\s*=\\s*"([^"]*)"`, 'i')) ?? tag.match(new RegExp(`\\s${name}\\s*=\\s*'([^']*)'`, 'i'));
  return m ? decodeEntities(m[1]) : null;
}

/** RSS 2.0 items: title, link, guid, description, contentEncoded, pubDate, category, author, imageURL. */
export function parseRSS(xml) {
  const items = [];
  for (const m of String(xml).matchAll(/<item[\s>][\s\S]*?<\/item>/gi)) {
    const block = m[0];
    let imageURL = null;
    for (const t of block.matchAll(/<enclosure\b[^>]*>/gi)) {
      const type = (attr(t[0], 'type') ?? 'image/').toLowerCase();
      if (type.startsWith('image') && attr(t[0], 'url')) { imageURL = attr(t[0], 'url'); break; }
    }
    if (!imageURL) {
      const media = block.match(/<media:(?:content|thumbnail)\b[^>]*>/i);
      if (media) imageURL = attr(media[0], 'url');
    }
    let author = tagText(block, 'dc:creator');
    if (!author) {
      const raw = tagText(block, 'author');
      const paren = raw.match(/\(([^)]*)\)/);
      author = paren ? paren[1] : raw.includes('@') ? '' : raw;
    }
    items.push({
      title: tagText(block, 'title'),
      link: tagText(block, 'link'),
      guid: tagText(block, 'guid'),
      description: tagText(block, 'description'),
      contentEncoded: tagText(block, 'content:encoded'),
      pubDate: tagText(block, 'pubDate') || tagText(block, 'dc:date'),
      category: tagText(block, 'category'),
      author,
      imageURL,
    });
  }
  return items;
}

// ---------- Classification ----------

export function classify(source, rawCategory, url) {
  const raw = normalize(rawCategory ?? '');
  let path = '';
  try { path = new URL(url).pathname.toLowerCase(); } catch { /* ignore */ }
  if (raw.trim()) {
    if (raw.includes('extern') || raw.includes('mapamond') || raw.includes('international')) return 'extern';
    if (raw.includes('politic')) return 'politica';
    if (raw.includes('econom') || raw.includes('financ') || raw.includes('bani')) return 'economie';
    if (raw.includes('sport')) return 'sport';
    if (raw.includes('stiint') || raw.includes('ilikeit') || raw.includes('tech') || raw.includes('it ')) return 'techStiinta';
    if (['actual', 'social', 'eveniment', 'vremea', 'justit', 'sanatat', 'educat'].some((w) => raw.includes(w))) return 'actualitate';
    return 'divers';
  }
  const rules = [
    ['/politica', 'politica'], ['/politic/', 'politica'],
    ['/externe', 'extern'], ['/extern/', 'extern'], ['/international', 'extern'], ['/mapamond', 'extern'],
    ['/economie', 'economie'], ['/economic', 'economie'], ['/financiar', 'economie'],
    ['/sport', 'sport'],
    ['/sci-tech', 'techStiinta'], ['/stiinta', 'techStiinta'], ['/ilikeit', 'techStiinta'], ['/tehnologie', 'techStiinta'],
    ['/actualitate', 'actualitate'], ['/eveniment', 'actualitate'], ['/social', 'actualitate'],
  ];
  const rule = rules.find(([p]) => path.includes(p));
  if (rule) return rule[1];
  if (source === 'digi24' && path.startsWith('/stiri/')) return 'actualitate';
  if (source === 'kanald') return 'divers';
  return source !== 'digi24' ? 'actualitate' : 'divers';
}

export function isNoise(title, rawCategory, url) {
  const t = title.trim();
  if (t.startsWith('(P)') || t.startsWith('P:') || t.startsWith('(Advertorial)')) return true;
  const nt = normalize(t);
  const cat = normalize(rawCategory ?? '');
  let path = '';
  try { path = new URL(url).pathname.toLowerCase(); } catch { /* ignore */ }
  if (['horoscop', 'advertorial', 'zodia ', 'zodiile', 'cod promotional', 'reducere de', 'promotie'].some((w) => nt.includes(w))) return true;
  if (nt.trim().startsWith('comunicat de presa') || path.includes('/comunicate')) return true;
  if (cat.includes('advertorial') || cat.includes('horoscop') || cat.includes('promo')) return true;
  if (path.includes('advertorial') || path.includes('horoscop') || path.includes('/promo')) return true;
  return false;
}

/** Cheap video signal from the title and URL only. */
export function hasVideoHint(url, title) {
  let path = '';
  try { path = new URL(url).pathname.toLowerCase(); } catch { /* ignore */ }
  if (path.includes('/video/')) return true;
  const parts = slugOf(url).split('-');
  if (parts[0] === 'video' || parts.at(-1) === 'video') return true;
  return title.split(/[^\p{L}]+/u).includes('VIDEO');
}

export function makeArticle({ url, title, summary, imageURL, publishedAt, source, rawCategory = null, author = null, updatedAt = null }) {
  return {
    id: canonical(url),
    source,
    title,
    summary,
    url,
    imageURL: imageURL ?? null,
    publishedAt,
    /** The outlet's own last edit (ms), never the publication time. */
    updatedAt,
    category: classify(source, rawCategory, url),
    isNoise: isNoise(title, rawCategory, url),
    author: author ?? null,
    video: hasVideoHint(url, title),
  };
}

/** RSS items → articles (dedup by canonical URL, future dates clamped to now). */
export function articlesFromItems(items, source, now = Date.now()) {
  const seen = new Set();
  const out = [];
  for (const item of items) {
    const link = (item.link || item.guid || '').trim();
    if (!/^https?:/.test(link)) continue;
    const id = canonical(link);
    if (seen.has(id)) continue;
    seen.add(id);
    const title = plainText(item.title);
    if (!title) continue;
    const summary = plainText(item.description || item.contentEncoded);
    const raw = item.category ? plainText(item.category) : null;
    const published = Math.min(parseFeedDate(item.pubDate) ?? now, now);
    out.push(makeArticle({
      url: link, title, summary, source, rawCategory: raw,
      imageURL: item.imageURL ? item.imageURL.replace(/&amp;/g, '&') : null,
      publishedAt: published,
      author: normalizeAuthor(item.author),
    }));
  }
  return out;
}

/**
 * Digi24's feed gives the time of the last edit as `pubDate`; its news sitemap has the real
 * publication times (EditStampedFeed in StiriCore). `dated` is false for a story it does not list.
 */
export function withPublicationTimes(articles, sitemapXML, now = Date.now()) {
  const times = new Map();
  for (const [, block] of String(sitemapXML ?? '').matchAll(/<url>([\s\S]*?)<\/url>/g)) {
    const loc = block.match(/<loc>\s*([^<]+?)\s*<\/loc>/)?.[1];
    const date = parseRomanianDate(block.match(/<news:publication_date>([^<]+)</)?.[1] ?? '')?.date;
    if (loc && date != null) times.set(canonical(loc), date);
  }
  return articles.map((a) => {
    const published = times.get(a.id);
    return published == null ? { ...a, updatedAt: a.publishedAt, dated: false }
      : { ...a, updatedAt: a.publishedAt, publishedAt: Math.min(published, now), dated: true };
  });
}

// ---------- Homepages ----------

/** Where the next card starts: its date is not this card's (CardBoundary in StiriCore). */
const CARD = /<(?:article|li)\b|<div\b[^>]*\bclass="(?:card|col-12|main-article|[^" ]*news-item)[" ]/g;
const ownText = (text) => { const i = text.search(new RegExp(CARD.source)); return i < 0 ? text : text.slice(0, i); };
/** The text just before a link, from where its card opens. */
const leadText = (html, start) => {
  const before = html.slice(Math.max(0, start - 400), start);
  const last = [...before.matchAll(CARD)].at(-1);
  return last ? before.slice(last.index) : before;
};

/** Splits HTML into spans owned by article links (up to the next link to a different article). */
export function articleSpans(html, source) {
  const base = SOURCES[source].home;
  const occ = [];
  for (const m of html.matchAll(articleLinkPattern(source))) {
    const url = resolveURL(m[1], base);
    if (!url) continue;
    const s = slugOf(url);
    if (s.length <= 12) continue;
    occ.push({ url, slug: s, start: m.index });
  }
  const order = [];
  const bySlug = new Map();
  occ.forEach((item, i) => {
    let next = null;
    for (let j = i + 1; j < occ.length; j++) if (occ[j].slug !== item.slug) { next = occ[j]; break; }
    const range = [item.start, next ? next.start : html.length];
    if (!bySlug.has(item.slug)) {
      order.push(item.slug);
      bySlug.set(item.slug, { url: item.url, slug: item.slug, ranges: [] });
    }
    bySlug.get(item.slug).ranges.push(range);
  });
  return order.map((s) => bySlug.get(s));
}

/** Slugs in homepage order (index 0 = lead story). */
export function orderedSlugs(html, source, limit = 40) {
  const seen = new Set();
  const out = [];
  for (const m of html.matchAll(articleLinkPattern(source))) {
    const url = resolveURL(m[1], SOURCES[source].home);
    if (!url) continue;
    const s = slugOf(url);
    if (s.length <= 12 || seen.has(s)) continue;
    seen.add(s);
    out.push(s);
    if (out.length === limit) break;
  }
  return out;
}

function imgAttr(tag, name) {
  const i = tag.indexOf(` ${name}="`);
  if (i < 0) return null;
  const rest = tag.slice(i + name.length + 3);
  const end = rest.indexOf('"');
  return end < 0 ? null : rest.slice(0, end);
}

const isIcon = (v) => {
  const l = v.toLowerCase();
  return l.includes('logo') || l.endsWith('.svg') || l.includes('favicon') || l.includes('avatar');
};

function firstImage(text) {
  for (const m of text.matchAll(/<img\b[^>]*>/g)) {
    for (const a of ['data-src', 'data-lazy-src', 'src']) {
      const v = imgAttr(m[0], a);
      if (v && (v.startsWith('http') || v.startsWith('/')) && !v.startsWith('data:') && !isIcon(v)) return v;
    }
  }
  return null;
}

function lastBackgroundImage(text) {
  const all = [...text.matchAll(/background-image:\s*url\(['"]?([^'")]+)['"]?\)/g)];
  return all.length ? all.at(-1)[1] : null;
}

function upscaleWordPress(url) {
  try {
    const u = new URL(url);
    const w = parseInt(u.searchParams.get('w') ?? '', 10);
    if (!u.pathname.includes('/wp-content/uploads/') || !(w < 600)) return url;
    u.search = '?w=1024';
    return u.href;
  } catch {
    return url;
  }
}

/** slug → thumbnail URL shown next to the article on the homepage. */
export function homepageImages(html, source, spans = articleSpans(html, source)) {
  const out = {};
  for (const a of spans) {
    for (const [start, end] of a.ranges) {
      const before = html.slice(Math.max(0, start - 900), start);
      const image = firstImage(html.slice(start, end)) ?? lastBackgroundImage(before);
      const url = image && resolveURL(image, SOURCES[source].home);
      if (!url) continue;
      out[a.slug] = upscaleWordPress(url);
      break;
    }
  }
  return out;
}

/** Longest anchor text per absolute URL, with its position. */
export function anchorTitles(html, source) {
  const out = new Map();
  for (const m of html.matchAll(/<a\b[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/g)) {
    const url = resolveURL(m[1], SOURCES[source].home);
    if (!url) continue;
    const text = plainText(m[2]);
    if (!text || text.length <= (out.get(url)?.text.length ?? 0)) continue;
    out.set(url, { text, location: m.index });
  }
  return out;
}

function firstParagraph(text) {
  const m = text.match(/<p\b[^>]*>([\s\S]*?)<\/p>/);
  if (!m) return null;
  const plain = plainText(m[1]);
  return plain.length >= 30 ? plain : null;
}

function romaniaOffsetString(ms = Date.now()) {
  const off = bucharestOffset(ms);
  const sign = off < 0 ? '-' : '+';
  const a = Math.abs(off);
  return `${sign}${String(Math.floor(a / 60)).padStart(2, '0')}:${String(a % 60).padStart(2, '0')}`;
}

function stampDate(text) {
  const m = text.match(/(\d{2})-(\d{2})-(\d{4})\s+(\d{2}):(\d{2})/);
  return m ? `${m[3]}-${m[2]}-${m[1]}T${m[4]}:${m[5]}:00${romaniaOffsetString()}` : null;
}

export function urlDate(url) {
  const m = url.match(/\/(\d{4})\/(\d{2})\/(\d{2})\//);
  return m ? `${m[1]}-${m[2]}-${m[3]}T12:00:00${romaniaOffsetString()}` : null;
}

/** Feed items built from a homepage (Agerpres). */
export function homepageItems(html, source) {
  const spans = articleSpans(html, source);
  const images = homepageImages(html, source, spans);
  const titles = anchorTitles(html, source);
  const items = [];
  for (const a of spans) {
    const t = titles.get(a.url);
    if (!t || t.text.length < 15) continue;
    const owning = a.ranges.filter(([s, e]) => t.location >= s && t.location < e);
    const texts = (owning.length ? owning : a.ranges).map(([s, e]) => html.slice(s, e));
    let pathSection = '';
    try { pathSection = new URL(a.url).pathname.split('/').filter(Boolean)[0] ?? ''; } catch { /* ignore */ }
    items.push({
      title: t.text,
      link: a.url,
      guid: a.url,
      description: texts.map(firstParagraph).find(Boolean) ?? '',
      imageURL: images[a.slug] ?? null,
      pubDate: (owning.length ? owning : a.ranges).map(([s, e]) => stampDate(ownText(html.slice(s, e))) ?? stampDate(leadText(html, s))).find(Boolean) ?? urlDate(a.url) ?? '',
      category: pathSection,
      author: '',
    });
  }
  return items;
}

// ---------- Listing pages (search results, "ultimele știri") ----------

function listingDate(text) {
  let m = text.match(/<time\b[^>]*datetime="([^"]+)"/i);
  if (m) { const p = parseRomanianDate(m[1]); if (p) return p; }
  for (const d of text.matchAll(/data-(?:date|time|published)="([^"]+)"/gi)) {
    const p = parseRomanianDate(d[1]);
    if (p) return p;
  }
  const visible = plainText(text.slice(0, 6000));
  m = visible.match(/\d{1,2}[.\-/]\d{1,2}[.\-/]\d{4}(?:[^\d]{1,12}?\d{1,2}:\d{2}(?::\d{2})?)?/);
  if (m) return parseRomanianDate(m[0]);
  m = visible.match(/\d{1,2}\s+(?:ianuarie|februarie|martie|aprilie|mai|iunie|iulie|august|septembrie|octombrie|noiembrie|decembrie)\s+\d{4}(?:[^\d]{1,8}\d{1,2}:\d{2})?/i);
  return m ? parseRomanianDate(m[0]) : null;
}

function listingByline(text) {
  const m = text.match(/<(?:span|div|p|a)\b[^>]*class="[^"]*(?:author|autor|byline)[^"]*"[^>]*>([\s\S]*?)<\/(?:span|div|p|a)>/i);
  return m ? normalizeAuthor(m[1]) : null;
}

/** Listing page → [{ url, title, summary, imageURL, author, published }] */
export function listingItems(html, source) {
  const spans = articleSpans(html, source);
  const titles = anchorTitles(html, source);
  const images = homepageImages(html, source, spans);
  const out = [];
  const seen = new Set();
  for (const a of spans) {
    const t = titles.get(a.url);
    if (!t || t.text.length < 15) continue;
    const id = canonical(a.url);
    if (seen.has(id)) continue;
    seen.add(id);
    const ranges = a.ranges.slice(0, 2);
    const own = ranges.map(([s, e]) => html.slice(s, e));
    const dates = own.map(ownText);
    const wide = ranges.map(([s], i) => leadText(html, s) + dates[i].slice(0, 2500));
    const fromURL = urlDate(a.url);
    // "15:15 - <a href=…/2026/12/24/…>" (Agerpres lists): the hour before the link, on the URL's day.
    const clock = fromURL && a.ranges.map(([s]) => html.slice(Math.max(0, s - 40), s).match(/>\s*(\d{2}:\d{2})\s*-\s*<a\s+$/)?.[1]).find(Boolean);
    out.push({
      url: a.url,
      title: t.text,
      summary: own.map(firstParagraph).find(Boolean) ?? '',
      imageURL: images[a.slug] ?? null,
      author: own.map(listingByline).find(Boolean) ?? null,
      published: dates.map(listingDate).find(Boolean) ?? wide.map(listingDate).find(Boolean) ?? (fromURL ? parseRomanianDate(clock ? `${fromURL}T${clock}` : fromURL) : null),
    });
  }
  return out;
}

export function articlesFromListing(items, source, now = Date.now()) {
  return items.map((i) => makeArticle({
    url: i.url, title: i.title, summary: i.summary, imageURL: i.imageURL, source,
    publishedAt: Math.min(i.published?.date ?? now, now), author: i.author,
  }));
}

// ---------- WordPress REST (HotNews) ----------

function nameFrom(value) {
  if (typeof value === 'string') return value;
  if (Array.isArray(value)) {
    const names = value.map(nameFrom).filter(Boolean);
    return names.length ? names.join(', ') : null;
  }
  if (value && typeof value === 'object') return value.name ?? null;
  return null;
}

export function wordpressArticles(json, source, now = Date.now()) {
  if (!Array.isArray(json)) return [];
  return json.flatMap((post) => {
    const link = post?.link;
    const title = plainText(post?.title?.rendered ?? '');
    if (!link || !title) return [];
    const summary = plainText(post?.excerpt?.rendered ?? '');
    // Posts HotNews moved in 2024 carry the Romanian time in `date_gmt` too.
    const isGMT = post.date_gmt && !(source === 'hotnews' && post.date_gmt === post.date);
    let published = isGMT ? parseRomanianDate(post.date_gmt + 'Z')?.date : null;
    published ??= parseRomanianDate(post.date ?? '')?.date ?? now;
    const meta = post?.parsely?.meta ?? {};
    const author = bestAuthor([nameFrom(meta.author), nameFrom(meta.creator), post?.yoast_head_json?.author]);
    return [makeArticle({
      url: link, title, summary, source, author,
      imageURL: post.jetpack_featured_media_url || null,
      publishedAt: Math.min(published, now),
      updatedAt: post.modified_gmt ? parseRomanianDate(post.modified_gmt + 'Z')?.date ?? null : null,
    })];
  });
}
