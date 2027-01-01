// Ad-free article extraction, ported from StiriCore/Extraction (rules, JSON-LD, readability fallback, video, authors).
import * as cheerio from 'cheerio';
import { archiveSourceOf, sourceOf } from './sources.js';
import { normalize, collapseWhitespace, plainText, bestAuthor, decodeEntities } from './text.js';

const RULES = {
  digi24: {
    lead: ['.article-intro', '.data-app-meta-article > p:first-of-type'],
    body: ['.entry.data-app-meta-article', 'article .entry', '.article-content'],
    author: ['.author-meta a', '.article-author', '[rel=author]'],
    remove: ['.article-related', '.related-news', '.entry-video', '.video-player', '.gallery-slider'],
  },
  protv: {
    lead: ['.article-content__lead'],
    body: ['.article-content__text', '.article-text'],
    author: ['.article-author', 'a[href*="/autor/"]'],
    remove: ['.ai-summary', '.article-summary', '.brands-section', '.suggested-articles', '.main-videoplayer-container'],
  },
  observator: {
    lead: ['.header-cnt > p', 'article.cnt > p'],
    body: ['article.cnt', '.center-cnt'],
    author: ['.article-autor a', '.headline-link'],
    remove: ['.lista-linkuri-in-article', '.linkuri-in-article', '.small-news', '.share-nav', '.space-all',
      '.header-cnt', '.headline-author', '[class*=autor-item]', '[class*=autor-info]'],
  },
  agerpres: {
    lead: [],
    body: ['.mx-auto.pt-3', 'article .mx-auto'],
    author: ['.article-author', '[rel=author]'],
    remove: ['.form-check-reverse', '.news-description'],
  },
  kanald: {
    lead: ['.lead-title'],
    body: ['.article-body.entry-content', '.article-body'],
    author: ['.author-name', '.article-author', '[rel=author]'],
    remove: ['.video-wrapper', '.next-slide', '.prev-slide', '.card-body'],
  },
  hotnews: {
    lead: [],
    body: ['.article-single-content', '.entry-content'],
    author: ['.author-name', 'a[href*="/author/"]', '[rel=author]'],
    remove: ['.hn-related', '.wp-block-embed', '[class*=hn2-as]'],
  },
  mediafax: {
    lead: ['.article-lead', '.just-article-lead'],
    body: ['.entry-content', '.article-content', '.just-article-content', 'article .content', 'article'],
    author: ['.author-name', '.article-author a', '[rel=author]'],
    remove: ['.related-articles', '.wp-block-embed'],
  },
  gandul: {
    lead: ['.article-lead'],
    body: ['.entry-content', '.article-content', 'article'],
    author: ['.author-name', '.article-author', '[rel=author]'],
    remove: ['.related-articles', '.wp-block-embed'],
  },
  economica: {
    lead: ['.article-lead'],
    body: ['.entry-content', '.article-content', 'article'],
    author: ['.author-name', '[rel=author]'],
    remove: ['.related-articles'],
  },
  ziuaveche: {
    lead: [],
    body: ['.entry-content', '.post-content', 'article'],
    author: ['.author-name', '[rel=author]'],
    remove: [],
  },
  prosport: {
    lead: ['.article-lead'],
    body: ['.entry-content', '.article-content', 'article'],
    author: ['.author-name', '[rel=author]'],
    remove: [],
  },
  adevarul: {
    lead: ['.article-lead', '.lead'],
    body: ['[itemprop="articleBody"]', '.article-body', '.article-content', 'main article', 'article'],
    author: ['[itemprop="author"]', '.author-name', 'a[href*="/autor/"]'],
    remove: ['.article-related', '.inline-related'],
  },
  zf: {
    lead: ['.article-lead'],
    body: ['.article-content', '.article-body', '.body-article', 'article'],
    author: ['.article-author', '.author'],
    remove: ['.related-articles'],
  },
  ziare: {
    lead: ['.news__lead'],
    body: ['.news__content', '.article-content', '#article_content', 'article'],
    author: ['.news__author', '.author'],
    remove: [],
  },
  antena3: {
    lead: ['.article-lead'],
    body: ['.article-body', '.text-articol', '.article-content', 'article'],
    author: ['.author-name', '.article-author'],
    remove: [],
  },
  jurnalul: {
    lead: ['.lead'],
    body: ['.article-content', '.articol-continut', '.article-body', 'article'],
    author: ['.author-name', '.autor'],
    remove: [],
  },
  none: { lead: [], body: ['[itemprop="articleBody"]', '.entry-content', '.article-content', '.article-body', 'article', 'main'], author: ['[rel=author]', '.author'], remove: [] },
};

/** Ads, trackers, cookie banners, newsletter boxes, social widgets and clickbait blocks. */
const GLOBAL_REMOVE = [
  'script', 'style', 'noscript', 'iframe', 'form', 'button', 'svg', 'ins', 'nav', 'footer', 'aside',
  'video', 'audio', 'object', 'embed',
  '[class*=banner]', '[id*=banner]', '[class^=ad-]', '[id^=ad-]', '[id^=div-gpt]',
  '[class*=adsense]', '[class*=AdSense]', '[class*=advert]', '[class*=dfp]', '[data-ad-slot]',
  '[class*=outstream]', '[class*=newsletter]', '[class*=cookie]', '[class*=consent]', '[class*=gdpr]',
  '[class*=share]', '[class*=social]', '[class*=related]', '[class*=recomand]', '[class*=popular]',
  '[class*=comments]', '[class*=widget]', '[class*=sponsor]', '[class*=promo]', '[class*=taboola]',
  '[id*=taboola]', '[class*=outbrain]', '[class*=paywall]', '[class*=subscribe]', '[class*=follow]',
  '[class*=breadcrumb]', '[class*=tags]', '[class*=recommended]', '[class*=most-read]', '[class*=read-also]',
];

const SECTION_BREAKS = [
  'video recomandate', 'recomandari', 'recomandate', 'citeste si', 'citeste mai mult', 'articole similare',
  'te ar putea interesa', 'mai multe stiri', 'cele mai citite', 'stiri similare', 'vezi si',
];

const BOILERPLATE = [
  'citeste si', 'citeste mai mult', 'urmareste', 'abonea', 'descarca aplicatia', 'aboneaza',
  'editor', 'sursa foto', 'foto shutterstock', 'google news', 'whatsapp',
  'te ar putea interesa', 'vezi si', 'click aici', 'loading', 'publicitate', 'foto ', 'video ',
];

const TITLE_SUFFIXES = [
  ' - Știrile ProTV', ' | Digi24', ' - Digi24', ' | Observator', ' - Observator',
  ' - HotNews.ro', ' | HotNews.ro', ' - AGERPRES', ' | Kanal D', ' - Kanal D',
  ' | Mediafax', ' - Mediafax', ' | Gândul', ' - Gândul', ' - Economica.net', ' | Economica.net',
  ' | adevarul.ro', ' - adevarul.ro', ' | Adevărul', ' - Ziare.com', ' | Ziare.com',
  ' | Ziarul Financiar', ' - Ziarul Financiar', ' | Antena 3', ' - Antena 3',
  ' | Jurnalul', ' - Jurnalul', ' | Realitatea.NET', ' - Realitatea.NET',
  ' - EVZ', ' | EVZ', ' | Libertatea', ' - Libertatea', ' | România Liberă', ' - România Liberă',
  ' - Wall-Street', ' | Wall-Street', ' - Capital', ' | Capital',
];

// ---------- Video URL safety (VideoURLNormalizer) ----------

export function normalizeVideoURL(raw, base) {
  let text = String(raw ?? '').trim();
  if (!text || text.length >= 4096) return null;
  text = text.replace(/\\\//g, '/');
  for (let i = 0; i < 4; i++) {
    const next = text.replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&#0?39;/g, "'")
      .replace(/&#x2[fF];/g, '/').replace(/&#47;/g, '/').replace(/&#0?38;/g, '&');
    if (next === text) break;
    text = next;
  }
  text = text.replace(/^["'\s]+|["'\s]+$/g, '');
  if (!text) return null;
  if (/^(javascript|data|about|blob|file|mailto):/i.test(text)) return null;
  if (text.startsWith('//')) text = 'https:' + text;
  try {
    const u = new URL(text.replace(/ /g, '%20'), base);
    if (!/^https?:$/.test(u.protocol) || !u.hostname.includes('.')) return null;
    u.protocol = 'https:';
    return u.href;
  } catch {
    return null;
  }
}

const isStream = (url) => /\.(mp4|m3u8|m4v)$/i.test(new URL(url).pathname);

function isVideoEmbed(url) {
  const u = new URL(url);
  const host = u.hostname.toLowerCase();
  const path = u.pathname.toLowerCase();
  if (host.endsWith('youtube.com') || host.endsWith('youtube-nocookie.com')) return path.startsWith('/embed/');
  if (host.endsWith('player.vimeo.com') || host.endsWith('dailymotion.com')) return true;
  if (host.endsWith('facebook.com')) return path.includes('/plugins/video');
  if (host.endsWith('stirileprotv.ro')) return path.includes('/video/play/');
  if (host.endsWith('observatornews.ro')) return path.includes('guid.php');
  if (host.endsWith('kanald.ro')) return path.includes('video-embed');
  if (host.endsWith('digi24.ro') || host.endsWith('iw.ro')) return path.includes('video');
  return false;
}

function jsonLDObjects($) {
  const out = [];
  $('script[type="application/ld+json"]').each((_, el) => {
    try { out.push(JSON.parse($(el).html() ?? '')); } catch { /* ignore malformed JSON-LD */ }
  });
  return out;
}

function videoObjects(value) {
  if (Array.isArray(value)) return value.flatMap(videoObjects);
  if (!value || typeof value !== 'object') return [];
  const found = [];
  const type = value['@type'];
  if (type === 'VideoObject' || (Array.isArray(type) && type.includes('VideoObject'))) found.push(value);
  for (const key of ['@graph', 'video', 'associatedMedia', 'mainEntity']) if (value[key]) found.push(...videoObjects(value[key]));
  return found;
}

function thumb(v) {
  if (typeof v === 'string') return v;
  if (Array.isArray(v)) return v.length ? thumb(v[0]) : null;
  if (v && typeof v === 'object') return v.url ?? null;
  return null;
}

export function detectVideo($, base, ld = jsonLDObjects($)) {
  for (const root of ld) {
    for (const o of videoObjects(root)) {
      const content = o.contentUrl ? normalizeVideoURL(o.contentUrl, base) : null;
      const embed = o.embedUrl ? normalizeVideoURL(o.embedUrl, base) : null;
      const poster = thumb(o.thumbnailUrl) ? normalizeVideoURL(thumb(o.thumbnailUrl), base) : null;
      const title = typeof o.name === 'string' ? decodeEntities(o.name) : null;
      if (content && isStream(content)) return { kind: 'stream', url: content, embedURL: embed, posterURL: poster, title };
      if (embed) return { kind: 'embed', url: embed, posterURL: poster, title };
    }
  }
  let found = null;
  $('video[src], video source[src]').each((_, el) => {
    if (found) return;
    const link = normalizeVideoURL($(el).attr('src'), base);
    if (!link || !isStream(link)) return;
    const tag = el.tagName === 'video' ? $(el) : $(el).parent();
    found = { kind: 'stream', url: link, posterURL: normalizeVideoURL(tag.attr('poster'), base) };
  });
  if (found) return found;
  $('iframe').each((_, el) => {
    if (found) return;
    const link = normalizeVideoURL($(el).attr('src') || $(el).attr('data-src'), base);
    if (link && isVideoEmbed(link)) found = { kind: 'embed', url: link };
  });
  return found;
}

// ---------- Structured data ----------

function findArticle(json) {
  if (Array.isArray(json)) { for (const j of json) { const f = findArticle(j); if (f) return f; } return null; }
  if (!json || typeof json !== 'object') return null;
  if (json['@graph']) { const f = findArticle(json['@graph']); if (f) return f; }
  const type = Array.isArray(json['@type']) ? json['@type'].join(' ') : String(json['@type'] ?? '');
  return type.includes('Article') || type.includes('LiveBlogPosting') ? json : null;
}

function nameFrom(v) {
  if (typeof v === 'string') return v;
  if (Array.isArray(v)) { const n = v.map(nameFrom).filter(Boolean); return n.length ? n.join(', ') : null; }
  if (v && typeof v === 'object') return v.name ?? null;
  return null;
}

function imageFrom(v) {
  if (typeof v === 'string') return v;
  if (Array.isArray(v)) { for (const x of v) { const f = imageFrom(x); if (f) return f; } return null; }
  if (v && typeof v === 'object') return v.url ?? null;
  return null;
}

function structured(ld) {
  const s = {};
  for (const root of ld) {
    const a = findArticle(root);
    if (!a) continue;
    s.headline ??= typeof a.headline === 'string' ? a.headline : undefined;
    s.articleBody ??= typeof a.articleBody === 'string' ? a.articleBody : undefined;
    s.datePublished ??= typeof a.datePublished === 'string' ? a.datePublished : undefined;
    s.author ??= nameFrom(a.author) ?? undefined;
    s.image ??= imageFrom(a.image) ?? undefined;
    if (s.articleBody) break;
  }
  return s;
}

// ---------- Blocks ----------

function resolve(raw, base) {
  try { return new URL(raw, base).href; } catch { return null; }
}

function imageBlock($, img, caption, base) {
  const raw = ['data-src', 'data-lazy-src', 'data-original', 'src'].map((a) => $(img).attr(a)).find((v) => v && !v.startsWith('data:'));
  const url = raw && resolve(raw, base);
  if (!url) return null;
  const lower = url.toLowerCase();
  if (lower.endsWith('.svg') || lower.endsWith('.gif') || lower.includes('logo') || lower.includes('icon')) return null;
  const width = parseInt($(img).attr('width') ?? '', 10);
  if (width < 200) return null;
  return { type: 'image', url, caption: caption || null };
}

const isBoilerplate = (text) => {
  const n = normalize(text).trim();
  return n.length < 140 && BOILERPLATE.some((p) => n.startsWith(p) || n === p.trim());
};

/** Text of a <p>, split where the outlet separates paragraphs with a double <br> (Agerpres puts the whole article in one <p>). */
function paragraphTexts($, el) {
  $(el).find('br').replaceWith('\u0001');
  return $(el).text().split(/\u0001\s*\u0001/).map((t) => collapseWhitespace(t.replace(/\u0001/g, ' '))).filter(Boolean);
}

function walk($, el, base, out) {
  $(el).children().each((_, child) => {
    const tag = child.tagName?.toLowerCase();
    const text = () => collapseWhitespace($(child).text());
    const push = (type, t) => { if (t.length > 1 && !isBoilerplate(t)) out.push({ type, text: t }); };
    switch (tag) {
      case 'p':
        $(child).find('img').each((_, img) => { const b = imageBlock($, img, null, base); if (b) out.push(b); });
        for (const t of paragraphTexts($, child)) push('paragraph', t);
        break;
      case 'h2': case 'h3': case 'h4':
        push('heading', text());
        break;
      case 'blockquote': {
        const q = text();
        if (!q.toLowerCase().includes('pic.twitter.com') && !q.toLowerCase().includes('instagram')) push('quote', q);
        break;
      }
      case 'ul': case 'ol':
        $(child).children('li').each((_, li) => push('listItem', collapseWhitespace($(li).text())));
        break;
      case 'img': {
        const b = imageBlock($, child, null, base);
        if (b) out.push(b);
        break;
      }
      case 'figure': {
        const caption = collapseWhitespace($(child).find('figcaption').first().text());
        const img = $(child).find('img').first();
        const b = img.length ? imageBlock($, img[0], caption, base) : null;
        if (b) out.push(b);
        break;
      }
      case 'table': case 'h1':
        break;
      default:
        walk($, child, base, out);
    }
  });
}

function blocksFrom($, el, base) {
  const out = [];
  walk($, el, base, out);
  const cut = out.findIndex((b) => b.type === 'heading' && SECTION_BREAKS.some((s) => normalize(b.text).trim().startsWith(s)));
  return cut >= 0 ? out.slice(0, cut) : out;
}

const words = (b) => (b.text ? b.text.split(/\s+/).filter(Boolean).length : 0);
const isSubstantial = (blocks) => blocks.filter((b) => b.type === 'paragraph').length >= 2 && blocks.reduce((s, b) => s + words(b), 0) >= 60;

function densestBlock($) {
  let best = null, bestLen = 300;
  $('div, article, section, main').each((_, el) => {
    let len = 0;
    $(el).children('p').each((_, p) => { len += $(p).text().length; });
    if (len > bestLen) { best = el; bestLen = len; }
  });
  return best;
}

function meta($, name) {
  const v = $(`meta[property="${name}"], meta[name="${name}"]`).first().attr('content');
  return v && v.trim() ? v.trim() : null;
}

function cleanTitle(t) {
  for (const s of TITLE_SUFFIXES) if (t.endsWith(s)) return t.slice(0, -s.length);
  return t;
}

function parseDate(s) {
  if (!s) return null;
  const fixed = s.replace(/([+-]\d{2})(\d{2})$/, '$1:$2');
  const ms = Date.parse(fixed);
  return Number.isFinite(ms) ? ms : null;
}

function findAuthor($, url, structuredAuthor, rules) {
  const metas = ['author', 'article:author', 'dc.creator', 'parsely-author', 'sailthru.author']
    .map((n) => meta($, n)).filter((v) => v && !v.toLowerCase().startsWith('http'));
  const generic = ['[rel=author]', '[itemprop=author] [itemprop=name]', '[itemprop=author]', '.byline', '.author-name', '.author',
    '[class*=autor] a', 'a[href*="/autor/"]', 'a[href*="/author/"]'];
  const fromSelectors = [...rules.author, ...generic].map((sel) => {
    try { return $(sel).first().text() || null; } catch { return null; }
  });
  return bestAuthor([structuredAuthor, ...metas, ...fromSelectors]);
}

const sameImage = (a, b) => {
  const last = (u) => new URL(u).pathname.split('/').pop().replace(/\.[a-z0-9]+$/i, '');
  try { return a === b || last(a) === last(b); } catch { return a === b; }
};

/** Clean article from raw HTML. */
export function extractArticle(html, url) {
  const $ = cheerio.load(html);
  const source = sourceOf(url) ?? archiveSourceOf(url);
  const rules = RULES[source] ?? RULES.none;
  const ld = jsonLDObjects($);
  const sd = structured(ld);

  const title = [meta($, 'og:title') && cleanTitle(meta($, 'og:title')), sd.headline, $('h1').first().text()]
    .map((v) => (v ? decodeEntities(v).trim() : '')).find(Boolean) ?? '';
  const leadRaw = meta($, 'og:image') ?? sd.image;
  const leadImage = leadRaw ? resolve(leadRaw, url) : null;
  const author = findAuthor($, url, sd.author, rules);
  const publishedAt = parseDate(meta($, 'article:published_time') ?? sd.datePublished);
  const leadText = rules.lead.map((sel) => { try { return collapseWhitespace($(sel).first().text()); } catch { return ''; } }).find(Boolean) ?? '';
  const video = detectVideo($, url, ld);

  for (const sel of [...GLOBAL_REMOVE, ...rules.remove]) {
    try { $(sel).remove(); } catch { /* unsupported selector */ }
  }

  let blocks = [];
  let method = 'sourceRules';
  for (const sel of rules.body) {
    const el = $(sel).first();
    if (!el.length) continue;
    const candidate = blocksFrom($, el[0], url);
    if (isSubstantial(candidate)) { blocks = candidate; break; }
  }
  if (!isSubstantial(blocks) && sd.articleBody && sd.articleBody.length > 200) {
    blocks = sd.articleBody.split(/\n+/).map(plainText).filter(Boolean).map((text) => ({ type: 'paragraph', text }));
    method = 'structuredData';
  }
  if (!isSubstantial(blocks)) {
    const el = densestBlock($);
    if (el) { blocks = blocksFrom($, el, url); method = 'readability'; }
  }
  if (!isSubstantial(blocks)) {
    return { title, author, publishedAt, leadImage, blocks: [], gallery: [], video, method: 'feedSummary' };
  }
  if (leadText && !blocks.some((b) => b.type === 'paragraph' && b.text === leadText)) {
    blocks.unshift({ type: 'paragraph', text: leadText });
  }
  const gallery = [];
  blocks = blocks.filter((b) => {
    if (b.type !== 'image') return true;
    if (leadImage && sameImage(b.url, leadImage)) return false;
    gallery.push(b.url);
    return true;
  });
  return { title, author, publishedAt, leadImage, blocks, gallery, video, method };
}
