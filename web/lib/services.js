// Feed and Latest wire, ported from FeedService and LatestWireService. Archive search is in archive.js.
import { SOURCES, SOURCE_IDS } from './sources.js';
import {
  parseRSS, articlesFromItems, orderedSlugs, homepageImages, homepageItems, listingItems,
  articlesFromListing, wordpressArticles, articleSpans, withPublicationTimes,
} from './parse.js';
import { rank } from './ranking.js';
import { slug, isDesk } from './text.js';
import { tryText, withTimeout } from './http.js';
import { feedDateHasSeconds, PRECISION } from './dates.js';
import { canonical } from './text.js';

/** Builds one outlet's articles and homepage order from its RSS feed and homepage HTML. */
export function buildSource(source, rssXML, homeHTML, now = Date.now(), datesXML = null) {
  const result = { source, articles: [], slugs: [], error: null };
  if (homeHTML) {
    result.slugs = orderedSlugs(homeHTML, source);
  }
  if (SOURCES[source].rss) {
    if (rssXML) {
      const items = parseRSS(rssXML);
      result.articles = articlesFromItems(items, source, now);
      if (SOURCES[source].dates) result.articles = withPublicationTimes(result.articles, datesXML, now);
      if (homeHTML) {
        const images = homepageImages(homeHTML, source, articleSpans(homeHTML, source));
        for (const a of result.articles) if (!a.imageURL) a.imageURL = images[slug(a.url)] ?? null;
      }
    }
  } else if (homeHTML) {
    result.articles = articlesFromItems(homepageItems(homeHTML, source), source, now);
  }
  if (!result.articles.length) result.error = 'Sursa nu a putut fi încărcată.';
  return result;
}

const trimSummary = (a) => ({ ...a, summary: a.summary.length > 320 ? a.summary.slice(0, 317).trimEnd() + '…' : a.summary });

export async function loadFeed({ force = false, timeout = 8000 } = {}) {
  const now = Date.now();
  const perSource = await Promise.all(SOURCE_IDS.map(async (source) => {
    const s = SOURCES[source];
    const [rss, home, dates] = await Promise.all([
      s.rss ? tryText(s.rss, { timeout, force }) : null,
      tryText(s.home, { timeout, force }),
      s.dates ? tryText(s.dates, { timeout, force }) : null,
    ]);
    return buildSource(source, rss, home, now, dates);
  }));
  const articles = perSource.flatMap((r) => r.articles);
  const homepageSlugs = Object.fromEntries(perSource.filter((r) => r.slugs.length).map((r) => [r.source, r.slugs]));
  const stories = rank(articles, homepageSlugs, now).map((st) => ({
    ...st,
    lead: trimSummary(st.lead),
    related: st.related.map(trimSummary),
  }));
  return {
    generatedAt: now,
    failed: perSource.filter((r) => r.error).map((r) => r.source),
    stories,
  };
}

// ---------- Latest wire ----------

export function listingEndpoint(source) {
  switch (source) {
    case 'protv': return { url: 'https://stirileprotv.ro/ultimele-stiri/', format: 'html' };
    case 'hotnews': return {
      url: 'https://hotnews.ro/wp-json/wp/v2/posts?per_page=30&orderby=date&_fields=date,date_gmt,modified_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json',
      format: 'json',
    };
    default: return { url: SOURCES[source].home, format: 'html' };
  }
}

export function latestFromRSS(source, xml, now, datesXML = null) {
  const items = parseRSS(xml);
  const precision = new Map(items.map((i) => [canonical(i.link || i.guid), feedDateHasSeconds(i.pubDate) ? PRECISION.second : PRECISION.minute]));
  let articles = articlesFromItems(items, source, now);
  // Nothing here reads article pages, so a story without a known publication time is left out.
  if (SOURCES[source].dates) articles = withPublicationTimes(articles, datesXML, now).filter((a) => a.dated);
  return articles.map((article) => ({ article, precision: precision.get(article.id) ?? PRECISION.minute }));
}

function latestFromListing(source, text, format, now) {
  if (format === 'json') {
    let json;
    try { json = JSON.parse(text); } catch { return []; }
    return wordpressArticles(json, source, now).map((article) => ({ article, precision: PRECISION.second }));
  }
  return listingItems(text, source).flatMap((item) => {
    // Skip undated items, and "dates" in the future (usually a date quoted in the headline).
    if (!item.published || item.published.date > now + 3600e3) return [];
    const [article] = articlesFromListing([item], source, now);
    return [{ article, precision: item.published.precision, fromPage: true }];
  });
}

/** Feeds and APIs before page cards, then precision, then the earlier time (the later one is an edit). */
const trust = (c) => (c.precision > PRECISION.day ? (c.fromPage ? 0 : 10) + c.precision : -1);

/** Merges candidates by canonical URL (most trustworthy time wins), strictly newest first. */
export function mergeWire(candidates, now = Date.now()) {
  const best = new Map();
  for (const c of candidates) {
    const e = best.get(c.article.id);
    if (!e) { best.set(c.article.id, c); continue; }
    const takesNew = trust(c) !== trust(e) ? trust(c) > trust(e) : c.article.publishedAt < e.article.publishedAt;
    const winner = takesNew ? { ...c } : { ...e };
    const other = takesNew ? e : c;
    winner.article = { ...winner.article };
    winner.article.updatedAt = Math.max(winner.article.updatedAt ?? 0, other.article.updatedAt ?? 0) || null;
    if ((!winner.article.author || isDesk(winner.article.author)) && other.article.author) winner.article.author = other.article.author;
    winner.article.imageURL ??= other.article.imageURL;
    best.set(c.article.id, winner);
  }
  return [...best.values()]
    .map((c) => ({ ...c.article, publishedAt: Math.min(c.article.publishedAt, now), precision: c.precision }))
    .filter((a) => !a.isNoise)
    .sort((a, b) => b.publishedAt - a.publishedAt || (a.id < b.id ? -1 : 1));
}

export async function loadLatest({ budget = 5000 } = {}) {
  const now = Date.now();
  const failed = [];
  const results = await Promise.all(SOURCE_IDS.map(async (source) => {
    const s = SOURCES[source];
    const endpoint = listingEndpoint(source);
    const work = Promise.all([
      s.rss ? tryText(s.rss, { timeout: budget, force: true }) : null,
      tryText(endpoint.url, { timeout: budget, force: true }),
      s.dates ? tryText(s.dates, { timeout: budget, force: true }) : null,
    ]).then(([rss, listing, dates]) => {
      const out = [];
      if (rss) out.push(...latestFromRSS(source, rss, now, dates));
      if (listing) out.push(...latestFromListing(source, listing, endpoint.format, now));
      return out;
    });
    const candidates = (await withTimeout(work, budget + 500)) ?? [];
    if (!candidates.length) failed.push(source);
    return candidates;
  }));
  return { generatedAt: now, failed, items: mergeWire(results.flat(), now).slice(0, 250) };
}
